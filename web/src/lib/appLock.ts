/**
 * The app lock (Session.verifyPin / setPin, Repository.shareAppLock): one 4-digit PIN for the business,
 * shared between devices as a txn_app_lock record holding its hash. The hash is the app's djb2 kept to 31 bits,
 * so a PIN set on a phone unlocks the web and the other way round. 3 wrong tries lock it for 30 minutes (LoginGuard).
 */
import type { LogRecord } from './syncLog'

export function pinHash(pin: string) {
  let hash = 5381
  for (let index = 0; index < pin.length; index += 1) hash = (Math.imul(hash, 33) + pin.charCodeAt(index)) | 0
  return String(hash & 0x7fffffff)
}

export function sharedLock(records: LogRecord[] | undefined) {
  const latest = (records ?? []).filter(record => record.entity === 'txn_app_lock').sort((a, b) => a.timestamp.localeCompare(b.timestamp)).at(-1)
  return { uid: latest?.uid ?? null, hash: String(latest?.data.pin_hash ?? '') }
}

export const MAX_ATTEMPTS = 3
export const LOCK_MINUTES = 30
const guardKey = (businessId: string) => `billket.applock.guard.${businessId}`
type Guard = { count: number; until?: number }
const readGuard = (businessId: string): Guard => { try { return JSON.parse(localStorage.getItem(guardKey(businessId)) ?? '') as Guard } catch { return { count: 0 } } }

/** Minutes left on a lock-out after too many wrong PINs, or 0. */
export function lockedMinutes(businessId: string, now = Date.now()) {
  const guard = readGuard(businessId)
  return guard.until && guard.until > now ? Math.ceil((guard.until - now) / 60_000) : 0
}
/** Records a wrong PIN; returns tries left (0 = now locked out). */
export function recordFailure(businessId: string, now = Date.now()) {
  const guard = readGuard(businessId)
  const count = (guard.until && guard.until <= now ? 0 : guard.count) + 1
  const next: Guard = count >= MAX_ATTEMPTS ? { count, until: now + LOCK_MINUTES * 60_000 } : { count }
  localStorage.setItem(guardKey(businessId), JSON.stringify(next))
  return Math.max(0, MAX_ATTEMPTS - count)
}
export function recordSuccess(businessId: string) { localStorage.removeItem(guardKey(businessId)) }

// Unlocked for this browser tab only: like the app, a fresh start asks for the PIN again.
const unlockKey = (businessId: string) => `billket.applock.open.${businessId}`
export const isUnlocked = (businessId: string, hash: string) => sessionStorage.getItem(unlockKey(businessId)) === hash
export const markUnlocked = (businessId: string, hash: string) => sessionStorage.setItem(unlockKey(businessId), hash)
export const markLocked = (businessId: string) => sessionStorage.removeItem(unlockKey(businessId))

export const LOCK_EVENT = 'billket:lock'
export const lockNow = () => window.dispatchEvent(new Event(LOCK_EVENT))
