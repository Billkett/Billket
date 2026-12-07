import fs from 'fs';
import path from 'path';
import { randomUUID, createHash } from 'crypto';
import { prisma } from './db.js';

export interface TenantBackupInfo {
  id: string;
  filename: string;
  sizeBytes: number;
  sizeFormatted: string;
  checksum?: string;
  deviceName?: string;
  notes?: string;
  createdAt: string;
}

export const MAX_BACKUP_BYTES = 50 * 1024 * 1024;
export const MAX_BACKUP_BASE64_LENGTH = Math.ceil(MAX_BACKUP_BYTES / 3) * 4;
export const MAX_BACKUP_UPLOAD_BODY_BYTES = 71 * 1024 * 1024;

const BACKUPS_BASE_DIR = path.resolve(process.cwd(), 'backups', 'tenants');
const BACKUP_FILENAME_PATTERN = /^[A-Za-z0-9][A-Za-z0-9_-]{0,175}\.(?:enc|db|bak)$/;
const UPLOAD_FILENAME_PATTERN = /^[A-Za-z0-9][A-Za-z0-9_-]{0,175}\.enc$/;
const BASE64_PATTERN = /^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/;

export class TenantBackupError extends Error {
  constructor(message: string, public readonly statusCode: number) {
    super(message);
    this.name = 'TenantBackupError';
  }
}

function validateBusinessId(businessId: string): void {
  if (
    typeof businessId !== 'string' ||
    businessId.length < 1 ||
    businessId.length > 128 ||
    !/^[A-Za-z0-9_-]+$/.test(businessId)
  ) {
    throw new TenantBackupError('Invalid business identifier', 400);
  }
}

function ensureTenantDir(businessId: string): string {
  validateBusinessId(businessId);

  fs.mkdirSync(BACKUPS_BASE_DIR, { recursive: true, mode: 0o700 });

  const baseStat = fs.lstatSync(BACKUPS_BASE_DIR);
  if (baseStat.isSymbolicLink() || !baseStat.isDirectory()) {
    throw new TenantBackupError('Backup storage directory is unsafe', 500);
  }

  fs.chmodSync(BACKUPS_BASE_DIR, 0o700);

  const dir = path.join(BACKUPS_BASE_DIR, businessId);

  try {
    fs.mkdirSync(dir, { mode: 0o700 });
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== 'EEXIST') {
      throw error;
    }
  }

  const dirStat = fs.lstatSync(dir);
  if (dirStat.isSymbolicLink() || !dirStat.isDirectory()) {
    throw new TenantBackupError('Tenant backup directory is unsafe', 500);
  }

  const realBase = fs.realpathSync(BACKUPS_BASE_DIR);
  const realDir = fs.realpathSync(dir);

  if (path.dirname(realDir) !== realBase) {
    throw new TenantBackupError('Invalid tenant backup directory', 500);
  }

  fs.chmodSync(dir, 0o700);
  return dir;
}

function validateFilename(filename: string, upload = false): string {
  const pattern = upload ? UPLOAD_FILENAME_PATTERN : BACKUP_FILENAME_PATTERN;

  if (
    typeof filename !== 'string' ||
    filename.length > 180 ||
    filename.includes('..') ||
    !pattern.test(filename) ||
    path.basename(filename) !== filename
  ) {
    throw new TenantBackupError('Invalid backup filename', 400);
  }

  return filename;
}

function readMetadata(metaPath: string): Partial<TenantBackupInfo> {
  try {
    const stat = fs.lstatSync(metaPath);

    if (stat.isSymbolicLink() || !stat.isFile()) {
      return {};
    }

    return JSON.parse(fs.readFileSync(metaPath, 'utf8'));
  } catch {
    return {};
  }
}

export async function uploadTenantBackup(params: {
  businessId: string;
  userId?: string;
  base64Data: string;
  filename?: string;
  checksum?: string;
  deviceName?: string;
  notes?: string;
}): Promise<TenantBackupInfo> {
  const { businessId, userId, base64Data, deviceName, notes } = params;
  const dir = ensureTenantDir(businessId);

  if (
    typeof base64Data !== 'string' ||
    base64Data.length < 4 ||
    base64Data.length > MAX_BACKUP_BASE64_LENGTH ||
    base64Data.length % 4 !== 0 ||
    !BASE64_PATTERN.test(base64Data)
  ) {
    throw new TenantBackupError('Invalid or oversized backup data', 400);
  }

  const buffer = Buffer.from(base64Data, 'base64');

  if (
    buffer.length === 0 ||
    buffer.length > MAX_BACKUP_BYTES ||
    buffer.toString('base64') !== base64Data
  ) {
    throw new TenantBackupError('Invalid or oversized backup data', 400);
  }

  const timestamp = new Date().toISOString().replace(/[:.]/g, '-');
  const safeFilename = validateFilename(
    params.filename || `backup_${timestamp}.enc`,
    true,
  );

  const filePath = path.join(dir, safeFilename);
  const metaPath = path.join(dir, `${safeFilename}.meta.json`);

  let fileCreated = false;
  let metadataTempPath: string | undefined;

  try {
    // Exclusive creation prevents overwriting an existing backup or following a symlink.
    const fd = fs.openSync(filePath, 'wx', 0o600);
    fileCreated = true;

    try {
      fs.writeFileSync(fd, buffer);
      fs.fsyncSync(fd);
    } finally {
      fs.closeSync(fd);
    }

    const stat = fs.statSync(filePath);
    const actualChecksum = createHash('sha256').update(buffer).digest('hex');

    const info: TenantBackupInfo = {
      id: safeFilename,
      filename: safeFilename,
      sizeBytes: stat.size,
      sizeFormatted: `${(stat.size / 1024).toFixed(1)} KB`,
      checksum: actualChecksum,
      deviceName,
      notes,
      createdAt: stat.mtime.toISOString(),
    };

    // Write metadata to a temporary file, then atomically publish it.
    metadataTempPath = path.join(dir, `.backup-meta-${randomUUID()}.tmp`);
    const metaFd = fs.openSync(metadataTempPath, 'wx', 0o600);

    try {
      fs.writeFileSync(metaFd, JSON.stringify(info, null, 2));
      fs.fsyncSync(metaFd);
    } finally {
      fs.closeSync(metaFd);
    }

    // Hard-link creation is exclusive: an existing metadata file is never overwritten.
    fs.linkSync(metadataTempPath, metaPath);
    fs.unlinkSync(metadataTempPath);
    metadataTempPath = undefined;

    if (userId) {
      try {
        await prisma.auditLog.create({
          data: {
            action: 'CLOUD_BACKUP_CREATED',
            entity: 'database_backup',
            entityId: safeFilename,
            actorId: userId,
            businessId,
            after: JSON.stringify({
              filename: safeFilename,
              sizeBytes: stat.size,
              checksum: actualChecksum,
              deviceName,
            }),
          },
        });
      } catch (error) {
        // Keep the completed backup; make audit-log failure visible to operators.
        console.error('Tenant backup audit-log write failed:', error);
      }
    }

    return info;
  } catch (error) {
    if (metadataTempPath) {
      try {
        fs.unlinkSync(metadataTempPath);
      } catch (cleanupErr) {
        console.warn('[backup] temp file not removed:', cleanupErr);
      }
    }

    if (fileCreated) {
      try {
        fs.unlinkSync(filePath);
      } catch (cleanupErr) {
        console.warn('[backup] partial file not removed:', cleanupErr);
      }
    }

    if ((error as NodeJS.ErrnoException).code === 'EEXIST') {
      throw new TenantBackupError(
        'A backup with this filename already exists',
        409,
      );
    }

    if (error instanceof TenantBackupError) {
      throw error;
    }

    throw error;
  }
}

export async function listTenantBackups(
  businessId: string,
): Promise<TenantBackupInfo[]> {
  const dir = ensureTenantDir(businessId);

  const files = fs.readdirSync(dir, { withFileTypes: true })
    .filter((entry) => entry.isFile())
    .map((entry) => entry.name)
    .filter((filename) => BACKUP_FILENAME_PATTERN.test(filename));

  const backups: TenantBackupInfo[] = [];

  for (const filename of files) {
    const fullPath = path.join(dir, filename);

    try {
      const stat = fs.lstatSync(fullPath);
      if (stat.isSymbolicLink() || !stat.isFile()) continue;

      const meta = readMetadata(path.join(dir, `${filename}.meta.json`));

      backups.push({
        id: filename,
        filename,
        sizeBytes: stat.size,
        sizeFormatted: `${(stat.size / 1024).toFixed(1)} KB`,
        checksum: meta.checksum,
        deviceName: meta.deviceName,
        notes: meta.notes,
        createdAt: meta.createdAt || stat.mtime.toISOString(),
      });
    } catch {
      // Ignore an individual unreadable entry; do not fail the entire listing.
    }
  }

  return backups.sort(
    (a, b) =>
      new Date(b.createdAt).getTime() - new Date(a.createdAt).getTime(),
  );
}

export async function getTenantBackup(businessId: string, backupId: string) {
  const dir = ensureTenantDir(businessId);
  const safeName = validateFilename(backupId);
  const filePath = path.join(dir, safeName);

  let fd: number | undefined;

  try {
    const noFollow = fs.constants.O_NOFOLLOW ?? 0;
    fd = fs.openSync(filePath, fs.constants.O_RDONLY | noFollow);

    const stat = fs.fstatSync(fd);
    if (!stat.isFile() || stat.size > MAX_BACKUP_BYTES) {
      throw new TenantBackupError('Invalid backup file', 400);
    }

    const buffer = fs.readFileSync(fd);

    return {
      id: safeName,
      filename: safeName,
      sizeBytes: stat.size,
      base64Data: buffer.toString('base64'),
      createdAt: stat.mtime.toISOString(),
    };
  } catch (error) {
    if (error instanceof TenantBackupError) throw error;

    if ((error as NodeJS.ErrnoException).code === 'ENOENT') {
      throw new TenantBackupError('Backup not found', 404);
    }

    if ((error as NodeJS.ErrnoException).code === 'ELOOP') {
      throw new TenantBackupError('Invalid backup file', 400);
    }

    throw error;
  } finally {
    if (fd !== undefined) fs.closeSync(fd);
  }
}

export async function deleteTenantBackup(
  businessId: string,
  backupId: string,
) {
  const dir = ensureTenantDir(businessId);
  const safeName = validateFilename(backupId);
  const filePath = path.join(dir, safeName);
  const metaPath = path.join(dir, `${safeName}.meta.json`);

  let stat: fs.Stats;

  try {
    stat = fs.lstatSync(filePath);
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === 'ENOENT') {
      throw new TenantBackupError('Backup not found', 404);
    }
    throw error;
  }

  if (stat.isSymbolicLink() || !stat.isFile()) {
    throw new TenantBackupError('Invalid backup file', 400);
  }

  fs.unlinkSync(filePath);

  try {
    const metaStat = fs.lstatSync(metaPath);
    if (metaStat.isFile() || metaStat.isSymbolicLink()) {
      fs.unlinkSync(metaPath);
    }
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== 'ENOENT') {
      console.error('Could not remove backup metadata:', error);
    }
  }

  return { ok: true, deleted: safeName };
}
