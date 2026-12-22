import crypto from 'node:crypto';
import { SecretsManagerClient, GetSecretValueCommand } from '@aws-sdk/client-secrets-manager';

/**
 * Encryption for secret fields stored in the database (the GST/NIC portal
 * password and session token): AES-256-GCM with a random 12-byte IV per value.
 *
 * Stored format: "enc:v1:<iv base64>:<auth tag base64>:<ciphertext base64>".
 * The authentication tag makes any tampering fail to decrypt.
 *
 * The 32-byte key lives in AWS Secrets Manager (secret id from
 * FIELD_ENCRYPTION_SECRET_ID, default "billket/field-encryption-key"; secret
 * value = the key in base64). It is fetched once at start-up with the EC2
 * instance role and kept only in memory: never in code, .env or the image.
 * Tests may set FIELD_ENCRYPTION_KEY instead (NODE_ENV=test only).
 */
const PREFIX = 'enc:v1:';
let key: Buffer | null = null;
let loadError: string | null = null;

export const DEFAULT_SECRET_ID = 'billket/field-encryption-key';

function parseKey(raw: string): Buffer {
  const trimmed = raw.trim();
  let value = trimmed;
  // Accept a plain base64 string or JSON like {"key":"<base64>"}.
  if (trimmed.startsWith('{')) {
    const obj = JSON.parse(trimmed) as Record<string, unknown>;
    value = String(obj.key ?? obj.FIELD_ENCRYPTION_KEY ?? '');
  }
  const buf = Buffer.from(value, 'base64');
  if (buf.length !== 32) throw new Error('encryption key must be 32 bytes (base64)');
  return buf;
}

/** Loads the key (call once at start-up). Never throws; see fieldKeyStatus(). */
export async function loadFieldKey(): Promise<void> {
  try {
    if (process.env.NODE_ENV === 'test' && process.env.FIELD_ENCRYPTION_KEY) {
      key = parseKey(process.env.FIELD_ENCRYPTION_KEY);
      loadError = null;
      return;
    }
    const secretId = process.env.FIELD_ENCRYPTION_SECRET_ID || DEFAULT_SECRET_ID;
    const client = new SecretsManagerClient({ region: process.env.AWS_REGION || 'ap-south-1' });
    const out = await client.send(new GetSecretValueCommand({ SecretId: secretId }));
    if (!out.SecretString) throw new Error(`secret ${secretId} has no string value`);
    key = parseKey(out.SecretString);
    loadError = null;
  } catch (e) {
    key = null;
    loadError = e instanceof Error ? e.message : String(e);
  }
}

export function fieldKeyStatus(): { ready: boolean; error: string | null } {
  return { ready: key !== null, error: loadError };
}

/** Tests only. */
export function setFieldKeyForTesting(raw: Buffer | null): void {
  key = raw;
  loadError = raw ? null : 'not loaded';
}

export function isEncrypted(value: string | null | undefined): boolean {
  return typeof value === 'string' && value.startsWith(PREFIX);
}

export class FieldKeyUnavailableError extends Error {
  constructor() {
    super('Secure storage for portal passwords is not available right now. Please try again later.');
  }
}

/** Encrypts a secret. Throws if the key is not loaded (never stores plain text). */
export function encryptField(plain: string): string {
  if (!key) throw new FieldKeyUnavailableError();
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv('aes-256-gcm', key, iv);
  const ct = Buffer.concat([cipher.update(plain, 'utf8'), cipher.final()]);
  const tag = cipher.getAuthTag();
  return `${PREFIX}${iv.toString('base64')}:${tag.toString('base64')}:${ct.toString('base64')}`;
}

/**
 * Decrypts a stored value. A value saved before encryption (plain text) is
 * returned as-is, so nothing breaks until it is re-saved encrypted.
 * Returns null if it cannot be decrypted (wrong key, tampered, key missing).
 */
export function decryptField(stored: string | null | undefined): string | null {
  if (stored == null || stored === '') return null;
  if (!isEncrypted(stored)) return stored;
  if (!key) return null;
  try {
    const [ivB64, tagB64, ctB64] = stored.slice(PREFIX.length).split(':');
    const decipher = crypto.createDecipheriv('aes-256-gcm', key, Buffer.from(ivB64, 'base64'));
    decipher.setAuthTag(Buffer.from(tagB64, 'base64'));
    return Buffer.concat([decipher.update(Buffer.from(ctB64, 'base64')), decipher.final()]).toString('utf8');
  } catch {
    return null;
  }
}

/** Field names that must never appear in an API response. */
export const SECRET_RESPONSE_FIELDS = new Set(['nicPassword', 'nicSessionToken', 'ewbPassword', 'ewbSessionToken', 'passwordHash', 'pinHash']);

/** Removes secret fields from a response body (any depth). */
export function stripSecretFields<T>(payload: T, depth = 0): T {
  if (depth > 8 || payload === null || typeof payload !== 'object') return payload;
  if (Array.isArray(payload)) {
    for (const item of payload) stripSecretFields(item, depth + 1);
    return payload;
  }
  if (payload instanceof Date || Buffer.isBuffer(payload)) return payload;
  for (const k of Object.keys(payload as Record<string, unknown>)) {
    if (SECRET_RESPONSE_FIELDS.has(k)) {
      delete (payload as Record<string, unknown>)[k];
    } else {
      stripSecretFields((payload as Record<string, unknown>)[k], depth + 1);
    }
  }
  return payload;
}
