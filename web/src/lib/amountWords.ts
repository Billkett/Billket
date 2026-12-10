// Amount in words, Indian numbering (lakh, crore), as printed on GST invoices.
const ONES = ['', 'One', 'Two', 'Three', 'Four', 'Five', 'Six', 'Seven', 'Eight', 'Nine', 'Ten', 'Eleven', 'Twelve', 'Thirteen', 'Fourteen', 'Fifteen', 'Sixteen', 'Seventeen', 'Eighteen', 'Nineteen']
const TENS = ['', '', 'Twenty', 'Thirty', 'Forty', 'Fifty', 'Sixty', 'Seventy', 'Eighty', 'Ninety']

const upTo99 = (n: number) => n < 20 ? ONES[n] : `${TENS[Math.floor(n / 10)]}${n % 10 ? ` ${ONES[n % 10]}` : ''}`
const upTo999 = (n: number) => [n >= 100 ? `${ONES[Math.floor(n / 100)]} Hundred` : '', n % 100 ? upTo99(n % 100) : ''].filter(Boolean).join(' ')

/** A whole number in words: 2391 -> "Two Thousand Three Hundred Ninety One". */
export function numberInWords(value: number): string {
  let n = Math.floor(Math.abs(value))
  if (n === 0) return 'Zero'
  const parts: string[] = []
  const crore = Math.floor(n / 10_000_000); n %= 10_000_000
  const lakh = Math.floor(n / 100_000); n %= 100_000
  const thousand = Math.floor(n / 1000); n %= 1000
  if (crore) parts.push(`${numberInWords(crore)} Crore`)
  if (lakh) parts.push(`${upTo99(lakh)} Lakh`)
  if (thousand) parts.push(`${upTo99(thousand)} Thousand`)
  if (n) parts.push(upTo999(n))
  return parts.join(' ')
}

/** Paise as the words line of an invoice: 239100 -> "Indian Rupees Two Thousand Three Hundred Ninety One Only". */
export function rupeesInWords(paise: number): string {
  const total = Math.round(Math.abs(paise))
  const rupees = Math.floor(total / 100)
  const rest = total % 100
  return `Indian Rupees ${numberInWords(rupees)}${rest ? ` and ${upTo99(rest)} Paise` : ''} Only`
}
