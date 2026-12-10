import { beforeEach, describe, expect, it } from 'vitest'
import { clearPendingPlan, pendingPlan, rememberPlan } from './pendingPlan'

const store = () => { const data = new Map<string, string>(); return { getItem: (k: string) => data.get(k) ?? null, setItem: (k: string, v: string) => { data.set(k, v) }, removeItem: (k: string) => { data.delete(k) }, clear: () => data.clear() } }

describe('plan chosen before signing in', () => {
  beforeEach(() => { Object.assign(globalThis, { localStorage: store() }) })
  it('is kept for a day', () => {
    rememberPlan('gold', 1_000)
    expect(pendingPlan(1_000 + 60_000)).toBe('gold')
    expect(pendingPlan(1_000 + 25 * 3_600_000)).toBeNull()
  })
  it('ignores the free plan and unknown values', () => {
    rememberPlan('free'); expect(pendingPlan()).toBeNull()
    rememberPlan('platinum'); expect(pendingPlan()).toBeNull()
  })
  it('can be cleared', () => {
    rememberPlan('silver'); clearPendingPlan(); expect(pendingPlan()).toBeNull()
  })
})
