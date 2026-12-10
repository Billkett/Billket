import { describe, expect, it } from 'vitest'
import { applyLogChanges, type LogRecord } from './syncLog'

const change = (entity: string, uid: string, op: string, data: Record<string, unknown>) => ({ entity, entityId: uid, op, payload: JSON.stringify({ uid, ...data }), timestamp: '2026-12-06T10:00:00Z' })

describe('sync log replay', () => {
  it('merges partial updates into the last snapshot', () => {
    const records = applyLogChanges(new Map(), [change('staff', 's1', 'create', { name: 'Ravi', pin: '1234' }), change('staff', 's1', 'upsert', { role: 'admin' })])
    expect(records.get('staff|s1')?.data).toMatchObject({ name: 'Ravi', pin: '1234', role: 'admin' })
  })

  it('keeps the last copy of a deleted record and forgets it if it comes back', () => {
    const deleted = new Map<string, LogRecord>()
    const records = applyLogChanges(new Map(), [change('staff', 's1', 'create', { name: 'Ravi' }), change('staff', 's1', 'delete', { is_active: 0 })], deleted)
    expect(records.has('staff|s1')).toBe(false)
    expect(deleted.get('staff|s1')?.data).toMatchObject({ name: 'Ravi', is_active: 0 })
    applyLogChanges(records, [change('staff', 's1', 'upsert', { name: 'Ravi', is_active: 1 })], deleted)
    expect(deleted.has('staff|s1')).toBe(false)
    expect(records.get('staff|s1')?.data.is_active).toBe(1)
  })
})
