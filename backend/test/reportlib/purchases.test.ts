import { describe, expect, it } from './expect.js'
import { nextPurchaseNumber, parsePurchase, purchaseTotals } from '../../src/reportlib/purchases.js'
import type { Expense, Payment } from '../../src/reportlib/model.js'

const exp = (description: string, amount = 11800): Expense => ({ id: 'e1', category: 'Purchase', amount, mode: 'Credit', date: '2026-12-01T00:00:00.000Z', description, vendor: 'Acme' })

describe('purchases', () => {
  it('parses number, notes, items and the initial payment', () => {
    const bill = parsePurchase(exp('Purchase PUR-0004 from Acme — urgent<!--ITEMS:[{"name":"Pen","quantity":2,"price":5000,"gstRate":18}]-->'), [{ id: 'p', amount: 5000, mode: 'Cash', date: '2026-12-01', type: 'out', reference: 'initial_purchase', invoiceNumber: 'PUR-0004' } as Payment])
    expect(bill).toMatchObject({ number: 'PUR-0004', notes: 'urgent', supplierName: 'Acme', paid: 5000, outstanding: 6800, status: 'Partially paid', date: '2026-12-01' })
    expect(bill.lines[0]).toMatchObject({ name: 'Pen', quantity: 2, price: 5000, gstRate: 18 })
  })
  it('totals like createPurchase', () => {
    expect(purchaseTotals([{ quantity: 3, price: 333, gstRate: 18 }])).toEqual({ subtotal: 999, tax: 180, total: 1179 })
  })
  it('numbers after the highest PUR', () => {
    expect(nextPurchaseNumber([exp('Purchase PUR-0009 from A'), exp('Purchase PUR-0002 from B')])).toBe('PUR-0010')
    expect(nextPurchaseNumber([])).toBe('PUR-0001')
  })
})
