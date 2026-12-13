import { describe, expect, it } from './expect.js'
import { buildTallyXml, tallyDate, tallyRupees, xmlEscape } from '../../src/reportlib/tally.js'
import type { Invoice } from '../../src/reportlib/model.js'

const invoice = (over: Partial<Invoice>): Invoice => ({ id: 'i1', number: 'INV-1', customerName: 'A & B', date: '2026-12-01', subtotal: 10000, discount: 0, taxable: 10000, cgst: 900, sgst: 900, igst: 0, roundOff: 0, total: 11800, status: 'Paid', items: [{ name: 'Pen', quantity: 2, price: 5000, gstRate: 18, discount: 0, unit: 'pc' }], ...over })
const all = { masters: true, sales: true, purchases: true, receipts: true, payments: true }

describe('tally export', () => {
  it('formats like the app', () => {
    expect(tallyDate('2026-12-01T10:00:00Z')).toBe('20261201')
    expect(tallyRupees(-12345)).toBe('123.45')
    expect(xmlEscape(`A & "B" <C>`)).toBe('A &amp; &quot;B&quot; &lt;C&gt;')
  })

  it('writes a balanced sales voucher and skips cancelled bills', () => {
    const result = buildTallyXml({ companyName: 'Shop', customers: [], suppliers: [], invoices: [invoice({}), invoice({ id: 'i2', number: 'INV-2', status: 'Cancelled' })], purchases: [], expenses: [], payments: [], filter: all })
    expect(result.sales).toBe(1)
    expect(result.ledgers).toBe(8)
    expect(result.xml).toContain('<PARTYLEDGERNAME>A &amp; B</PARTYLEDGERNAME>')
    expect(result.xml).toContain('<AMOUNT>-118.00</AMOUNT>')
    expect(result.xml).toContain('<LEDGERNAME>CGST</LEDGERNAME>')
    expect(result.xml).toContain('<ACTUALQTY>2 pc</ACTUALQTY>')
    expect(result.xml).not.toContain('INV-2')
  })

  it('respects the date range and the voucher switches', () => {
    const result = buildTallyXml({ companyName: 'Shop', customers: [], suppliers: [], invoices: [invoice({ date: '2026-10-01' })], purchases: [], expenses: [{ id: 'e1', category: 'Rent', amount: 500000, mode: 'Bank', date: '2026-12-02' }], payments: [], filter: { ...all, masters: false, from: '2026-12-01', to: '2026-12-31' } })
    expect(result.sales).toBe(0)
    expect(result.payments).toBe(1)
    expect(result.xml).toContain('<LEDGERNAME>Bank Account</LEDGERNAME>')
    expect(result.ledgers).toBe(0)
  })
})
