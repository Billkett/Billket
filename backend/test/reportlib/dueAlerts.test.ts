import { describe, expect, it } from './expect.js'
import { buildDueAlerts, daysUntil } from '../../src/reportlib/dueAlerts.js'
import type { Invoice, Payment, Product } from '../../src/reportlib/model.js'
import type { LogRecord } from '../../src/reportlib/logRecords.js'

describe('due alerts', () => {
  it('counts whole days', () => { expect([daysUntil('2026-12-08', '2026-12-06'), daysUntil('2026-12-01T10:00:00Z', '2026-12-06'), daysUntil(null, '2026-12-06')]).toEqual([2, -5, null]) })
  it('lists expiring products then unpaid bills, as the app does', () => {
    const products = [{ id: 'p1', name: 'Milk' }, { id: 'p2', name: 'Rice' }, { id: 'p3', name: 'Old', inactive: true }] as Product[]
    const records = [{ entity: 'product', uid: 'p1', op: 'upsert', data: { expiry_date: '2026-12-07' }, timestamp: '' }, { entity: 'product', uid: 'p2', op: 'upsert', data: { expiry_date: '2027-03-01' }, timestamp: '' }, { entity: 'product', uid: 'p3', op: 'upsert', data: { expiry_date: '2026-12-01' }, timestamp: '' }] as LogRecord[]
    const invoices = [
      { id: 'i1', number: 'INV-1', customerName: 'Meera', dueDate: '2026-12-01', total: 10000, amountPaid: 2000, status: 'Partially paid' },
      { id: 'i2', number: 'INV-2', customerName: '', dueDate: '2026-12-06', total: 5000, amountPaid: 0, status: 'Unpaid' },
      { id: 'i3', number: 'INV-3', customerName: 'Paid', dueDate: '2026-12-06', total: 5000, amountPaid: 0, status: 'Unpaid' },
      { id: 'i4', number: 'INV-4', customerName: 'Later', dueDate: '2026-12-30', total: 5000, amountPaid: 0, status: 'Unpaid' },
    ] as Invoice[]
    const payments = [{ id: 'pay', amount: 5000, type: 'in', invoiceId: 'i3', date: '2026-12-05', mode: 'Cash' }] as Payment[]
    const alerts = buildDueAlerts({ businessId: 'biz', products, invoices, payments, records, today: '2026-12-06' })
    expect(alerts.map(item => `${item.title}: ${item.detail}`)).toEqual(['Milk: expires in 1 day', 'INV-1 (Meera): ₹80.00 overdue by 5 days', 'INV-2: ₹50.00 due today'])
  })
})
