import { useQuery, type QueryClient } from '@tanstack/react-query'
import { api, businessQueryKey } from './api'
import { applyLogChanges, type LogRecord } from '../../../backend/src/reportlib/logRecords.js'
export { applyLogChanges, int, num, str, type LogRecord } from '../../../backend/src/reportlib/logRecords.js'

/**
 * Records that exist only in the server's change log (estimates, orders, challans, returns, staff…).
 * The server stores these as the phones sent them and does not copy them into tables, so — exactly like a
 * second phone — the web replays the log: the last full snapshot of each uid wins and a delete removes it.
 */
export type LogEvent = { entity: string; op: string; uid: string; timestamp: string; device: string; label: string; amount: number | null }
type LogState = { cursor?: string; records: Map<string, LogRecord>; deleted: Map<string, LogRecord>; events: LogEvent[] }
const MAX_EVENTS = 3000
const labelOf = (data: Record<string, unknown>) => String(data.number ?? data.name ?? data.title ?? data.party_name ?? data.partyName ?? data.category ?? data.customer_name ?? data.customerName ?? data.vendor ?? '')
function eventsOf(changes: { entity: string; entityId: string; op: string; payload: string; timestamp: string }[]): LogEvent[] {
  return changes.map(change => {
    let data: Record<string, unknown> = {}
    try { const parsed: unknown = JSON.parse(change.payload || '{}'); if (parsed && typeof parsed === 'object') data = parsed as Record<string, unknown> } catch { /* keep empty */ }
    const amount = Number(data.total ?? data.amount)
    return { entity: change.entity.toLowerCase(), op: change.op, uid: String(data.uid ?? change.entityId ?? ''), timestamp: change.timestamp, device: String(data.originDevice ?? data.origin_device ?? ''), label: labelOf(data), amount: Number.isFinite(amount) ? amount : null }
  })
}

const states = new Map<string, LogState>()

async function loadLog(businessId: string) {
  const state = states.get(businessId) ?? { records: new Map<string, LogRecord>(), deleted: new Map<string, LogRecord>(), events: [] }
  let cursor = state.cursor
  for (let page = 0; page < 400; page += 1) {
    const result = await api.pullSync(businessId, cursor, 500)
    applyLogChanges(state.records, result.changes, state.deleted)
    state.events.push(...eventsOf(result.changes))
    if (state.events.length > MAX_EVENTS) state.events.splice(0, state.events.length - MAX_EVENTS)
    cursor = result.serverTime ?? cursor
    if (!result.hasMore) break
  }
  state.cursor = cursor
  states.set(businessId, state)
  // Last copy of records a delete removed (staff, documents), for the recycle bin.
  return { records: [...state.records.values()], deleted: [...state.deleted.values()], events: [...state.events], loadedAt: Date.now() }
}

export const syncLogKey = (businessId: string) => businessQueryKey(businessId, 'sync-log')

/** The whole change log, replayed in the browser. Heavy for big businesses: prefer useSettingsLog or a server list where possible. */
export function useSyncLog(businessId: string, enabled = true) {
  return useQuery({ queryKey: syncLogKey(businessId), queryFn: () => loadLog(businessId), staleTime: 15_000, refetchInterval: 45_000, enabled })
}

/**
 * Only the settings records (app lock, bill design, business profile), straight from the server
 * (backend/src/services/listRoutes.ts) instead of downloading the whole change log.
 */
export function useSettingsLog(businessId: string) {
  return useQuery({
    queryKey: businessQueryKey(businessId, 'settings-log'),
    queryFn: async () => ({ records: [...applyLogChanges(new Map<string, LogRecord>(), (await api.settingsLog()).changes).values()] }),
    staleTime: 15_000, refetchInterval: 45_000,
  })
}

export function recordsOf(records: LogRecord[] | undefined, ...entities: string[]) {
  const wanted = new Set(entities.map(entity => entity.toLowerCase()))
  return (records ?? []).filter(record => wanted.has(record.entity))
}

export function refreshSyncLog(client: QueryClient, businessId: string) {
  void client.invalidateQueries({ queryKey: businessQueryKey(businessId, 'settings-log') })
  return client.invalidateQueries({ queryKey: syncLogKey(businessId) })
}

