import { beforeEach, describe, expect, it } from 'vitest'
import { lockedMinutes, pinHash, recordFailure, recordSuccess, sharedLock } from './appLock'

const store = () => { const map = new Map<string, string>(); return { getItem: (key: string) => map.get(key) ?? null, setItem: (key: string, value: string) => void map.set(key, value), removeItem: (key: string) => void map.delete(key) } }

describe('app lock', () => {
  beforeEach(() => { Object.assign(globalThis, { localStorage: store(), sessionStorage: store() }) })
  it('hashes a PIN exactly like the app (Dart djb2, 31 bits)', () => {
    // Dart: var h = 5381; for (u in '1234'.codeUnits) h = ((h << 5) + h) + u; h.toUnsigned(31)
    expect(pinHash('1234')).toBe('2088290703')
    expect(pinHash('0000')).toBe('2088252485')
  })
  it('takes the newest shared PIN', () => {
    expect(sharedLock([{ entity: 'txn_app_lock', uid: '1', op: 'upsert', data: { pin_hash: 'a' }, timestamp: '2026-12-01' }, { entity: 'txn_app_lock', uid: '1', op: 'upsert', data: { pin_hash: 'b' }, timestamp: '2026-12-05' }]).hash).toBe('b')
    expect(sharedLock([]).hash).toBe('')
  })
  it('locks out for 30 minutes after 3 wrong PINs', () => {
    expect([recordFailure('b', 0), recordFailure('b', 0)]).toEqual([2, 1])
    expect(recordFailure('b', 0)).toBe(0)
    expect(lockedMinutes('b', 60_000)).toBe(29)
    expect(lockedMinutes('b', 31 * 60_000)).toBe(0)
    recordSuccess('b'); expect(lockedMinutes('b', 0)).toBe(0)
  })
})
