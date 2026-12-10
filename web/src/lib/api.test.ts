import { describe, expect, it } from 'vitest'
import { businessQueryKey, isSafeApiUrl } from './api'

describe('businessQueryKey', () => {
  it('keeps cached data isolated by business and resource', () => {
    expect(businessQueryKey('business-a', 'invoices')).not.toEqual(businessQueryKey('business-b', 'invoices'))
    expect(businessQueryKey('business-a', 'invoices')).not.toEqual(businessQueryKey('business-a', 'products'))
  })

  it('uses a stable sentinel before a business is selected', () => {
    expect(businessQueryKey(undefined, 'summary')).toEqual(['business-data', 'none', 'summary'])
  })

  it('allows HTTPS or loopback development API transport only', () => {
    expect(isSafeApiUrl('https://api.example.test')).toBe(true)
    expect(isSafeApiUrl('http://localhost:4000')).toBe(true)
    expect(isSafeApiUrl('http://127.0.0.1:4000')).toBe(true)
    expect(isSafeApiUrl('http://api.example.test')).toBe(false)
    expect(isSafeApiUrl('http://api.example.test', true)).toBe(true)
    expect(isSafeApiUrl('https://api.example.test', true)).toBe(true)
    expect(isSafeApiUrl('invalid-url')).toBe(false)
  })
})
