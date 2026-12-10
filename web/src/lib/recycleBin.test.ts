import { beforeEach, describe, expect, it, vi } from 'vitest'
import type { LogRecord } from './syncLog'

const pushed: { entity: string; uid: string; payload: Record<string, unknown>; op: string }[] = []
vi.mock('./sync', () => ({
  newUid: () => 'new-uid',
  pushRecord: async (_business: string, entity: string, uid: string, payload: Record<string, unknown>, op = 'create') => { pushed.push({ entity, uid, payload, op }); return { accepted: 1, numbers: [] } },
}))
const { binEntries, restoreEntry } = await import('./recycleBin')

const NOW = Date.parse('2026-12-06T12:00:00Z')
const bin = (uid: string, data: Record<string, unknown>): LogRecord => ({ uid, entity: 'txn_recycle_bin', op: 'upsert', timestamp: '', data: { uid, ...data } })

describe('recycle bin', () => {
  beforeEach(() => { pushed.length = 0 })

  it('keeps only the last 12 hours, newest first', () => {
    const entries = binEntries([
      bin('a', { entity: 'customer', title: 'Old', deleted_at: '2026-12-05T23:00:00Z', snapshot: '{}' }),
      bin('b', { entity: 'customer', title: 'Recent', deleted_at: '2026-12-06T10:00:00Z', snapshot: '{"uid":"c1"}' }),
      bin('c', { entity: 'payment', title: 'Newer', deleted_at: '2026-12-06T11:00:00Z', snapshot: '{}' }),
    ], NOW)
    expect(entries.map(entry => entry.title)).toEqual(['Newer', 'Recent'])
    expect(entries[1].snapshot).toEqual({ uid: 'c1' })
  })

  it('restores a customer by re-activating it and marks the entry restored', async () => {
    const [entry] = binEntries([bin('b', { entity: 'customer', title: 'Sharma Traders', deleted_at: '2026-12-06T10:00:00Z', snapshot: '{"id":7,"uid":"cust-1"}' })], NOW)
    const message = await restoreEntry('biz', entry, [])
    expect(message).toBe('Restored Sharma Traders')
    expect(pushed[0]).toMatchObject({ entity: 'customer', uid: 'cust-1', op: 'upsert', payload: { inactive: 0 } })
    expect(pushed[1]).toMatchObject({ entity: 'txn_recycle_bin', uid: 'b', op: 'upsert', payload: { restored_as: 'Restored Sharma Traders' } })
  })

  it('restores a deleted bill as a new record without the phone’s local ids', async () => {
    const [entry] = binEntries([bin('i', { entity: 'invoice', title: 'Invoice INV-9', deleted_at: '2026-12-06T10:00:00Z', snapshot: JSON.stringify({ id: 4, business_id: 1, uid: 'old', customer_id: 3, number: 'INV-9', total: 1000, items: [{ name: 'Pen' }] }) })], NOW)
    await restoreEntry('biz', entry, [])
    expect(pushed[0].entity).toBe('invoice')
    expect(pushed[0].uid).toBe('new-uid')
    expect(pushed[0].payload).toEqual({ number: 'INV-9', total: 1000, items: [{ name: 'Pen' }] })
  })

  it('restores staff from the last copy before the delete', async () => {
    const [entry] = binEntries([bin('s', { entity: 'staff', title: 'Ravi', deleted_at: '2026-12-06T10:00:00Z', snapshot: '{"id":2,"uid":"st-1"}' })], NOW)
    const deleted: LogRecord[] = [{ uid: 'st-1', entity: 'staff', op: 'upsert', timestamp: '', data: { uid: 'st-1', name: 'Ravi', phone: '9800000000', pin: '1234', role: 'cashier', is_active: 1 } }]
    await restoreEntry('biz', entry, deleted)
    expect(pushed[0]).toMatchObject({ entity: 'staff', uid: 'st-1', payload: { name: 'Ravi', phone: '9800000000', is_active: 1 } })
  })

  it('explains when a staff member cannot be restored', async () => {
    const [entry] = binEntries([bin('s', { entity: 'staff', title: 'Ravi', deleted_at: '2026-12-06T10:00:00Z', snapshot: '{"id":2,"uid":"st-1"}' })], NOW)
    await expect(restoreEntry('biz', entry, [])).rejects.toThrow(/never shared/)
  })
})
