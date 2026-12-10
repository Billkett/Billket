/**
 * E-invoice (IRN) and e-way bill requests for /api/v1/einvoice/generate and /api/v1/ewaybill/generate.
 * All money is integer paise; the server converts to rupees. Every line carries its own tax so the line
 * totals add up to the invoice totals, which the government portal checks.
 */
import type { Business, Invoice, InvoiceItem, Party } from './api'
import type { LogRecord } from './syncLog'

export const GSTIN_PATTERN = /^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$/
export const PIN_PATTERN = /^[1-9][0-9]{5}$/
export const stateCodeOf = (gstin?: string | null) => (gstin && /^\d{2}/.test(gstin) ? gstin.slice(0, 2) : '')

const STATE_CODES: Record<string, string> = { 'jammu and kashmir': '01', 'himachal pradesh': '02', punjab: '03', chandigarh: '04', uttarakhand: '05', haryana: '06', delhi: '07', rajasthan: '08', 'uttar pradesh': '09', bihar: '10', sikkim: '11', 'arunachal pradesh': '12', nagaland: '13', manipur: '14', mizoram: '15', tripura: '16', meghalaya: '17', assam: '18', 'west bengal': '19', jharkhand: '20', odisha: '21', chhattisgarh: '22', 'madhya pradesh': '23', gujarat: '24', 'dadra and nagar haveli and daman and diu': '26', maharashtra: '27', karnataka: '29', goa: '30', lakshadweep: '31', kerala: '32', 'tamil nadu': '33', puducherry: '34', 'andaman and nicobar islands': '35', telangana: '36', 'andhra pradesh': '37', ladakh: '38' }
/** Two-digit GST state code from a GSTIN, a code, or a state name. */
export function resolveStateCode(gstin?: string | null, state?: string | null) {
  const fromGstin = stateCodeOf(gstin)
  if (fromGstin) return fromGstin
  const value = (state ?? '').trim()
  if (/^\d{2}$/.test(value)) return value
  return STATE_CODES[value.toLowerCase()] ?? ''
}

/** Government unit codes (UQC). Units the portal does not know go as OTH (others). */
const UQC: Record<string, string> = {
  pc: 'NOS', pcs: 'PCS', piece: 'PCS', pieces: 'PCS', no: 'NOS', nos: 'NOS', number: 'NOS', unit: 'UNT', units: 'UNT', unt: 'UNT',
  kg: 'KGS', kgs: 'KGS', kilogram: 'KGS', g: 'GMS', gm: 'GMS', gms: 'GMS', gram: 'GMS', grams: 'GMS', ton: 'TON', tonne: 'TON', quintal: 'QTL', qtl: 'QTL',
  l: 'LTR', lt: 'LTR', ltr: 'LTR', litre: 'LTR', liter: 'LTR', ml: 'MLT', kl: 'KLR', m: 'MTR', mtr: 'MTR', metre: 'MTR', meter: 'MTR', cm: 'CMS', km: 'KME',
  sqm: 'SQM', sqft: 'SQF', sqf: 'SQF', box: 'BOX', boxes: 'BOX', bag: 'BAG', bags: 'BAG', bottle: 'BTL', btl: 'BTL', can: 'CAN', carton: 'CTN', ctn: 'CTN',
  dozen: 'DOZ', doz: 'DOZ', pack: 'PAC', packet: 'PAC', pac: 'PAC', pair: 'PRS', pairs: 'PRS', roll: 'ROL', rolls: 'ROL', set: 'SET', sets: 'SET', bundle: 'BDL', bdl: 'BDL', tube: 'TUB', drum: 'DRM',
}
const KNOWN = new Set(Object.values(UQC).concat(['OTH', 'BUN', 'GGR', 'GRS', 'TBS', 'THD', 'UGS', 'YDS', 'CCM', 'CBM', 'NOS']))
export function toUqc(unit?: string | null) {
  const value = (unit ?? '').trim()
  if (!value) return 'NOS'
  if (KNOWN.has(value.toUpperCase())) return value.toUpperCase()
  return UQC[value.toLowerCase().replace(/\.$/, '')] ?? 'OTH'
}

/** The invoice's lines; phones keep them in the change log when the server copy has none. */
export function invoiceLines(invoice: Invoice, records: LogRecord[] = []): InvoiceItem[] {
  if (invoice.items?.length) return invoice.items
  const uid = invoice.syncUid
  const match = records.filter(record => (record.entity === 'invoice' || record.entity === 'invoices') && ((uid && record.uid === uid) || record.data.number === invoice.number)).at(-1)
  const raw = match?.data.items
  if (!Array.isArray(raw)) return []
  return raw.filter(item => item && typeof item === 'object').map((item: Record<string, unknown>) => {
    const quantity = Number(item.quantity) || 0, price = Math.round(Number(item.price) || 0), discount = Math.round(Number(item.discount) || 0)
    const taxable = item.taxable != null ? Math.round(Number(item.taxable)) : Math.max(0, Math.round(quantity * price) - discount)
    const gstRate = Number(item.gst_rate ?? item.gstRate) || 0
    return { name: String(item.name ?? 'Item'), hsn: (item.hsn as string) || null, quantity, price, discount, taxable, gstRate, tax: item.tax != null ? Math.round(Number(item.tax)) : Math.round(taxable * gstRate / 100), unit: (item.unit as string) || null }
  })
}

const lineTaxable = (item: InvoiceItem) => item.taxable ?? Math.max(0, Math.round(item.quantity * item.price) - (item.discount ?? 0))
const lineTax = (item: InvoiceItem) => item.tax ?? Math.round(lineTaxable(item) * item.gstRate / 100)

/** Splits each line's tax into CGST + SGST (same state) or IGST, then puts any rounding difference on the last line so lines add up to the bill. */
export function splitLineTaxes(items: InvoiceItem[], totals: { cgst: number; sgst: number; igst: number }) {
  const inter = totals.igst > 0
  const lines = items.map(item => {
    const tax = lineTax(item)
    const cgst = inter ? 0 : Math.floor(tax / 2)
    return { item, taxable: lineTaxable(item), tax, cgst, sgst: inter ? 0 : tax - cgst, igst: inter ? tax : 0 }
  })
  if (lines.length) {
    const last = lines[lines.length - 1]
    const sum = (key: 'cgst' | 'sgst' | 'igst') => lines.reduce((total, line) => total + line[key], 0)
    for (const key of ['cgst', 'sgst', 'igst'] as const) {
      const diff = totals[key] - sum(key)
      if (diff !== 0 && Math.abs(diff) <= lines.length) last[key] += diff
    }
    last.tax = last.cgst + last.sgst + last.igst
  }
  return lines
}

export type FilingParty = { gstin: string; name: string; address: string; city: string; pin: string; stateCode: string }
export type FilingCheck = { field: string; message: string }

export function sellerOf(business: Business): FilingParty {
  const gstin = (business.gstin ?? '').trim().toUpperCase()
  return { gstin, name: business.name, address: (business.address ?? '').trim(), city: (business.city ?? '').trim(), pin: (business.pinCode ?? '').trim(), stateCode: resolveStateCode(gstin, business.state) }
}
export function buyerOf(invoice: Invoice, party?: Party): FilingParty {
  const gstin = (party?.gstin ?? '').trim().toUpperCase()
  return { gstin, name: party?.name ?? invoice.customerName ?? 'Buyer', address: (party?.shippingAddress || party?.billingAddress || party?.address || '').trim(), city: (party?.city ?? '').trim(), pin: (party?.pin ?? '').trim(), stateCode: resolveStateCode(gstin, party?.state) }
}

/** Everything the portal will reject, worded so the user can fix it. Empty list = ready to file. */
export function checkFiling(kind: 'einvoice' | 'ewaybill', seller: FilingParty, buyer: FilingParty, items: InvoiceItem[], invoice: Invoice): FilingCheck[] {
  const problems: FilingCheck[] = []
  if (invoice.status?.toLowerCase() === 'cancelled') problems.push({ field: 'invoice', message: 'This invoice is cancelled.' })
  if (!GSTIN_PATTERN.test(seller.gstin)) problems.push({ field: 'seller.gstin', message: 'Add your business GSTIN in Business settings.' })
  if (!PIN_PATTERN.test(seller.pin)) problems.push({ field: 'seller.pin', message: 'Your business needs a 6-digit PIN code.' })
  if (seller.address.length < 3) problems.push({ field: 'seller.address', message: 'Your business needs an address.' })
  if (kind === 'einvoice' && !GSTIN_PATTERN.test(buyer.gstin)) problems.push({ field: 'buyer.gstin', message: 'An e-invoice needs the customer’s GSTIN (B2B sale).' })
  if (kind === 'ewaybill' && buyer.gstin && !GSTIN_PATTERN.test(buyer.gstin)) problems.push({ field: 'buyer.gstin', message: 'The customer GSTIN is not valid. Correct it or leave it empty for an unregistered buyer.' })
  if (!PIN_PATTERN.test(buyer.pin)) problems.push({ field: 'buyer.pin', message: 'The customer needs a 6-digit PIN code.' })
  if (buyer.address.length < 3) problems.push({ field: 'buyer.address', message: 'The customer needs an address.' })
  if (!buyer.stateCode && kind === 'ewaybill' && !buyer.gstin) problems.push({ field: 'buyer.state', message: 'The customer needs a state.' })
  if (!items.length) problems.push({ field: 'items', message: 'This invoice has no item lines. Edit the invoice and add its items.' })
  items.forEach((item, index) => { if (!/^\d{4,8}$/.test((item.hsn ?? '').trim())) problems.push({ field: `item.${index}`, message: `${item.name}: HSN/SAC code must be 4 to 8 digits.` }) })
  return problems
}

export function eInvoiceRequest(invoice: Invoice, seller: FilingParty, buyer: FilingParty, items: InvoiceItem[]) {
  const totals = { cgst: invoice.cgst ?? 0, sgst: invoice.sgst ?? 0, igst: invoice.igst ?? 0 }
  const lines = splitLineTaxes(items, totals)
  return {
    invoiceId: invoice.id, invoiceNumber: invoice.number, invoiceDate: invoice.date.slice(0, 10), supplyType: 'B2B', reverseCharge: false,
    sellerGstin: seller.gstin, sellerLegalName: seller.name, sellerTradeName: seller.name, sellerAddress: seller.address, sellerCity: seller.city || seller.address, sellerStateCode: seller.stateCode, sellerPincode: seller.pin,
    buyerGstin: buyer.gstin, buyerLegalName: buyer.name, buyerTradeName: buyer.name, buyerAddress: buyer.address, buyerCity: buyer.city || buyer.address, buyerStateCode: buyer.stateCode, buyerPincode: buyer.pin,
    placeOfSupply: resolveStateCode(null, invoice.placeOfSupply) || buyer.stateCode,
    taxableAmount: invoice.taxable ?? lines.reduce((sum, line) => sum + line.taxable, 0), cgstAmount: totals.cgst, sgstAmount: totals.sgst, igstAmount: totals.igst, cessAmount: invoice.cess ?? 0, roundOff: invoice.roundOff ?? 0, totalInvoiceValue: invoice.total,
    items: lines.map(({ item, taxable, cgst, sgst, igst }) => ({
      productName: item.name, hsn: (item.hsn ?? '').trim(), quantity: item.quantity, unit: toUqc(item.unit), unitPrice: item.price,
      grossAmount: Math.round(item.quantity * item.price), discount: item.discount ?? 0, taxableAmount: taxable, gstRate: item.gstRate,
      cgstAmount: cgst, sgstAmount: sgst, igstAmount: igst, cessAmount: 0, totalItemValue: taxable + cgst + sgst + igst,
    })),
  }
}

export type Transport = { distanceKm: number; vehicleNo: string; mode: string; transporterName: string; transporterId: string; transDocNo: string; transDocDate: string }
export function eWayBillRequest(invoice: Invoice, seller: FilingParty, buyer: FilingParty, items: InvoiceItem[], transport: Transport) {
  const totals = { cgst: invoice.cgst ?? 0, sgst: invoice.sgst ?? 0, igst: invoice.igst ?? 0 }
  const lines = splitLineTaxes(items, totals)
  return {
    invoiceNumber: invoice.number, invoiceDate: invoice.date.slice(0, 10), subSupplyType: '1', docType: 'INV', transType: 'Regular',
    fromGstin: seller.gstin, fromTradeName: seller.name, fromAddress: seller.address, fromCity: seller.city || seller.address, fromPincode: seller.pin, fromStateCode: seller.stateCode,
    toGstin: buyer.gstin || 'URP', toTradeName: buyer.name, toAddress: buyer.address, toCity: buyer.city || buyer.address, toPincode: buyer.pin, toStateCode: buyer.stateCode || seller.stateCode,
    totalValue: invoice.taxable ?? lines.reduce((sum, line) => sum + line.taxable, 0), cgstValue: totals.cgst, sgstValue: totals.sgst, igstValue: totals.igst, cessValue: invoice.cess ?? 0, totInvValue: invoice.total,
    distanceKm: transport.distanceKm, vehicleNo: transport.vehicleNo.trim().toUpperCase().replace(/[\s-]+/g, ''), transportMode: transport.mode, vehicleType: 'R',
    transporterName: transport.transporterName.trim() || undefined, transporterId: transport.transporterId.trim().toUpperCase() || undefined,
    transDocNo: transport.transDocNo.trim() || undefined, transDocDate: transport.transDocDate || undefined,
    items: lines.map(({ item, taxable, cgst, sgst, igst }) => ({ productName: item.name, hsn: (item.hsn ?? '').trim(), quantity: item.quantity, unit: toUqc(item.unit), taxableAmount: taxable, gstRate: item.gstRate, cgstAmount: cgst, sgstAmount: sgst, igstAmount: igst })),
  }
}

/** Vehicle numbers like KA01AB1234 or temporary TR… numbers. */
export const VEHICLE_PATTERN = /^([A-Z]{2}\d{1,2}[A-Z]{0,3}\d{4}|TR[A-Z0-9]{6,13}|[A-Z]{2}\d{2}[A-Z]{0,3}\d{1,4}[A-Z]?)$/
