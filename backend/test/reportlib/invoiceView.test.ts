import { describe, expect, it } from './expect.js'
import { filterInvoices, summarizeInvoices } from '../../src/reportlib/invoiceView.js'
import type { Invoice } from '../../src/reportlib/model.js'

const invoices: Invoice[] = [
  { id: '1', number: 'INV-100', customerName: 'Asha Stores', date: '2026-02-01', subtotal: 10_000, discount: 0, total: 12_500, amountPaid: 2_500, status: 'Finalized', items: [] },
  { id: '2', number: 'INV-101', customerName: 'Mohan Traders', date: '2026-02-02', subtotal: 7_500, discount: 0, total: 7_500, amountPaid: 7_500, status: 'Paid', items: [] },
]

describe('sales invoice view helpers', () => {
  it('filters by invoice number, customer and status, newest first', () => {
    expect(filterInvoices(invoices, 'asha', 'all').map(x => x.id)).toEqual(['1'])
    expect(filterInvoices(invoices, 'INV-101', 'paid').map(x => x.id)).toEqual(['2'])
    expect(filterInvoices(invoices, '', 'draft')).toEqual([])
    expect(filterInvoices(invoices, '', 'all').map(x => x.id)).toEqual(['2', '1'])
  })

  it('summarizes integer paise without losing precision', () => {
    expect(summarizeInvoices(invoices)).toEqual({ count: 2, totalValue: 20_000, outstanding: 10_000 })
  })
})
