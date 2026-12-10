import { describe, expect, it } from 'vitest'
import { numberInWords, rupeesInWords } from './amountWords'

describe('amount in words', () => {
  it('uses Indian numbering', () => {
    expect(numberInWords(0)).toBe('Zero')
    expect(numberInWords(15)).toBe('Fifteen')
    expect(numberInWords(90)).toBe('Ninety')
    expect(numberInWords(2391)).toBe('Two Thousand Three Hundred Ninety One')
    expect(numberInWords(100000)).toBe('One Lakh')
    expect(numberInWords(1234567)).toBe('Twelve Lakh Thirty Four Thousand Five Hundred Sixty Seven')
    expect(numberInWords(10_00_00_000)).toBe('Ten Crore')
    expect(numberInWords(1_25_00_00_001)).toBe('One Hundred Twenty Five Crore One')
  })
  it('writes rupees and paise', () => {
    expect(rupeesInWords(239100)).toBe('Indian Rupees Two Thousand Three Hundred Ninety One Only')
    expect(rupeesInWords(50)).toBe('Indian Rupees Zero and Fifty Paise Only')
    expect(rupeesInWords(1000005)).toBe('Indian Rupees Ten Thousand and Five Paise Only')
  })
})
