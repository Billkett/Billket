import { describe, expect, it } from 'vitest'
import { checkFiling, eInvoiceRequest, eWayBillRequest, invoiceLines, resolveStateCode, splitLineTaxes, toUqc, type FilingParty } from './compliance'
import type { Invoice, InvoiceItem } from './api'
import type { LogRecord } from './syncLog'

const items: InvoiceItem[] = [
  { name: 'Speaker', hsn: '8518', quantity: 1, price: 149900, gstRate: 18, discount: 0, taxable: 149900, tax: 26982, unit: 'pc' },
  { name: 'A4 Paper', hsn: '4802', quantity: 3, price: 32000, gstRate: 18, discount: 0, taxable: 96000, tax: 17280, unit: 'ream' },
]
const invoice = { id: 'i1', number: 'INV-0011', customerName: 'Meera', date: '2026-12-04', subtotal: 245900, discount: 0, taxable: 245900, cgst: 22131, sgst: 22131, igst: 0, roundOff: -2, total: 290160, status: 'Unpaid', items } as Invoice
const seller: FilingParty = { gstin: '29AABCU9603R1ZM', name: 'Billket Superstore', address: 'MG Road', city: 'Bengaluru', pin: '560001', stateCode: '29' }
const buyer: FilingParty = { gstin: '29ABCDE1234F1Z5', name: 'Meera', address: 'Jayanagar', city: 'Bengaluru', pin: '560011', stateCode: '29' }

describe('e-invoice / e-way bill requests', () => {
  it('maps units to government codes', () => {
    expect([toUqc('pc'), toUqc('Kg'), toUqc('ream'), toUqc(''), toUqc('BOX')]).toEqual(['NOS', 'KGS', 'OTH', 'NOS', 'BOX'])
  })
  it('splits each line’s tax so the lines add up to the bill', () => {
    const lines = splitLineTaxes(items, { cgst: 22131, sgst: 22131, igst: 0 })
    expect(lines.reduce((s, l) => s + l.cgst, 0)).toBe(22131)
    expect(lines.reduce((s, l) => s + l.sgst, 0)).toBe(22131)
    expect(lines[0]).toMatchObject({ cgst: 13491, sgst: 13491, igst: 0 })
    const inter = splitLineTaxes(items, { cgst: 0, sgst: 0, igst: 44262 })
    expect(inter.map(l => l.igst)).toEqual([26982, 17280])
  })
  it('builds an IRN request with per-line tax and totals that match', () => {
    const req = eInvoiceRequest(invoice, seller, buyer, items)
    expect(req.items[1]).toMatchObject({ unit: 'OTH', hsn: '4802', cgstAmount: 8640, sgstAmount: 8640, totalItemValue: 96000 + 17280 })
    expect(req.items.reduce((s, i) => s + i.totalItemValue, 0) + req.roundOff).toBe(req.totalInvoiceValue)
    expect(req).toMatchObject({ sellerStateCode: '29', buyerPincode: '560011', placeOfSupply: '29' })
  })
  it('sends URP for unregistered buyers and a clean vehicle number', () => {
    const req = eWayBillRequest(invoice, seller, { ...buyer, gstin: '' }, items, { distanceKm: 12, vehicleNo: 'ka 01-ab 1234', mode: 'Road', transporterName: '', transporterId: '', transDocNo: '', transDocDate: '' })
    expect(req).toMatchObject({ toGstin: 'URP', vehicleNo: 'KA01AB1234', toStateCode: '29' })
  })
  it('lists what is missing before filing', () => {
    const missing = checkFiling('einvoice', { ...seller, pin: '' }, { ...buyer, gstin: '', pin: '12', address: '' }, [{ ...items[0], hsn: '' }], invoice)
    expect(missing.map(m => m.field)).toEqual(['seller.pin', 'buyer.gstin', 'buyer.pin', 'buyer.address', 'item.0'])
    expect(checkFiling('einvoice', seller, buyer, items, invoice)).toEqual([])
    expect(checkFiling('ewaybill', seller, { ...buyer, gstin: '' }, items, invoice)).toEqual([])
  })
  it('reads lines from the change log when the server copy has none, and resolves state codes', () => {
    const records = [{ entity: 'invoice', uid: 'u1', op: 'create', timestamp: '', data: { number: 'INV-0011', items: [{ name: 'Speaker', hsn: '8518', gst_rate: 18, quantity: 1, price: 149900, taxable: 149900, tax: 26982, unit: 'pc' }] } }] as LogRecord[]
    expect(invoiceLines({ ...invoice, items: [] }, records)[0]).toMatchObject({ name: 'Speaker', gstRate: 18, tax: 26982 })
    expect([resolveStateCode('', 'Karnataka'), resolveStateCode('07ABC', null), resolveStateCode(null, '33')]).toEqual(['29', '07', '33'])
  })
})
