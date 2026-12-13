import { describe, expect, it } from './expect.js'
import { calculateLine, calculateQuote, dartRound, isSameState, nextInvoiceNumber, resolveInvoiceStatus, rupeesToPaise, stateCode } from '../../src/reportlib/billing.js'

describe('billing engine (Flutter parity)', () => {
  it('rounds halves away from zero like Dart', () => {
    expect(dartRound(2.5)).toBe(3)
    expect(dartRound(-2.5)).toBe(-3)
    expect(dartRound(-2.4)).toBe(-2)
  })

  it('splits intra-state GST into CGST and SGST', () => {
    const quote = calculateQuote({ lines: [{ quantity: 2, price: 10_000, gstRate: 18 }], businessState: 'Karnataka', customerState: 'KA' })
    expect(quote).toMatchObject({ subtotal: 20_000, taxable: 20_000, cgst: 1_800, sgst: 1_800, igst: 0, roundOff: 0, total: 23_600, intraState: true })
  })

  it('charges IGST across states and when the customer state is unknown', () => {
    expect(calculateQuote({ lines: [{ quantity: 1, price: 10_000, gstRate: 12 }], businessState: 'Karnataka', customerState: 'Kerala' })).toMatchObject({ igst: 1_200, cgst: 0, total: 11_200, intraState: false })
    expect(calculateQuote({ lines: [{ quantity: 1, price: 10_000, gstRate: 12 }], businessState: 'Karnataka' }).igst).toBe(1_200)
  })

  it('backs tax out of tax-inclusive prices', () => {
    const line = calculateLine({ quantity: 1, price: 11_800, gstRate: 18, taxIncluded: true })
    expect(line).toMatchObject({ lineTotal: 11_800, taxable: 10_000, tax: 1_800 })
  })

  it('rounds the grand total to the rupee and records the round-off', () => {
    const quote = calculateQuote({ lines: [{ quantity: 1, price: 9_999, gstRate: 5 }], intraStateOverride: false })
    expect(quote).toMatchObject({ taxable: 9_999, igst: 500, roundOff: 1, total: 10_500 })
  })

  it('applies line and invoice discounts before tax, scaling tax pro rata', () => {
    const quote = calculateQuote({ lines: [{ quantity: 2, price: 10_000, gstRate: 18, discountPercent: 10 }], invoiceDiscount: { type: 'percent', value: 10 }, intraStateOverride: true })
    expect(quote).toMatchObject({ subtotal: 20_000, itemDiscount: 2_000, invoiceDiscount: 1_800, taxable: 16_200, cgst: 1_458, sgst: 1_458, total: 19_100 })
    expect(calculateQuote({ lines: [{ quantity: 1, price: 500 }], invoiceDiscount: { type: 'flat', value: 9 } }).invoiceDiscount).toBe(500)
  })

  it('gives SGST the remainder when GST is odd', () => {
    const quote = calculateQuote({ lines: [{ quantity: 1, price: 100, gstRate: 5 }], intraStateOverride: true })
    expect(quote.cgst + quote.sgst).toBe(5)
    expect([quote.cgst, quote.sgst]).toEqual([3, 2])
  })

  it('resolves status and numbering like the app', () => {
    expect(resolveInvoiceStatus(10_000, 0)).toBe('Unpaid')
    expect(resolveInvoiceStatus(10_000, 4_000)).toBe('Partially paid')
    expect(resolveInvoiceStatus(10_000, 10_000)).toBe('Paid')
    expect(nextInvoiceNumber('inv', ['INV-0007', 'INV-0012', 'EST-0099', 'INV-0012-2'])).toBe('INV-0013')
    expect(nextInvoiceNumber(null, [])).toBe('INV-0001')
  })

  it('matches states by name, alias or GST code', () => {
    expect(stateCode('Tamil Nadu')).toBe('33')
    expect(stateCode('7')).toBe('07')
    expect(isSameState('New Delhi', '07')).toBe(true)
    expect(isSameState('Goa', 'Kerala')).toBe(false)
  })

  it('parses rupee input into paise', () => {
    expect(rupeesToPaise('1,250.5')).toBe(125_050)
    expect(rupeesToPaise('₹ 99')).toBe(9_900)
    expect(rupeesToPaise('12.345')).toBeNull()
    expect(rupeesToPaise('')).toBeNull()
  })
})
