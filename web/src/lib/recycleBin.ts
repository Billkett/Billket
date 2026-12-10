/**
 * Recycle bin, as in the app (Repository._putInRecycleBin / restoreFromRecycleBin): deleted invoices, parties,
 * staff, payments and purchases are kept for 12 hours on every device as 'txn_recycle_bin' records.
 */
import { newUid, pushRecord } from './sync'
import { int, str, type LogRecord } from './syncLog'

export const RECYCLE_WINDOW_MS = 12 * 60 * 60 * 1000
export type BinEntry = { uid: string; entity: string; title: string; subtitle: string; amount: number; snapshot: Record<string, unknown>; deletedAt: string; deletedBy: string; restoredAt: string | null; restoredAs: string | null; raw: Record<string, unknown> }

export function binEntries(records: LogRecord[] | undefined, now: number): BinEntry[] {
  return (records ?? []).filter(record => record.entity === 'txn_recycle_bin').map(record => {
    const d = record.data
    let snapshot: Record<string, unknown> = {}
    try { const parsed: unknown = typeof d.snapshot === 'string' ? JSON.parse(d.snapshot) : d.snapshot; if (parsed && typeof parsed === 'object') snapshot = parsed as Record<string, unknown> } catch { /* empty */ }
    return { uid: record.uid, entity: str(d.entity), title: str(d.title), subtitle: str(d.subtitle), amount: int(d.amount), snapshot, deletedAt: str(d.deleted_at), deletedBy: str(d.deleted_by), restoredAt: str(d.restored_at) || null, restoredAs: str(d.restored_as) || null, raw: d }
  }).filter(entry => entry.deletedAt && now - new Date(entry.deletedAt).getTime() <= RECYCLE_WINDOW_MS)
    .sort((a, b) => b.deletedAt.localeCompare(a.deletedAt))
}

/** Puts something deleted on the web into the shared bin, like the app does. Never blocks the delete. */
export async function putInBin(businessId: string, entry: { entity: string; title: string; subtitle?: string; amount?: number; snapshot: Record<string, unknown> }) {
  try {
    const uid = newUid()
    await pushRecord(businessId, 'txn_recycle_bin', uid, { entity: entry.entity, title: entry.title, subtitle: entry.subtitle ?? '', amount: entry.amount ?? 0, snapshot: JSON.stringify(entry.snapshot), deleted_at: new Date().toISOString(), deleted_by: 'Web', restored_at: null, restored_as: null }, 'upsert')
  } catch { /* the delete itself already went through */ }
}

const LOCAL_KEYS = new Set(['id', 'business_id', 'uid', 'customer_id', 'supplier_id', 'party_id', 'invoice_id', 'product_id'])
const clean = (snapshot: Record<string, unknown>) => Object.fromEntries(Object.entries(snapshot).filter(([key]) => !LOCAL_KEYS.has(key)))

/** Restores an entry by sending the record again (or re-activating it), then marks the bin entry restored. */
export async function restoreEntry(businessId: string, entry: BinEntry, deleted: LogRecord[]): Promise<string> {
  const snap = entry.snapshot
  let result: string
  switch (entry.entity) {
    case 'customer':
    case 'supplier': {
      const uid = str(snap.uid)
      if (!uid) throw new Error('This record was removed before it was shared, so its details are not on the server and it cannot be restored.')
      await pushRecord(businessId, entry.entity, uid, { name: entry.title, inactive: 0 }, 'upsert')
      result = `Restored ${entry.title}`
      break
    }
    case 'staff': {
      const uid = str(snap.uid)
      const copy = (snap.name ? snap : undefined) ?? deleted.find(record => record.entity === 'staff' && record.uid === uid)?.data
      if (!copy || !uid) throw new Error('This staff member’s details were never shared with the server, so they cannot be restored. Add them again from Staff.')
      await pushRecord(businessId, 'staff', uid, { ...clean(copy), is_active: 1 }, 'upsert')
      result = `Restored ${str(copy.name) || entry.title}`
      break
    }
    case 'invoice': {
      await pushRecord(businessId, 'invoice', newUid(), clean(snap), 'create')
      result = `Restored ${str(snap.number) || 'invoice'}`
      break
    }
    case 'payment': {
      await pushRecord(businessId, 'payment', newUid(), clean(snap), 'create')
      result = 'Payment restored'
      break
    }
    case 'purchase': {
      await pushRecord(businessId, 'purchase', newUid(), clean(snap), 'create')
      result = 'Purchase restored'
      break
    }
    default:
      throw new Error('This item cannot be restored.')
  }
  await pushRecord(businessId, 'txn_recycle_bin', entry.uid, { ...entry.raw, restored_at: new Date().toISOString(), restored_as: result }, 'upsert')
  return result
}
