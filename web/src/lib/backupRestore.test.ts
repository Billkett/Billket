import { describe, expect, it } from 'vitest'
import { planRestore, readBackupFile, restoreChanges } from './backupRestore'
import type { LogRecord } from './syncLog'

const rec = (entity: string, uid: string, op = 'upsert', timestamp = '2026-12-01'): LogRecord => ({ entity, uid, op, data: { name: uid }, timestamp })
const file = (records: LogRecord[], id = 'biz') => JSON.stringify({ app: 'Billket', kind: 'web-backup', version: 1, exportedAt: '', business: { id, name: 'Shop' }, records })

describe('backup restore', () => {
  it('rejects other files and other businesses', () => {
    expect(() => readBackupFile('nope', 'biz')).toThrow(/not a Billket backup/)
    expect(() => readBackupFile(file([], 'other'), 'biz')).toThrow(/belongs to Shop/)
  })
  it('re-sends only records the server lost, parties first, deletions kept', () => {
    const backup = readBackupFile(file([rec('invoice', 'i1', 'create'), rec('customer', 'c1'), rec('customer', 'c2'), rec('product', 'p9')]), 'biz')
    const plan = planRestore(backup, [rec('customer', 'c1')], [rec('product', 'p9')])
    expect(plan.missing.map(item => item.uid)).toEqual(['c2', 'i1'])
    expect([plan.present, plan.deleted]).toEqual([1, 1])
    const changes = restoreChanges('biz', plan, 'now')
    expect(changes.map(change => change.op)).toEqual(['upsert', 'create'])
    expect(changes[1].payload).toMatchObject({ uid: 'i1', originDevice: 'web' })
  })
})
