/**
 * Line-for-line port of the Flutter billing engine (app/lib/core/billing_engine.dart),
 * invoice numbering (app/lib/core/dates.dart) and state matching (app/lib/core/gst_service.dart).
 *
 * Phones replay a web invoice with the totals it carries, without recalculating them, so these
 * numbers must match the app to the paisa. All money is integer paise.
 */

/** Dart's num.round(): halves round away from zero (JavaScript's Math.round rounds -2.5 to -2). */
export function dartRound(value: number) {
  return value < 0 ? -Math.round(-value) : Math.round(value)
}

export type LineCalcInput = { quantity: number; price: number; discountPercent?: number; discountFlat?: number; gstRate?: number; taxIncluded?: boolean }
export type LineCalcResult = { quantity: number; price: number; lineTotal: number; discount: number; taxable: number; tax: number; gstRate: number; taxIncluded: boolean }
export type InvoiceDiscountInput = { type: '' | 'percent' | 'flat'; value: number }
export type QuoteResult = {
  lines: LineCalcResult[]
  subtotal: number
  itemDiscount: number
  invoiceDiscount: number
  taxable: number
  cgst: number
  sgst: number
  igst: number
  cess: number
  roundOff: number
  total: number
  intraState: boolean
  chargesSubtotal: number
  chargesTax: number
  tcsTotal: number
}

const taxOn = (taxable: number, rate: number) => (rate === 0 ? 0 : dartRound((taxable * rate) / 100))

export function lineTaxable(lineTotal: number, gstRate: number, taxIncluded: boolean) {
  if (!taxIncluded || gstRate === 0) return lineTotal
  return dartRound((lineTotal * 100) / (100 + gstRate))
}

export function calculateLine(input: LineCalcInput): LineCalcResult {
  const gstRate = input.gstRate ?? 0
  const taxIncluded = input.taxIncluded ?? false
  const lineTotal = dartRound(input.price * input.quantity)
  let discount = 0
  if ((input.discountPercent ?? 0) > 0) discount = dartRound((lineTotal * (input.discountPercent ?? 0)) / 100)
  else if ((input.discountFlat ?? 0) > 0) discount = (input.discountFlat ?? 0) >= lineTotal ? lineTotal : (input.discountFlat ?? 0)
  const taxable = lineTaxable(lineTotal - discount, gstRate, taxIncluded)
  return { quantity: input.quantity, price: input.price, lineTotal, discount, taxable, tax: taxOn(taxable, gstRate), gstRate, taxIncluded }
}

export function calculateQuote({
  lines,
  invoiceDiscount = { type: '', value: 0 },
  gstEnabled = true,
  businessTaxRegistered = true,
  businessState,
  customerState,
  intraStateOverride,
}: {
  lines: LineCalcInput[]
  invoiceDiscount?: InvoiceDiscountInput
  gstEnabled?: boolean
  businessTaxRegistered?: boolean
  businessState?: string | null
  customerState?: string | null
  intraStateOverride?: boolean | null
}): QuoteResult {
  const computed = lines.map(calculateLine)
  const subtotal = computed.reduce((sum, line) => sum + line.lineTotal, 0)
  const itemDiscount = computed.reduce((sum, line) => sum + line.discount, 0)
  let taxable = computed.reduce((sum, line) => sum + line.taxable, 0)

  let invoiceDiscountAmount = 0
  if (invoiceDiscount.type === 'percent' && invoiceDiscount.value > 0) invoiceDiscountAmount = dartRound((taxable * invoiceDiscount.value) / 100)
  else if (invoiceDiscount.type === 'flat' && invoiceDiscount.value > 0) invoiceDiscountAmount = dartRound(invoiceDiscount.value * 100)
  if (invoiceDiscountAmount > taxable) invoiceDiscountAmount = taxable
  const grossTaxable = taxable
  taxable -= invoiceDiscountAmount

  const anyRated = lines.some(line => (line.gstRate ?? 0) > 0)
  const effectiveGstEnabled = gstEnabled || anyRated
  const effectiveTaxRegistered = businessTaxRegistered || anyRated
  const sameState = businessState != null && customerState != null && isSameState(businessState, customerState)
  const intraState = effectiveGstEnabled && effectiveTaxRegistered && (intraStateOverride ?? sameState)

  let cgst = 0
  let sgst = 0
  let igst = 0
  if (effectiveGstEnabled && effectiveTaxRegistered) {
    const lineTax = computed.reduce((sum, line) => sum + line.tax, 0)
    const gst = grossTaxable === 0 ? 0 : dartRound((lineTax * taxable) / grossTaxable)
    if (intraState) {
      const half = dartRound(gst / 2)
      cgst = half
      sgst = gst - half
    } else {
      igst = gst
    }
  }

  const net = taxable + cgst + sgst + igst
  const roundOff = dartRound(net / 100) * 100 - net
  return { lines: computed, subtotal, itemDiscount, invoiceDiscount: invoiceDiscountAmount, taxable, cgst, sgst, igst, cess: 0, roundOff, total: net + roundOff, intraState, chargesSubtotal: 0, chargesTax: 0, tcsTotal: 0 }
}

/** Payment modes offered by the app (app/lib/core/models.dart → paymentModes). */
export const PAYMENT_MODES = ['Cash', 'UPI', 'Card', 'Bank transfer', 'Cheque', 'Credit', 'Other'] as const

export function resolveInvoiceStatus(total: number, amountPaid: number) {
  if (amountPaid <= 0) return 'Unpaid'
  if (total - amountPaid <= 0) return 'Paid'
  return 'Partially paid'
}

// ---------- Invoice numbering (InvoiceNumbering in dates.dart) ----------

export function formatInvoiceNumber(prefix: string | null | undefined, sequence: number) {
  const clean = (prefix ?? '').trim()
  return `${clean ? clean.toUpperCase() : 'INV'}-${String(sequence).padStart(4, '0')}`
}

export function extractSequence(number: string) {
  const match = /(\d+)$/.exec(number.trim())
  return match ? Number.parseInt(match[1], 10) : null
}

/** Next free number for the prefix: one above the highest existing sequence, skipping any taken number. */
export function nextInvoiceNumber(prefix: string | null | undefined, existingNumbers: string[], storedSequence = 0) {
  const head = `${(prefix ?? '').trim().toUpperCase() || 'INV'}-`
  const taken = new Set(existingNumbers.map(number => number.trim().toLowerCase()))
  let highest = storedSequence
  for (const number of existingNumbers) {
    if (!number.trim().toUpperCase().startsWith(head)) continue
    const sequence = extractSequence(number)
    if (sequence !== null && sequence > highest) highest = sequence
  }
  let candidate = highest + 1
  while (taken.has(formatInvoiceNumber(prefix, candidate).toLowerCase())) candidate += 1
  return formatInvoiceNumber(prefix, candidate)
}

// ---------- Indian states (IndianStates in gst_service.dart) ----------

export const STATE_CODES: Record<string, string> = {
  '01': 'Jammu and Kashmir', '02': 'Himachal Pradesh', '03': 'Punjab', '04': 'Chandigarh', '05': 'Uttarakhand', '06': 'Haryana',
  '07': 'Delhi', '08': 'Rajasthan', '09': 'Uttar Pradesh', '10': 'Bihar', '11': 'Sikkim', '12': 'Arunachal Pradesh', '13': 'Nagaland',
  '14': 'Manipur', '15': 'Mizoram', '16': 'Tripura', '17': 'Meghalaya', '18': 'Assam', '19': 'West Bengal', '20': 'Jharkhand',
  '21': 'Odisha', '22': 'Chhattisgarh', '23': 'Madhya Pradesh', '24': 'Gujarat', '26': 'Dadra and Nagar Haveli and Daman and Diu',
  '27': 'Maharashtra', '28': 'Andhra Pradesh', '29': 'Karnataka', '30': 'Goa', '31': 'Lakshadweep', '32': 'Kerala', '33': 'Tamil Nadu',
  '34': 'Puducherry', '35': 'Andaman and Nicobar Islands', '36': 'Telangana', '37': 'Andhra Pradesh', '38': 'Ladakh',
  '97': 'Other Territory', '99': 'Centre Jurisdiction',
}

const normState = (value: string) => value.trim().toLowerCase().replaceAll('&', 'and').replace(/\s+/g, ' ')

const NAME_TO_CODE: Record<string, string> = (() => {
  const map: Record<string, string> = {}
  for (const [code, name] of Object.entries(STATE_CODES)) map[normState(name)] = code
  const aliases: [string, string][] = [
    ['jammu & kashmir', '01'], ['jammu and kashmir', '01'], ['j&k', '01'], ['jk', '01'], ['delhi', '07'], ['new delhi', '07'], ['delhi ncr', '07'],
    ['nct of delhi', '07'], ['up', '09'], ['uttar pradesh', '09'], ['wb', '19'], ['west bengal', '19'], ['mp', '23'], ['madhya pradesh', '23'],
    ['daman and diu', '26'], ['dadra and nagar haveli', '26'], ['dadra & nagar haveli and daman & diu', '26'], ['dadra and nagar haveli and daman and diu', '26'],
    ['maharashtra', '27'], ['mh', '27'], ['andhra pradesh', '37'], ['ap', '37'], ['karnataka', '29'], ['ka', '29'], ['tamil nadu', '33'], ['tn', '33'],
    ['andaman and nicobar', '35'], ['andaman & nicobar islands', '35'], ['telangana', '36'], ['ts', '36'], ['tg', '36'], ['ladakh', '38'],
  ]
  for (const [alias, code] of aliases) map[normState(alias)] = code
  return map
})()

export function stateCode(codeOrName: string | null | undefined) {
  if (!codeOrName || !codeOrName.trim()) return null
  const trimmed = codeOrName.trim()
  if (STATE_CODES[trimmed]) return trimmed
  const padded = trimmed.padStart(2, '0')
  if (STATE_CODES[padded]) return padded
  return NAME_TO_CODE[normState(trimmed)] ?? null
}

export function isSameState(a: string | null | undefined, b: string | null | undefined) {
  if (a == null || b == null) return false
  const codeA = stateCode(a)
  const codeB = stateCode(b)
  if (codeA && codeB) return codeA === codeB
  return normState(a) === normState(b)
}

/** Sorted, de-duplicated state names for pickers (Andhra Pradesh appears once). */
export const STATE_NAMES = [...new Set(Object.values(STATE_CODES).filter(name => !['Other Territory', 'Centre Jurisdiction'].includes(name)))].sort((a, b) => a.localeCompare(b))

/** Rupees typed by a person → integer paise. Returns null for blank or invalid input. */
export function rupeesToPaise(value: string) {
  const clean = value.replace(/[,\s₹]/g, '')
  if (!clean) return null
  if (!/^\d+(\.\d{0,2})?$/.test(clean)) return null
  return dartRound(Number(clean) * 100)
}
