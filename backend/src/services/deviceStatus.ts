import { prisma } from './db.js';

/** What a phone reports about itself while it is online. */
export interface DeviceReport {
  deviceId: string;
  deviceName?: string | null;
  platform?: string | null;
  appVersion?: string | null;
  pendingCount: number;
  failedCount?: number;
  lastError?: string | null;
  oldestPendingAt?: string | null;
  appState: 'active' | 'background';
  lastSyncAt?: string | null;
}

export interface DeviceRow {
  deviceId: string;
  deviceName: string | null;
  platform: string | null;
  appVersion: string | null;
  pendingCount: number;
  failedCount: number;
  lastError: string | null;
  oldestPendingAt: Date | null;
  appState: string;
  lastSyncAt: Date | null;
  lastSeenAt: Date;
}

/**
 * - `error`: the server keeps refusing some of the phone's changes; someone has to look.
 * - `waiting`: the phone said it had changes not yet uploaded.
 * - `offline`: the app was open and then stopped reporting (it went offline or
 *   was killed while in use), so bills made since may not be uploaded yet.
 * - `synced`: the phone was closed while online with nothing waiting.
 */
export type DeviceSyncState = 'error' | 'waiting' | 'offline' | 'synced';

/** An open app reports at least every 4 minutes; silence after this means offline. */
export const OFFLINE_AFTER_MS = 10 * 60 * 1000;
/** Phones unused for this long are not mentioned any more. */
export const FORGET_AFTER_MS = 14 * 24 * 60 * 60 * 1000;

export function deviceSyncState(row: Pick<DeviceRow, 'pendingCount' | 'appState' | 'lastSeenAt'> & { failedCount?: number }, now: Date): DeviceSyncState {
  if ((row.failedCount ?? 0) > 0) return 'error';
  if (row.pendingCount > 0) return 'waiting';
  if (row.appState !== 'background' && now.getTime() - row.lastSeenAt.getTime() > OFFLINE_AFTER_MS) return 'offline';
  return 'synced';
}

function dateOrNull(v: string | null | undefined): Date | null {
  if (!v) return null;
  const d = new Date(v);
  return Number.isNaN(d.getTime()) ? null : d;
}

export async function recordDeviceReport(businessId: string, report: DeviceReport, db: any = prisma): Promise<void> {
  const data = {
    deviceName: report.deviceName?.slice(0, 80) || null,
    platform: report.platform?.slice(0, 40) || null,
    appVersion: report.appVersion?.slice(0, 40) || null,
    pendingCount: Math.max(0, Math.floor(report.pendingCount)),
    failedCount: Math.max(0, Math.floor(report.failedCount ?? 0)),
    lastError: (report.failedCount ?? 0) > 0 ? report.lastError?.slice(0, 300) || null : null,
    oldestPendingAt: report.pendingCount > 0 ? dateOrNull(report.oldestPendingAt) : null,
    appState: report.appState,
    lastSyncAt: dateOrNull(report.lastSyncAt),
    lastSeenAt: new Date(),
  };
  await db.deviceSyncStatus.upsert({
    where: { businessId_deviceId: { businessId, deviceId: report.deviceId } },
    create: { businessId, deviceId: report.deviceId, ...data },
    update: data,
  });
}

/** Phones of the business used in the last two weeks, newest first, with their state. */
export async function listDevices(businessId: string, now = new Date(), db: any = prisma) {
  const rows: DeviceRow[] = await db.deviceSyncStatus.findMany({
    where: { businessId, lastSeenAt: { gte: new Date(now.getTime() - FORGET_AFTER_MS) } },
    orderBy: { lastSeenAt: 'desc' },
    take: 50,
  });
  return rows.map((r) => ({
    deviceId: r.deviceId,
    deviceName: r.deviceName,
    platform: r.platform,
    appVersion: r.appVersion,
    pendingCount: r.pendingCount,
    failedCount: r.failedCount,
    lastError: r.lastError,
    oldestPendingAt: r.oldestPendingAt?.toISOString() ?? null,
    lastSyncAt: r.lastSyncAt?.toISOString() ?? null,
    lastSeenAt: r.lastSeenAt.toISOString(),
    state: deviceSyncState(r, now),
  }));
}
