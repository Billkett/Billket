import { describe, expect, it } from 'vitest'
import { maskText } from './monitoring'

describe('maskText', () => {
  it('masks phone numbers, emails, GSTIN and PAN before an error is reported', () => {
    expect(maskText('Customer 9876543210 not found')).toBe('Customer [phone] not found')
    expect(maskText('+91 9876543210')).toBe('[phone]')
    expect(maskText('mail ravi.k@example.com failed')).toBe('mail [email] failed')
    expect(maskText('GSTIN 27AAPFU0939F1ZV invalid')).toBe('GSTIN [gstin] invalid')
    expect(maskText('PAN AAPFU0939F')).toBe('PAN [pan]')
  })
  it('leaves amounts and bill numbers alone', () => {
    expect(maskText('INV-0012 total 123456')).toBe('INV-0012 total 123456')
  })
})
