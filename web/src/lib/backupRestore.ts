/**
 * Restoring a web backup file: every record in the file that the server no longer has is sent again,
 * the same way the app re-sends records after a restore. Records already on the server are left as they are,
 * and records someone deleted on purpose stay deleted (the recycle bin brings those back one by one).
 */
import type { SyncChange } from './api'
import type { LogRecord } from './syncLog'

export type BackupFile = { app: string; kind: string; version: number; exportedAt: string; business?: { id?: string; name?: string }; records: LogRecord[] }
export type RestorePlan = { file: BackupFile; missing: LogRecord[]; present: number; deleted: number; byEntity: Record<string, number> }

const LABELS: Record<string, string> = { customer: 'customers', supplier: 'suppliers', product: 'products', invoice: 'invoices', payment: 'payments', expense: 'expenses', purchase: 'purchases' }
export const entityLabel = (entity: string) => LABELS[entity] ?? entity.replace(/^txn_/, '').replace(/_/g, ' ')

export function readBackupFile(text: string, businessId: string): BackupFile {
  let parsed: unknown
  try { parsed = JSON.parse(text) } catch { throw new Error('This is not a Billket backup file.') }
  const file = parsed as Partial<BackupFile>
  if (!file || file.app !== 'Billket' || file.kind !== 'web-backup' || !Array.isArray(file.records)) throw new Error('This is not a Billket backup file. Choose a file made with “Download backup”.')
  if (file.business?.id && file.business.id !== businessId) throw new Error(`This backup belongs to ${file.business.name ?? 'another business'}. Switch to that business to restore it.`)
  return file as BackupFile
}

export function planRestore(file: BackupFile, current: LogRecord[], deleted: LogRecord[]): RestorePlan {
  const key = (record: { entity: string; uid: string }) => `${record.entity}:${record.uid}`
  const have = new Set(current.map(key)), gone = new Set(deleted.map(key))
  const missing: LogRecord[] = []
  let present = 0, removed = 0
  for (const record of file.records) {
    if (!record?.uid || !record.entity || record.op === 'delete') continue
    if (have.has(key(record))) present += 1
    else if (gone.has(key(record))) removed += 1
    else missing.push(record)
  }
  // Parties and products first, so bills that point at them resolve on every phone.
  const order = (entity: string) => ['customer', 'supplier', 'bank_account', 'product'].includes(entity) ? 0 : entity === 'txn_invoice_settings' ? 1 : 2
  missing.sort((a, b) => order(a.entity) - order(b.entity) || a.timestamp.localeCompare(b.timestamp))
  const byEntity: Record<string, number> = {}
  for (const record of missing) byEntity[record.entity] = (byEntity[record.entity] ?? 0) + 1
  return { file, missing, present, deleted: removed, byEntity }
}

export function restoreChanges(businessId: string, plan: RestorePlan, stamp: string): SyncChange[] {
  return plan.missing.map(record => ({
    businessId, entity: record.entity, entityId: record.uid, op: record.op === 'create' ? 'create' : 'upsert',
    payload: { ...record.data, uid: record.uid, originDevice: 'web', updatedAt: stamp }, idempotencyKey: `restore:${record.entity}:${record.uid}:${stamp}`,
  }))
}
