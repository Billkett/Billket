/**
 * Reminders, as the app's due_alerts.dart builds them: products expired or expiring, and customer bills
 * with money still due, within the next 5 days (or already past), most urgent first.
 */
import type { Invoice, Payment, Product } from './model.js'
import { invoiceBalances } from './ledger.js'
import type { LogRecord } from './logRecords.js'
import { refUid } from './ids.js'

export const DUE_ALERT_DAYS = 5
export type DueAlert = { kind: 'expiry' | 'payment'; key: string; title: string; detail: string; days: number; invoiceId?: string; customerId?: string | null; amount?: number }

const rupees = (paise: number) => `₹${(paise / 100).toLocaleString('en-IN', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`
const plural = (n: number) => `${n} day${n === 1 ? '' : 's'}`
export function daysUntil(date: string | null | undefined, today: string) {
  const day = (date ?? '').slice(0, 10)
  if (!/^\d{4}-\d{2}-\d{2}$/.test(day)) return null
  return Math.round((Date.parse(`${day}T00:00:00Z`) - Date.parse(`${today}T00:00:00Z`)) / 86_400_000)
}
const expiryText = (d: number) => d < 0 ? `expired ${plural(-d)} ago` : d === 0 ? 'expires today' : `expires in ${plural(d)}`
const dueText = (d: number) => d < 0 ? `overdue by ${plural(-d)}` : d === 0 ? 'due today' : `due in ${plural(d)}`

/** A product's expiry date: phones send it with the product or a stock adjustment. */
export function productExpiries(businessId: string, products: Product[], records: LogRecord[] = []) {
  const byUid = new Map<string, string>()
  for (const record of records) {
    if (record.entity !== 'product') continue
    const value = record.data.expiry_date ?? record.data.expiryDate
    if (typeof value === 'string' && value.trim()) byUid.set(record.uid, value.trim())
  }
  return products.filter(product => !product.inactive).map(product => ({ product, expiry: byUid.get(refUid(businessId, product)) ?? null }))
}

export function buildDueAlerts(input: { businessId: string; products: Product[]; invoices: Invoice[]; payments: Payment[]; records?: LogRecord[]; today: string; withinDays?: number }): DueAlert[] {
  const within = input.withinDays ?? DUE_ALERT_DAYS
  const expiring: DueAlert[] = []
  for (const { product, expiry } of productExpiries(input.businessId, input.products, input.records)) {
    const d = daysUntil(expiry, input.today)
    if (d == null || d > within) continue
    expiring.push({ kind: 'expiry', key: `p:${product.id}:${expiry}`, title: product.name, detail: expiryText(d), days: d })
  }
  const balances = invoiceBalances(input.invoices, input.payments)
  const bills: DueAlert[] = []
  for (const invoice of input.invoices) {
    const d = daysUntil(invoice.dueDate, input.today)
    const due = balances.get(invoice.id)?.outstanding ?? 0
    if (d == null || d > within || due <= 0) continue
    const who = invoice.customerName?.trim() ? ` (${invoice.customerName.trim()})` : ''
    bills.push({ kind: 'payment', key: `i:${invoice.id}:${invoice.dueDate}:${due}`, title: `${invoice.number}${who}`, detail: `${rupees(due)} ${dueText(d)}`, days: d, invoiceId: invoice.id, customerId: invoice.customerId, amount: due })
  }
  const byDays = (a: DueAlert, b: DueAlert) => a.days - b.days
  return [...expiring.sort(byDays), ...bills.sort(byDays)]
}

/** Changes whenever an expiry date or a due amount changes, so the reminder shows again. */
export function dueAlertFingerprint(items: DueAlert[]) { return items.map(item => item.key).sort().join('|') }
