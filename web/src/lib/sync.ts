import { api, ApiError, type SyncChange, type SyncPullPage } from './api'

/**
 * Where a page's change watcher starts when this tab has no cursor yet: a couple of minutes ago, so it
 * only hears about new changes (it used to download the whole history first, megabytes for a big shop).
 * The pages load their data themselves; the watcher only tells them to refresh.
 */
function watchStart(now = Date.now()) { return new Date(now - 2 * 60_000).toISOString() }

/** Pulls server changes in bounded pages and only advances a business cursor after each page. */
export async function pullBusinessChanges(businessId: string, onPage: (page: SyncPullPage) => Promise<void> | void, initialCursor = api.syncCursor(businessId) ?? watchStart()) {
  let cursor = initialCursor
  let pages = 0
  do {
    const page = await api.pullSync(businessId, cursor)
    await onPage(page)
    cursor = page.serverTime ?? cursor
    if (cursor) api.saveSyncCursor(businessId, cursor)
    pages += 1
    if (!page.hasMore) break
  } while (pages < 100)
  return { cursor: cursor ?? null, pages }
}

/** Shown when a save's outcome cannot be known yet: the user must not enter it again. */
export const UNCONFIRMED_MESSAGE = 'Your connection was interrupted, so we couldn’t confirm whether this was saved. Don’t enter it again: check the list in a moment, or press Save again — Billket will not save it twice.'
export const NOT_SAVED_MESSAGE = 'This has not been saved. Please reconnect and try again.'

const uncertain = (error: unknown) => error instanceof ApiError && (error.status === 0 || error.status >= 500) && error.code !== 'OFFLINE'

/**
 * After a save whose answer was lost (connection dropped, timeout, server error), ask the
 * server what happened to it. Never reports success or failure without the server's word.
 */
export async function reconcileChange(change: SyncChange, pauses = [1000, 2000, 4000]): Promise<{ number?: string | null }> {
  for (const pause of pauses) {
    await new Promise(resolve => setTimeout(resolve, pause))
    let outcome: Awaited<ReturnType<typeof api.syncOperation>>
    try {
      outcome = await api.syncOperation(change.businessId, change.idempotencyKey)
    } catch (error) {
      if (uncertain(error)) continue // could not ask: try again after the next pause
      throw error
    }
    if (outcome.status === 'saved') return { number: outcome.number }
    if (outcome.status === 'not_found') throw new ApiError(NOT_SAVED_MESSAGE, 0, 'NOT_SAVED')
    if (outcome.status === 'refused') throw new ApiError(outcome.error || 'The server did not accept this change.', 422, 'REFUSED')
    // in_progress: ask again after the next pause
  }
  throw new ApiError(UNCONFIRMED_MESSAGE, 0, 'UNCONFIRMED')
}

/**
 * Saves changes on the server. Each change carries a key that stays the same when the same
 * save is tried again, so the server never applies it twice. Nothing is queued for later.
 */
export async function pushBusinessChanges(changes: SyncChange[]) {
  if (!changes.length) return { accepted: 0, numbers: [] as string[] }
  const numbers: string[] = []
  for (const change of changes) {
    // The server renumbers a bill whose number another device already used (INV-0012 → INV-0012-2).
    let number = typeof change.payload.number === 'string' ? change.payload.number : ''
    try {
      const response = await api.pushSyncChange(change)
      try { const stored = response.result?.payload ? JSON.parse(response.result.payload) as { number?: unknown } : null; if (typeof stored?.number === 'string') number = stored.number } catch { /* keep the requested number */ }
    } catch (error) {
      if (!uncertain(error)) throw error
      const confirmed = await reconcileChange(change)
      if (confirmed.number) number = confirmed.number
    }
    if (number) numbers.push(number)
  }
  return { accepted: changes.length, numbers }
}

/** A key for a save that is the same when the same details are sent again, and new when they change. */
export function contentKey(prefix: string, payload: Record<string, unknown>) {
  const { updatedAt: _updatedAt, originDevice: _originDevice, ...rest } = payload
  const text = JSON.stringify(rest)
  let hash = 0x811c9dc5
  for (let i = 0; i < text.length; i++) { hash ^= text.charCodeAt(i); hash = Math.imul(hash, 0x01000193) >>> 0 }
  return `${prefix}#${hash.toString(36)}`
}

export { refUid } from '../../../backend/src/reportlib/ids.js'

/** India-time calendar date as YYYY-MM-DD, the format the app stores bill dates in. */
export function indiaToday(now = new Date()) {
  return new Date(now.getTime() + 330 * 60 * 1000).toISOString().slice(0, 10)
}

/** New uid for a record created on the web; phones store it as the row's uid. */
export function newUid() { return crypto.randomUUID() }

/** Push one record in the app's sync format. The idempotency key is derived from the uid, so a retry never duplicates it. */
export async function pushRecord(businessId: string, entity: string, uid: string, payload: Record<string, unknown>, op: SyncChange['op'] = 'create') {
  const body = { ...payload, uid, originDevice: 'web', updatedAt: new Date().toISOString() }
  return pushBusinessChanges([{ businessId, entity, entityId: uid, op, payload: body, idempotencyKey: `web#${entity}#${uid}#${op}#${op === 'create' ? '' : body.updatedAt}` }])
}
