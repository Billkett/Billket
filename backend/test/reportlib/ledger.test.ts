import { describe, expect, it } from './expect.js'
import { allocate, invoiceBalances } from '../../src/reportlib/ledger.js'
import type { Invoice, Payment } from '../../src/reportlib/model.js'

const inv = (id: string, number: string, total: number, amountPaid = 0, status = 'Unpaid') => ({ id, number, total, amountPaid, status, customerName: 'A', date: '2026-01-01', subtotal: total, discount: 0, items: [] }) as Invoice
const pay = (amount: number, extra: Partial<Payment>) => ({ id: String(Math.random()), amount, mode: 'Cash', date: '2026-01-02', type: 'in', ...extra }) as Payment

describe('invoiceBalances', () => {
  it('adds later receipts to the stored amount paid', () => {
    const b = invoiceBalances([inv('1', 'INV-0001', 10000, 2000)], [pay(3000, { invoiceNumber: 'INV-0001', reference: 'receipt' }), pay(2000, { invoiceNumber: 'INV-0001', reference: 'initial_sale' })])
    expect(b.get('1')).toEqual({ paid: 5000, outstanding: 5000, status: 'Partially paid' })
  })
  it('caps at the total and ignores payments out', () => {
    const b = invoiceBalances([inv('1', 'INV-0001', 10000)], [pay(30000, { invoiceId: '1' }), pay(500, { invoiceId: '1', type: 'out' })])
    expect(b.get('1')).toEqual({ paid: 10000, outstanding: 0, status: 'Paid' })
  })
  it('cancelled bills owe nothing', () => {
    expect(invoiceBalances([inv('1', 'X', 500, 0, 'Cancelled')], []).get('1')?.outstanding).toBe(0)
  })
})

describe('allocate', () => {
  it('fills bills in order and leaves the rest as advance', () => {
    expect(allocate(7000, [{ id: 'a', outstanding: 5000 }, { id: 'b', outstanding: 5000 }])).toEqual({ allocations: [{ id: 'a', amount: 5000 }, { id: 'b', amount: 2000 }], advance: 0 })
    expect(allocate(7000, [{ id: 'a', outstanding: 5000 }])).toEqual({ allocations: [{ id: 'a', amount: 5000 }], advance: 2000 })
  })
})
