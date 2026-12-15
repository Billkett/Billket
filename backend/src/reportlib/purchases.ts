import type { Expense, Payment } from './model.js'
import { dartRound, extractSequence, formatInvoiceNumber } from './billing.js'

/**
 * Purchase bills. The app stores each as an expense row in category "Purchase" whose description reads
 * "Purchase PUR-0001 from Supplier — notes"; the server appends the items as <!--ITEMS:[…]-->.
 */
export type PurchaseLine = { productUid?: string | null; name: string; quantity: number; price: number; gstRate: number; unit?: string | null }
export type PurchaseBill = { id: string; uid: string; number: string; supplierName: string; date: string; total: number; paid: number; outstanding: number; status: string; mode: string; notes: string | null; lines: PurchaseLine[] }

export function parsePurchase(expense: Expense, payments: Payment[], paidAtBilling?: Map<string, number>, logLines?: Map<string, PurchaseLine[]>): PurchaseBill {
  const description = expense.description ?? ''
  const [text, itemPart] = description.split('<!--ITEMS:')
  const header = /^Purchase (\S+) from (.*?)(?: — (.*))?$/s.exec(text.trim())
  let lines: PurchaseLine[] = []
  try {
    const raw: unknown = itemPart ? JSON.parse(itemPart.replace(/-->\s*$/, '')) : []
    if (Array.isArray(raw)) lines = raw.filter(item => item && typeof item === 'object').map((item: Record<string, unknown>) => ({
      productUid: (item.product_uid ?? item.productUid ?? null) as string | null,
      name: String(item.name ?? 'Item'), quantity: Number(item.quantity) || 0, price: Math.round(Number(item.price) || 0),
      gstRate: Math.round((Number(item.gstRate ?? item.gst_rate ?? item.tax) || 0) * 100) / 100, unit: (item.unit as string) ?? 'pc',
    }))
  } catch { /* items unavailable */ }
  const number = header?.[1] ?? ''
  // Bills saved before the server kept their items: the phone's own record in the change log has them.
  if (!lines.length && logLines) lines = logLines.get(expense.syncUid ?? '') ?? logLines.get(`no:${number.toLowerCase()}`) ?? []
  const fromRows = payments.filter(payment => payment.type === 'out' && payment.reference === 'initial_purchase' && number && payment.invoiceNumber === number).reduce((sum, payment) => sum + payment.amount, 0)
  // Phones send the amount paid with the purchase itself (not as a payment row); the change log keeps it.
  const fromLog = paidAtBilling?.get(expense.syncUid ?? '') ?? paidAtBilling?.get(`no:${number.toLowerCase()}`) ?? 0
  const paid = Math.min(expense.amount, Math.max(fromRows, fromLog))
  const outstanding = Math.max(0, expense.amount - paid)
  return {
    id: expense.id, uid: expense.syncUid ?? expense.id, number, supplierName: expense.vendor || header?.[2] || 'Direct vendor', date: expense.date.slice(0, 10), total: expense.amount,
    paid, outstanding, status: paid <= 0 ? 'Unpaid' : outstanding <= 0 ? 'Paid' : 'Partially paid', mode: expense.mode, notes: header?.[3] ?? null, lines,
  }
}

export function purchasesOf(expenses: Expense[], payments: Payment[], paidAtBilling?: Map<string, number>, logLines?: Map<string, PurchaseLine[]>) {
  return expenses.filter(expense => expense.category === 'Purchase').map(expense => parsePurchase(expense, payments, paidAtBilling, logLines))
    .sort((a, b) => b.date.localeCompare(a.date) || b.number.localeCompare(a.number, undefined, { numeric: true }))
}

/** The app's createPurchase: each line adds price × qty plus GST on it, rounded separately. */
export function purchaseTotals(lines: { quantity: number; price: number; gstRate: number }[]) {
  let subtotal = 0, tax = 0
  for (const line of lines) {
    subtotal += dartRound(line.price * line.quantity)
    tax += dartRound((line.price * line.quantity * line.gstRate) / 100)
  }
  return { subtotal, tax, total: subtotal + tax }
}

/** Next PUR number: one above the highest sequence in any purchase description with the prefix. */
export function nextPurchaseNumber(expenses: Expense[], prefix = 'PUR') {
  let highest = 0
  for (const expense of expenses) {
    if (expense.category !== 'Purchase' || !expense.description?.includes(prefix)) continue
    const sequence = extractSequence(expense.description.split('<!--ITEMS:')[0].split(' from ')[0])
    if (sequence !== null && sequence > highest) highest = sequence
  }
  return formatInvoiceNumber(prefix, highest + 1)
}

/** Amount paid at billing for each purchase in the change log, by uid and by bill number. */
export function purchasePaidFromLog(records: { entity: string; uid: string; data: Record<string, unknown> }[] | undefined) {
  const map = new Map<string, number>()
  for (const record of records ?? []) {
    if (record.entity !== 'purchase' && record.entity !== 'purchases') continue
    const paid = Math.round(Number(record.data.amountPaid ?? record.data.amount_paid) || 0)
    map.set(record.uid, paid)
    const number = String(record.data.number ?? '').trim().toLowerCase()
    if (number) map.set(`no:${number}`, paid)
  }
  return map
}

/** Item lines of each purchase in the change log, by uid and by bill number. */
export function purchaseLinesFromLog(records: { entity: string; uid: string; data: Record<string, unknown> }[] | undefined) {
  const map = new Map<string, PurchaseLine[]>()
  for (const record of records ?? []) {
    if (record.entity !== 'purchase' && record.entity !== 'purchases') continue
    const raw = record.data.items
    if (!Array.isArray(raw) || !raw.length) continue
    const lines = raw.filter(item => item && typeof item === 'object').map((item: Record<string, unknown>) => ({
      productUid: (item.product_uid ?? item.productUid ?? null) as string | null, name: String(item.name ?? 'Item'), quantity: Number(item.quantity) || 0,
      price: Math.round(Number(item.price) || 0), gstRate: Math.round((Number(item.gst_rate ?? item.gstRate ?? item.tax) || 0) * 100) / 100, unit: (item.unit as string) ?? 'pc',
    }))
    map.set(record.uid, lines)
    const number = String(record.data.number ?? record.data.bill_number ?? '').trim().toLowerCase()
    if (number) map.set(`no:${number}`, lines)
  }
  return map
}
