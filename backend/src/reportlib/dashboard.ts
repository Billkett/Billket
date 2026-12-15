/** Home dashboard figures (shared by the server and the web app). */
import type { Expense, Invoice, Party, Payment, Product } from './model.js'
import type { Doc } from './documents.js'
import type { PurchaseBill } from './purchases.js'
import { invoiceBalances } from './ledger.js'
import { costOfSales } from './reports.js'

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

// ---------------------------------------------------------------------------------------------------------
// The phone app's Home screen, figure for figure (app/lib/data/repositories.dart: dashboardTotals,
// dashboardPerformance, receivablesSummary, payablesSummary). Phones read a local ledger; here the same
// numbers come from bills, payments, expenses, purchases and notes. Dates are compared as YYYY-MM-DD.

export type Trend = { percent: number; formatted: string; negative: boolean; flat: boolean }

/** The app's TrendInfo.compute. */
export function trend(current: number, previous: number): Trend {
  if (previous === 0) {
    if (current > 0) return { percent: 100, formatted: '+100%', negative: false, flat: false }
    if (current < 0) return { percent: -100, formatted: '-100%', negative: true, flat: false }
    return { percent: 0, formatted: '0.0%', negative: false, flat: true }
  }
  const change = ((current - previous) / Math.abs(previous)) * 100
  return { percent: change, formatted: `${change > 0 ? '+' : ''}${change.toFixed(1)}%`, negative: change < 0, flat: Math.abs(change) < 0.05 }
}

type DayRange = { from: string; to: string }
const isoDay = (y: number, m: number, d: number) => new Date(Date.UTC(y, m, d)).toISOString().slice(0, 10)
/** The India-time calendar day of a stored date ("2026-12-13", or a timestamp such as 2026-12-12T18:30:00Z). */
const dayOf = (value: string) => {
  if (!value) return ''
  if (value.length <= 10) return value
  const time = new Date(value).getTime()
  return Number.isFinite(time) ? new Date(time + IST_OFFSET_MS).toISOString().slice(0, 10) : value.slice(0, 10)
}
const within = (value: string, range: DayRange) => { const d = dayOf(value); return d >= range.from && d <= range.to }

/** Current and comparison periods, as dashboardPerformance picks them (India time; weeks start Monday). */
export function homePeriods(timeframe: Timeframe, now: Date) {
  const ist = new Date(now.getTime() + IST_OFFSET_MS)
  const y = ist.getUTCFullYear(), m = ist.getUTCMonth(), d = ist.getUTCDate()
  const today = isoDay(y, m, d)
  let cur: DayRange, prev: DayRange, label: string, elapsed = 0
  if (timeframe === 'week') {
    const offset = (ist.getUTCDay() + 6) % 7
    cur = { from: isoDay(y, m, d - offset), to: isoDay(y, m, d - offset + 6) }
    prev = { from: isoDay(y, m, d - offset - 7), to: isoDay(y, m, d - offset - 1) }
    label = 'vs last week'; elapsed = offset
  } else if (timeframe === 'month') {
    cur = { from: isoDay(y, m, 1), to: isoDay(y, m + 1, 0) }
    prev = { from: isoDay(y, m - 1, 1), to: isoDay(y, m, 0) }
    label = 'vs last month'; elapsed = d - 1
  } else if (timeframe === 'year') {
    cur = { from: `${y}-01-01`, to: `${y}-12-31` }
    prev = { from: `${y - 1}-01-01`, to: `${y - 1}-12-31` }
    label = 'vs last year'; elapsed = Math.round((Date.UTC(y, m, d) - Date.UTC(y, 0, 1)) / 86_400_000)
  } else {
    cur = { from: today, to: today }
    prev = { from: isoDay(y, m, d - 1), to: isoDay(y, m, d - 1) }
    label = 'vs yesterday'
  }
  // Like for like: "This month" on the 13th is compared with the first 13 days of last month.
  if (timeframe !== 'today') {
    const [py, pm, pd] = prev.from.split('-').map(Number)
    const sameSpanEnd = isoDay(py, pm - 1, pd + elapsed)
    if (sameSpanEnd < prev.to) prev = { ...prev, to: sameSpanEnd }
  }
  return { cur, prev, label, today }
}

export type HomeInput = {
  invoices: Invoice[]; payments: Payment[]; expenses: Expense[]; products: Product[]
  customers: Party[]; suppliers: Party[]; purchases: PurchaseBill[]; notes: Doc[]
  partyUid: (party: Party) => string
}

const live = (invoice: Invoice) => invoice.status?.toLowerCase() !== 'cancelled'

function periodFigures(input: HomeInput, range: DayRange) {
  const bills = input.invoices.filter(invoice => live(invoice) && within(invoice.date, range))
  const sales = bills.reduce((s, i) => s + (i.total || 0), 0)
  const taxable = bills.reduce((s, i) => s + ((i.taxable ?? 0) > 0 ? i.taxable! : i.total || 0), 0)
  const returns = input.notes.filter(n => n.kind === 'credit_note' && within(n.date, range)).reduce((s, n) => s + (n.taxable || n.subtotal || 0), 0)
  let purchases = 0, expenses = 0
  for (const e of input.expenses) {
    if (!within(e.date, range)) continue
    if (e.category === 'Purchase') purchases += e.amount || 0; else expenses += e.amount || 0
  }
  const cogs = costOfSales(bills, input.products)
  const revenue = taxable - returns
  return { sales, purchases, expenses, revenue, profit: revenue - cogs - expenses }
}

/** Daily (week, month) or monthly (year) sales and profit for the small charts, as the app draws them. */
function history(input: HomeInput, timeframe: Timeframe, cur: DayRange) {
  if (timeframe === 'today') return { sales: [], profit: [] }
  const buckets: DayRange[] = []
  const [y, m, d] = cur.from.split('-').map(Number)
  if (timeframe === 'year') for (let i = 0; i < 12; i++) buckets.push({ from: isoDay(y, i, 1), to: isoDay(y, i + 1, 0) })
  else { const days = timeframe === 'week' ? 7 : Number(cur.to.slice(8, 10)); for (let i = 0; i < days; i++) { const day = isoDay(y, m - 1, d + i); buckets.push({ from: day, to: day }) } }
  const figures = buckets.map(bucket => periodFigures(input, bucket))
  return { sales: figures.map(f => f.sales), profit: figures.map(f => f.profit) }
}

export type HomeSnapshot = {
  sales: number; purchases: number; expenses: number; revenue: number; profit: number
  trends: { sales: Trend; purchases: Trend; expenses: Trend; revenue: Trend; profit: Trend }
  comparisonLabel: string; salesHistory: number[]; profitHistory: number[]
}

export function homeSnapshot(input: HomeInput, timeframe: Timeframe, now: Date): HomeSnapshot {
  const { cur, prev, label } = homePeriods(timeframe, now)
  const a = periodFigures(input, cur), b = periodFigures(input, prev)
  const h = history(input, timeframe, cur)
  return {
    ...a,
    trends: { sales: trend(a.sales, b.sales), purchases: trend(a.purchases, b.purchases), expenses: trend(a.expenses, b.expenses), revenue: trend(a.revenue, b.revenue), profit: trend(a.profit, b.profit) },
    comparisonLabel: label, salesHistory: h.sales, profitHistory: h.profit,
  }
}

const dayNumber = (day: string) => { const [y, m, d] = day.split('-').map(Number); return Date.UTC(y, m - 1, d) / 86_400_000 }
const dayFromNumber = (n: number) => new Date(n * 86_400_000).toISOString().slice(0, 10)

/**
 * A custom date range for the Home snapshot, as the app's "Custom Range": compared with the equal-length
 * period just before it ("vs prev N d"). The small charts are daily up to 31 days, monthly after that.
 */
export function homeCustom(input: HomeInput, from: string, to: string): HomeSnapshot {
  const cur = { from, to }
  const days = dayNumber(to) - dayNumber(from) + 1
  const prev = { from: dayFromNumber(dayNumber(from) - days), to: dayFromNumber(dayNumber(from) - 1) }
  const a = periodFigures(input, cur), b = periodFigures(input, prev)
  const buckets: DayRange[] = []
  if (days <= 31) for (let i = 0; i < days; i++) { const day = dayFromNumber(dayNumber(from) + i); buckets.push({ from: day, to: day }) }
  else {
    let start = from
    while (start <= to) {
      const [y, m] = start.split('-').map(Number)
      const monthEnd = isoDay(y, m, 0)
      buckets.push({ from: start, to: monthEnd < to ? monthEnd : to })
      start = isoDay(y, m, 1)
    }
  }
  const figures = buckets.map(bucket => periodFigures(input, bucket))
  return {
    ...a,
    trends: { sales: trend(a.sales, b.sales), purchases: trend(a.purchases, b.purchases), expenses: trend(a.expenses, b.expenses), revenue: trend(a.revenue, b.revenue), profit: trend(a.profit, b.profit) },
    comparisonLabel: `vs prev ${days} d`, salesHistory: figures.map(f => f.sales), profitHistory: figures.map(f => f.profit),
  }
}

const norm = (value?: string | null) => (value ?? '').trim().toLowerCase()

/**
 * "To collect": each active customer's running balance (opening + bills − receipts − credit notes, as on
 * their statement), plus unpaid bills with no customer grouped by the name on the bill. A party is overdue
 * when one of its unpaid bills is past its due date.
 */
export function receivablesSummary(input: HomeInput, today: string) {
  const balances = invoiceBalances(input.invoices, input.payments)
  const customers = input.customers.filter(c => !c.inactive)
  const byId = new Map<string, Party>(), byUid = new Map<string, Party>(), byName = new Map<string, Party>()
  for (const c of customers) { byId.set(c.id, c); byUid.set(input.partyUid(c), c); if (!byName.has(norm(c.name))) byName.set(norm(c.name), c) }
  const balance = new Map<Party, number>(customers.map(c => [c, c.openingBalance ?? 0]))
  const overdue = new Set<Party>()
  const walkIns = new Map<string, { balance: number; overdue: boolean }>()
  for (const invoice of input.invoices) {
    if (!live(invoice)) continue
    const owner = invoice.customerId ? byId.get(invoice.customerId) ?? byUid.get(invoice.customerId) : byName.get(norm(invoice.customerName))
    const open = balances.get(invoice.id)?.outstanding ?? 0
    const late = open > 0 && !!invoice.dueDate && dayOf(invoice.dueDate) < today
    if (owner) { balance.set(owner, (balance.get(owner) ?? 0) + (invoice.total || 0)); if (late) overdue.add(owner); continue }
    if (invoice.customerId || open <= 0) continue
    const name = invoice.customerName?.trim() || 'Walk-in Customer'
    const group = walkIns.get(name) ?? { balance: 0, overdue: false }
    group.balance += open; group.overdue ||= late
    walkIns.set(name, group)
  }
  for (const p of input.payments) {
    if ((p.type ?? 'in') !== 'in') continue
    const owner = (p.partyId ? byId.get(p.partyId) ?? byUid.get(p.partyId) : undefined) ?? byName.get(norm(p.partyName))
    if (owner) balance.set(owner, (balance.get(owner) ?? 0) - (p.amount || 0))
  }
  for (const n of input.notes) {
    if (n.kind !== 'credit_note') continue
    const owner = byUid.get(n.partyUid ?? '') ?? byName.get(norm(n.partyName))
    if (owner) balance.set(owner, (balance.get(owner) ?? 0) - (n.total || 0))
  }
  let total = 0, partyCount = 0, overdueCount = 0, overdueAmount = 0
  const add = (amount: number, late: boolean) => { if (amount <= 0) return; total += amount; partyCount += 1; if (late) { overdueCount += 1; overdueAmount += amount } }
  for (const [party, amount] of balance) add(amount, overdue.has(party))
  for (const group of walkIns.values()) add(group.balance, group.overdue)
  return { total, partyCount, overdueCount, overdueAmount }
}

/** "To pay": each active supplier's balance (opening + purchases − payments − debit notes), plus unpaid purchases from vendors not on the list. */
export function payablesSummary(input: HomeInput) {
  const suppliers = input.suppliers.filter(s => !s.inactive)
  const byId = new Map<string, Party>(), byUid = new Map<string, Party>(), byName = new Map<string, Party>()
  for (const s of suppliers) { byId.set(s.id, s); byUid.set(input.partyUid(s), s); if (!byName.has(norm(s.name))) byName.set(norm(s.name), s) }
  const balance = new Map<Party, number>(suppliers.map(s => [s, s.openingBalance ?? 0]))
  let direct = 0
  for (const bill of input.purchases) {
    const owner = byName.get(norm(bill.supplierName))
    if (owner) balance.set(owner, (balance.get(owner) ?? 0) + bill.total); else direct += bill.outstanding
  }
  for (const p of input.payments) {
    if (p.type !== 'out') continue
    const owner = (p.partyId ? byId.get(p.partyId) ?? byUid.get(p.partyId) : undefined) ?? byName.get(norm(p.partyName))
    if (owner) balance.set(owner, (balance.get(owner) ?? 0) - (p.amount || 0))
  }
  for (const n of input.notes) {
    if (n.kind !== 'debit_note') continue
    const owner = byUid.get(n.partyUid ?? '') ?? byName.get(norm(n.partyName))
    if (owner) balance.set(owner, (balance.get(owner) ?? 0) - (n.total || 0))
  }
  let total = 0, partyCount = 0
  for (const amount of [...balance.values(), direct]) if (amount > 0) { total += amount; partyCount += 1 }
  return { total, partyCount }
}
