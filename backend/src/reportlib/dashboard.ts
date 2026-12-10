/** Home dashboard figures (shared by the server and the web app). */
import type { Expense, Invoice, Payment, Product } from './model.js'

export function summarizeDashboard(invoices: Invoice[], products: Product[], now: Date) {
  const monthStart = indiaMonthStart(now)
  const monthInvoices = invoices.filter(invoice => {
    const created = new Date(invoice.date)
    return !Number.isNaN(created.getTime()) && created >= monthStart && created <= now
  })
  const activeProducts = products.filter(product => !product.inactive)
  const lowStock = activeProducts.filter(product => product.stock <= product.lowStockThreshold)
  return {
    monthInvoices,
    monthTotal: monthInvoices.reduce((sum, invoice) => sum + (Number.isFinite(invoice.total) ? invoice.total : 0), 0),
    activeProducts,
    lowStock,
    latestInvoices: newestFirst(invoices).slice(0, 5),
    latestStock: [...lowStock].sort((a, b) => a.stock - b.stock).slice(0, 5),
  }
}

/** Newest first; each date is read once (sorting 50,000 bills re-read dates about a million times). */
function newestFirst(invoices: Invoice[]) {
  return invoices.map(invoice => ({ invoice, time: new Date(invoice.date).getTime() })).sort((a, b) => b.time - a.time).map(entry => entry.invoice)
}

function indiaMonthStart(now: Date) {
  const parts = new Intl.DateTimeFormat('en-US', { timeZone: 'Asia/Kolkata', year: 'numeric', month: 'numeric' }).formatToParts(now)
  const year = Number(parts.find(part => part.type === 'year')?.value)
  const month = Number(parts.find(part => part.type === 'month')?.value)
  return new Date(Date.UTC(year, month - 1, 1) - 330 * 60 * 1000)
}

export type MonthTotal = { key: string; label: string; total: number; count: number }

/** Invoice totals for the last `months` India-time calendar months, oldest first. Future-dated invoices are excluded, matching summarizeDashboard. */
export function monthlyInvoiceTotals(invoices: Invoice[], now: Date, months = 6): MonthTotal[] {
  // India has no daylight saving, so India time is UTC + 5:30 (one formatter per bill took seconds for 50,000 bills).
  const keyOf = (value: Date) => {
    const shifted = new Date(value.getTime() + 330 * 60 * 1000)
    return `${shifted.getUTCFullYear()}-${String(shifted.getUTCMonth() + 1).padStart(2, '0')}`
  }
  const [year, month] = keyOf(now).split('-').map(Number)
  const buckets: MonthTotal[] = []
  for (let offset = months - 1; offset >= 0; offset--) {
    const date = new Date(Date.UTC(year, month - 1 - offset, 1))
    const key = `${date.getUTCFullYear()}-${String(date.getUTCMonth() + 1).padStart(2, '0')}`
    buckets.push({ key, label: new Intl.DateTimeFormat('en-IN', { month: 'short', timeZone: 'UTC' }).format(date), total: 0, count: 0 })
  }
  const byKey = new Map(buckets.map(bucket => [bucket.key, bucket]))
  for (const invoice of invoices) {
    const created = new Date(invoice.date)
    if (Number.isNaN(created.getTime()) || created > now) continue
    const bucket = byKey.get(keyOf(created))
    if (!bucket) continue
    bucket.total += Number.isFinite(invoice.total) ? invoice.total : 0
    bucket.count += 1
  }
  return buckets
}

export type Timeframe = 'today' | 'week' | 'month' | 'year'
export const TIMEFRAMES: { value: Timeframe; label: string }[] = [
  { value: 'today', label: 'Today' },
  { value: 'week', label: 'This week' },
  { value: 'month', label: 'This month' },
  { value: 'year', label: 'This year' },
]

const IST_OFFSET_MS = 330 * 60 * 1000

/** Start of the timeframe in India time (weeks start on Monday), mirroring the Flutter dashboard snapshot filter. */
export function timeframeStart(now: Date, timeframe: Timeframe) {
  const shifted = new Date(now.getTime() + IST_OFFSET_MS)
  const year = shifted.getUTCFullYear()
  const month = shifted.getUTCMonth()
  const day = shifted.getUTCDate()
  const midnight = (y: number, m: number, d: number) => new Date(Date.UTC(y, m, d) - IST_OFFSET_MS)
  if (timeframe === 'today') return midnight(year, month, day)
  if (timeframe === 'week') return midnight(year, month, day - ((shifted.getUTCDay() + 6) % 7))
  if (timeframe === 'month') return midnight(year, month, 1)
  return midnight(year, 0, 1)
}

export type Snapshot = { sales: number; salesCount: number; moneyIn: number; moneyInCount: number; expenses: number; expenseCount: number }

/** Sales, money received and expenses inside the timeframe. Future-dated and unparseable records are ignored. */
export function snapshotTotals(invoices: Invoice[], payments: Payment[], expenses: Expense[], timeframe: Timeframe, now: Date): Snapshot {
  const start = timeframeStart(now, timeframe).getTime()
  const end = now.getTime()
  const inRange = (value: string) => {
    const time = new Date(value).getTime()
    return Number.isFinite(time) && time >= start && time <= end
  }
  const amount = (value: number) => (Number.isFinite(value) ? value : 0)
  const sales = invoices.filter(invoice => inRange(invoice.date))
  const received = payments.filter(payment => !['out', 'expense'].includes(payment.type?.toLowerCase() ?? '') && inRange(payment.date))
  const spent = expenses.filter(expense => inRange(expense.date))
  return {
    sales: sales.reduce((sum, invoice) => sum + amount(invoice.total), 0),
    salesCount: sales.length,
    moneyIn: received.reduce((sum, payment) => sum + amount(payment.amount), 0),
    moneyInCount: received.length,
    expenses: spent.reduce((sum, expense) => sum + amount(expense.amount), 0),
    expenseCount: spent.length,
  }
}
