/**
 * Estimates, sales orders, delivery challans, purchase orders and credit/debit notes, in the shape the app
 * stores them (app/lib/data/app_database.dart) and sends them through sync (txn_* entities).
 * Totals follow each builder screen in the app; all money is integer paise.
 */
import { dartRound, extractSequence, formatInvoiceNumber, isSameState } from './billing.js'
import { int, num, str, type LogRecord, rate } from './logRecords.js'

export type DocKind = 'quotation' | 'sales_order' | 'challan' | 'purchase_order' | 'credit_note' | 'debit_note'
export type DocLine = { productUid?: string | null; name: string; hsn?: string | null; unit?: string | null; quantity: number; price: number; gstRate: number; discount: number; discountPercent: number; taxable: number; tax: number }
export type Doc = {
  kind: DocKind; uid: string; number: string; date: string; status: string; partyUid?: string | null; partyName: string
  subtotal: number; discount: number; taxable: number; cgst: number; sgst: number; igst: number; tax: number; total: number
  notes?: string | null; secondDate?: string | null; isProforma?: boolean; address?: string | null; transport?: string | null; vehicleNo?: string | null
  invoiceUid?: string | null; invoiceNumber?: string | null; reason?: string | null; billingAddress?: string | null; phone?: string | null; gstin?: string | null
  lines: DocLine[]; raw: Record<string, unknown>; updatedAt: string
}

export type DocConfig = {
  kind: DocKind; entity: string; prefix: string; party: 'customer' | 'supplier'; title: string; plural: string; short: string
  newStatus: string; statuses: string[]; secondDate?: { key: string; label: string }; gst: boolean; convertsTo?: 'invoice' | 'purchase'
}

export const DOC_CONFIG: Record<DocKind, DocConfig> = {
  quotation: { kind: 'quotation', entity: 'txn_quotation', prefix: 'EST', party: 'customer', title: 'Estimate', plural: 'Estimates & quotations', short: 'Estimate', newStatus: 'Open', statuses: ['Open', 'Converted'], secondDate: { key: 'expiry_date', label: 'Valid until' }, gst: true, convertsTo: 'invoice' },
  sales_order: { kind: 'sales_order', entity: 'txn_sales_order', prefix: 'SO', party: 'customer', title: 'Sales order', plural: 'Sales orders', short: 'Order', newStatus: 'Pending', statuses: ['Pending', 'Converted'], secondDate: { key: 'due_date', label: 'Due date' }, gst: true, convertsTo: 'invoice' },
  challan: { kind: 'challan', entity: 'txn_challan', prefix: 'DC', party: 'customer', title: 'Delivery challan', plural: 'Delivery challans', short: 'Challan', newStatus: 'Pending', statuses: ['Pending', 'Converted'], gst: false, convertsTo: 'invoice' },
  purchase_order: { kind: 'purchase_order', entity: 'txn_purchase_order', prefix: 'PO', party: 'supplier', title: 'Purchase order', plural: 'Purchase orders', short: 'PO', newStatus: 'Draft', statuses: ['Draft', 'Converted'], secondDate: { key: 'expected_date', label: 'Expected by' }, gst: true, convertsTo: 'purchase' },
  credit_note: { kind: 'credit_note', entity: 'txn_return', prefix: 'CN', party: 'customer', title: 'Credit note', plural: 'Sales returns', short: 'Credit note', newStatus: 'Finalized', statuses: ['Finalized'], gst: true },
  debit_note: { kind: 'debit_note', entity: 'txn_return', prefix: 'DN', party: 'supplier', title: 'Debit note', plural: 'Purchase returns', short: 'Debit note', newStatus: 'Finalized', statuses: ['Finalized'], gst: true },
}

const ENTITY_KIND: Record<string, DocKind> = { txn_quotation: 'quotation', txn_sales_order: 'sales_order', txn_challan: 'challan', txn_purchase_order: 'purchase_order' }

function parseLines(raw: unknown): DocLine[] {
  if (!Array.isArray(raw)) return []
  return raw.filter((item): item is Record<string, unknown> => !!item && typeof item === 'object').map(item => ({
    productUid: str(item.product_uid ?? item.productUid) || null,
    name: str(item.name) || 'Item',
    hsn: str(item.hsn) || null,
    unit: str(item.unit) || null,
    quantity: num(item.quantity),
    price: int(item.price),
    gstRate: rate(item.gst_rate ?? item.gstRate),
    discount: int(item.discount),
    discountPercent: num(item.discount_percent ?? item.discountPercent),
    taxable: int(item.taxable),
    tax: int(item.tax),
  }))
}

export function docFromRecord(record: LogRecord): Doc | null {
  let kind = ENTITY_KIND[record.entity]
  const d = record.data
  if (record.entity === 'txn_return') kind = str(d.party_type ?? d.partyType) === 'supplier' ? 'debit_note' : 'credit_note'
  if (!kind) return null
  const config = DOC_CONFIG[kind]
  const lines = parseLines(d.items)
  const lineTax = lines.reduce((sum, line) => sum + line.tax, 0)
  const cgst = int(d.cgst), sgst = int(d.sgst), igst = int(d.igst)
  const isReturn = kind === 'credit_note' || kind === 'debit_note'
  return {
    kind, uid: record.uid, number: str(d.number), date: str(d.date).slice(0, 10), status: str(d.status) || config.newStatus,
    partyUid: str(isReturn ? d.party_uid ?? d.partyUid : config.party === 'supplier' ? d.supplier_uid ?? d.supplierUid : d.customer_uid ?? d.customerUid) || null,
    partyName: str(isReturn ? d.party_name ?? d.partyName : config.party === 'supplier' ? d.supplier_name ?? d.supplierName : d.customer_name ?? d.customerName) || (config.party === 'customer' ? 'Walk-in' : 'Supplier'),
    subtotal: int(d.subtotal), discount: int(d.discount), taxable: int(d.taxable), cgst, sgst, igst,
    tax: isReturn ? int(d.tax) : cgst + sgst + igst || lineTax, total: int(d.total),
    notes: str(d.notes) || null, secondDate: config.secondDate ? str(d[config.secondDate.key]).slice(0, 10) || null : null,
    isProforma: Number(d.is_proforma) === 1 || d.is_proforma === true,
    address: str(d.address) || null, transport: str(d.transport_details) || null, vehicleNo: str(d.vehicle_no) || null,
    invoiceUid: str(d.invoice_uid) || null, invoiceNumber: str(d.invoice_number) || null, reason: str(d.reason) || null,
    billingAddress: str(d.billing_address) || null, phone: str(d.customer_phone) || null, gstin: str(d.customer_gstin) || null,
    lines, raw: d, updatedAt: str(d.updatedAt) || record.timestamp,
  }
}

export function docsOf(records: LogRecord[] | undefined, kind: DocKind) {
  const entity = DOC_CONFIG[kind].entity
  return (records ?? []).filter(record => record.entity === entity).map(docFromRecord).filter((doc): doc is Doc => !!doc && doc.kind === kind)
    .sort((a, b) => b.date.localeCompare(a.date) || b.number.localeCompare(a.number, undefined, { numeric: true }))
}

/** Next number after the highest used with this prefix (the app's _resolveHighest… helpers). */
export function nextDocNumber(prefix: string, numbers: string[]) {
  const head = `${prefix.toUpperCase()}-`
  let highest = 0
  for (const number of numbers) {
    if (!number.toUpperCase().startsWith(head)) continue
    const sequence = extractSequence(number)
    if (sequence !== null && sequence > highest) highest = sequence
  }
  const taken = new Set(numbers.map(number => number.toLowerCase()))
  let candidate = highest + 1
  while (taken.has(formatInvoiceNumber(prefix, candidate).toLowerCase())) candidate += 1
  return formatInvoiceNumber(prefix, candidate)
}

export type DraftLine = { productUid: string | null; name: string; hsn?: string | null; unit?: string | null; quantity: number; price: number; gstRate: number; discountPercent: number }

/**
 * Line maths of the estimate / order / note builders: taxable = qty × price − discount, tax on top at the line's rate.
 * GST splits into CGST + SGST unless the party is in another state. Challans carry no tax.
 */
export function computeDoc(lines: DraftLine[], options: { gst: boolean; businessState?: string | null; partyState?: string | null }) {
  const computed = lines.map(line => {
    const gross = dartRound(line.price * line.quantity)
    const discount = line.discountPercent > 0 ? dartRound((gross * line.discountPercent) / 100) : 0
    const taxable = gross - discount
    const tax = options.gst && line.gstRate > 0 ? dartRound((taxable * line.gstRate) / 100) : 0
    return { ...line, gross, discount, taxable, tax }
  })
  const subtotal = computed.reduce((sum, line) => sum + line.taxable, 0)
  const discount = computed.reduce((sum, line) => sum + line.discount, 0)
  const tax = computed.reduce((sum, line) => sum + line.tax, 0)
  const interState = !!options.businessState && !!options.partyState && !isSameState(options.businessState, options.partyState)
  const cgst = interState ? 0 : dartRound(tax / 2)
  const sgst = interState ? 0 : tax - cgst
  const igst = interState ? tax : 0
  return { lines: computed, subtotal, discount, taxable: subtotal, tax, cgst, sgst, igst, total: subtotal + tax, interState }
}

/** Items in the app's *_items table columns, plus product_uid so other phones link their own product. */
export function itemsPayload(kind: DocKind, lines: ReturnType<typeof computeDoc>['lines']) {
  return lines.map(line => kind === 'challan'
    ? { product_uid: line.productUid, name: line.name, quantity: line.quantity, price: line.price, unit: line.unit ?? 'pc' }
    : { product_uid: line.productUid, name: line.name, hsn: line.hsn ?? null, gst_rate: line.gstRate, quantity: line.quantity, price: line.price, discount: line.discount, discount_percent: line.discountPercent, taxable: line.taxable, tax: line.tax, unit: line.unit ?? 'pc' })
}

export function docToDraftLines(doc: Doc): DraftLine[] {
  return doc.lines.map(line => {
    const gross = dartRound(line.price * line.quantity)
    const percent = line.discountPercent > 0 ? line.discountPercent : gross > 0 && line.discount > 0 ? Math.round((line.discount / gross) * 10000) / 100 : 0
    return { productUid: line.productUid ?? null, name: line.name, hsn: line.hsn, unit: line.unit, quantity: line.quantity, price: line.price, gstRate: line.gstRate, discountPercent: percent }
  })
}
