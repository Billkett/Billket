/** Replaying the server's change log: the last full snapshot of each uid wins and a delete removes it. Shared by the server and the web app. */
export type LogRecord = { uid: string; entity: string; op: string; data: Record<string, unknown>; timestamp: string }
const keyOf = (entity: string, uid: string) => `${entity}|${uid}`

export function applyLogChanges(records: Map<string, LogRecord>, changes: { entity: string; entityId: string; op: string; payload: string; timestamp: string }[], deleted?: Map<string, LogRecord>) {
  for (const change of changes) {
    const entity = change.entity.toLowerCase()
    let data: Record<string, unknown> = {}
    try { const parsed: unknown = JSON.parse(change.payload || '{}'); if (parsed && typeof parsed === 'object') data = parsed as Record<string, unknown> } catch { /* keep empty */ }
    const uid = String(data.uid ?? change.entityId ?? '')
    if (!uid) continue
    const key = keyOf(entity, uid)
    if (change.op === 'delete') { const gone = records.get(key); if (gone && deleted) deleted.set(key, { ...gone, data: { ...gone.data, ...data } }); records.delete(key); continue }
    deleted?.delete(key)
    const previous = records.get(key)
    // A snapshot replaces the previous one; keep earlier keys the newer one did not send (partial updates).
    records.set(key, { uid, entity, op: change.op, data: previous ? { ...previous.data, ...data } : data, timestamp: change.timestamp })
  }
  return records
}

export const str = (value: unknown) => (value === null || value === undefined ? '' : String(value))
export const int = (value: unknown) => { const n = Number(value); return Number.isFinite(n) ? Math.round(n) : 0 }
/** A GST rate such as 18 or 0.25 (kept to 2 decimals, never rounded to a whole number). */
export const rate = (value: unknown) => { const n = Number(value); return Number.isFinite(n) ? Math.round(n * 100) / 100 : 0 }
export const num = (value: unknown) => { const n = Number(value); return Number.isFinite(n) ? n : 0 }
