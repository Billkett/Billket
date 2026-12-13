import { describe, expect, it } from './expect.js'
import { gstr2b } from '../../src/reportlib/reports.js'
import type { Party } from '../../src/reportlib/model.js'
import type { PurchaseBill } from '../../src/reportlib/purchases.js'

const bill = (over: Partial<PurchaseBill>): PurchaseBill => ({ id: 'b1', uid: 'u1', number: 'PUR-1', supplierName: 'Sharma', date: '2026-12-02', total: 11800, paid: 0, outstanding: 11800, status: 'Unpaid', mode: 'Credit', notes: null, lines: [{ name: 'Pen', quantity: 2, price: 5000, gstRate: 18 }], ...over })
const range = { from: '2026-12-01', to: '2026-12-31' }

describe('GSTR-2B matching', () => {
  it('matches suppliers with a GSTIN and splits tax by state', () => {
    const suppliers = [{ id: 's1', name: 'Sharma', gstin: '29ABCDE1234F1Z5', state: 'Karnataka' } as Party, { id: 's2', name: 'Delhi Co', gstin: '07ABCDE1234F1Z5', state: 'Delhi' } as Party]
    const [local, inter, missing] = gstr2b([bill({}), bill({ id: 'b2', number: 'PUR-2', supplierName: 'Delhi Co', date: '2026-12-01' }), bill({ id: 'b3', number: 'PUR-3', supplierName: 'Cash vendor', date: '2026-11-30' }), bill({ id: 'b4', supplierName: 'X', date: '2026-12-01' })].slice(0, 3).concat(bill({ id: 'b4', number: 'PUR-4', supplierName: 'Unknown', date: '2026-12-01' })), suppliers, 'Karnataka', range)
    expect(local).toMatchObject({ number: 'PUR-1', matched: true, eligible: true, taxable: 10000, cgst: 900, sgst: 900, igst: 0 })
    expect(inter).toMatchObject({ supplier: 'Delhi Co', igst: 1800, cgst: 0 })
    expect(missing).toMatchObject({ supplier: 'Unknown', matched: false, eligible: false })
  })
})
