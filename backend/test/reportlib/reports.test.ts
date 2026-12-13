import { describe, expect, it } from './expect.js'
import { balanceSheet, cashFlow, gstSummary, hsnSummary, partyStatement, presetRange, profitAndLoss, toCsv } from '../../src/reportlib/reports.js'
import type { Expense, Invoice, Party, Payment, Product } from '../../src/reportlib/model.js'

const range = { from: '2026-12-01', to: '2026-12-31' }
const product = { id: 'p1', name: 'Pen', gstRate: 18, salePrice: 1000, stock: 10, lowStockThreshold: 2, purchasePrice: 600, costAverage: 500 } as Product
const invoice = (over: Partial<Invoice> = {}) => ({ id: 'i1', number: 'INV-1', customerId: 'c1', customerName: 'Meera', date: '2026-12-05', subtotal: 2000, discount: 0, taxable: 2000, cgst: 180, sgst: 180, igst: 0, total: 2360, amountPaid: 1000, status: 'Partially paid', items: [{ productId: 'p1', name: 'Pen', hsn: '9608', quantity: 2, price: 1000, gstRate: 18, discount: 0, taxable: 2000, tax: 360, unit: 'pc' }], ...over }) as Invoice
const customer = { id: 'c1', name: 'Meera', openingBalance: 0, gstin: '29AABCU9603R1ZM', state: 'Karnataka' } as Party

describe('reports', () => {
  it('builds the financial year from April', () => {
    expect(presetRange('fy', new Date('2026-02-10T06:00:00Z'))).toEqual({ from: '2025-04-01', to: '2026-02-10' })
    expect(presetRange('last_month', new Date('2026-03-15T06:00:00Z'))).toEqual({ from: '2026-02-01', to: '2026-02-28' })
  })
  it('profit and loss uses taxable sales, average cost and non-purchase expenses', () => {
    const expenses = [{ id: 'e', category: 'Rent', amount: 300, mode: 'Cash', date: '2026-12-02' }, { id: 'p', category: 'Purchase', amount: 900, mode: 'Credit', date: '2026-12-02' }] as Expense[]
    const pl = profitAndLoss({ invoices: [invoice(), invoice({ id: 'x', status: 'Cancelled' })], expenses, payments: [], products: [product], creditNotes: [], range })
    expect(pl).toMatchObject({ grossSales: 2000, cogs: 1000, grossProfit: 1000, totalExpenses: 300, netProfit: 700, purchases: 900, taxCollected: 360 })
  })
  it('GST summary splits B2B and nets input credit', () => {
    const g = gstSummary({ invoices: [invoice()], customers: [customer], purchases: [{ id: 'b', uid: 'b', number: 'PUR-1', supplierName: 'S', date: '2026-12-03', total: 1180, paid: 0, outstanding: 1180, status: 'Unpaid', mode: 'Credit', notes: null, lines: [{ name: 'Pen', quantity: 1, price: 1000, gstRate: 18 }] }], creditNotes: [], range })
    expect(g).toMatchObject({ b2b: 1, b2c: 0, outputTax: 360, inputTax: 180, netCgst: 90, netSgst: 90, netPayable: 180 })
  })
  it('HSN summary groups by code and rate', () => {
    expect(hsnSummary([invoice(), invoice({ id: 'i2' })], range)[0]).toMatchObject({ hsn: '9608', quantity: 4, taxable: 4000, cgst: 360, sgst: 360 })
  })
  it('party statement runs a balance', () => {
    const payments = [{ id: 'y', amount: 1000, mode: 'Cash', date: '2026-12-05', type: 'in', partyId: 'c1', reference: 'initial_sale' }] as Payment[]
    const s = partyStatement({ party: { ...customer, openingBalance: 500 }, type: 'customer', invoices: [invoice()], payments, purchases: [], notes: [], partyUid: 'c1' })
    expect(s.opening).toBe(500)
    expect(s.closing).toBe(1860)
  })
  it('cash flow separates cash and bank and ignores credit', () => {
    const f = cashFlow({ payments: [{ id: '1', amount: 500, mode: 'Cash', date: '2026-11-20', type: 'in' }, { id: '2', amount: 700, mode: 'UPI', date: '2026-12-02', type: 'in' }] as Payment[], expenses: [{ id: 'e', category: 'Rent', amount: 200, mode: 'Cash', date: '2026-12-03' }, { id: 'f', category: 'Rent', amount: 99, mode: 'Credit', date: '2026-12-03' }] as Expense[], range })
    expect(f).toMatchObject({ opening: 500, inBank: 700, outCash: 200, closing: 1000, closingCash: 300, closingBank: 700 })
  })
  it('balance sheet values stock at average cost', () => {
    expect(balanceSheet({ invoices: [], payments: [], expenses: [], purchases: [], products: [product], customers: [], suppliers: [], notes: [] })).toMatchObject({ stock: 5000, totalAssets: 5000, equity: 5000 })
  })
  it('quotes CSV cells', () => {
    expect(toCsv(['a', 'b'], [['x,y', 'say "hi"']])).toBe('a,b\r\n"x,y","say ""hi"""')
  })
})
