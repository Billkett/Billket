import { describe, expect, it } from 'vitest'
import { computeDemoInvoice, PLANS } from './marketingData'

describe('landing page GST demo', () => {
  const lines = [
    { id: 'a', name: 'Rice 5kg', qty: '2', rate: '450', gst: 5 },
    { id: 'b', name: 'Mixer', qty: '1', rate: '2499.99', gst: 18 },
  ]

  it('splits intra-state tax into CGST and SGST in paise', () => {
    const totals = computeDemoInvoice(lines, false)
    expect(totals.taxable).toBe(90_000 + 249_999)
    expect(totals.cgst + totals.sgst).toBe(4_500 + 45_000)
    expect(totals.igst).toBe(0)
    expect(totals.total).toBe(339_999 + 49_500)
  })

  it('uses IGST for inter-state supply and ignores invalid input', () => {
    const totals = computeDemoInvoice([...lines, { id: 'c', name: '', qty: 'abc', rate: '-5', gst: 28 }], true)
    expect(totals.igst).toBe(49_500)
    expect(totals.cgst).toBe(0)
    expect(totals.total).toBe(389_499)
  })

  it('keeps web access aligned with the Silver-and-above server rule', () => {
    expect(PLANS.filter(plan => plan.web).map(plan => plan.tier)).toEqual(['silver', 'gold', 'business_pro'])
  })
})
