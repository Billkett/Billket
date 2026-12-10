/**
 * The global uid phones know a record by: its sync uid, or for rows created on the server the row id
 * without the business prefix (mirrors fromScopedId in backend/src/services/sync.ts).
 */
export function refUid(businessId: string, row: { id: string; syncUid?: string | null }) {
  if (row.syncUid) return row.syncUid
  return row.id.startsWith(`${businessId}_`) ? row.id.slice(businessId.length + 1) : row.id
}
