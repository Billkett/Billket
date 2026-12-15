import { describe, expect, it } from './expect.js'
import type { Expense, Invoice, Payment, Product } from '../../src/reportlib/model.js'
import { homeCustom, homePeriods, homeSnapshot, monthlyInvoiceTotals, payablesSummary, receivablesSummary, snapshotTotals, summarizeDashboard, timeframeStart, trend } from '../../src/reportlib/dashboard.js'

const invoice = (id: string, date: string, total: number): Invoice => ({ id, number: `INV-${id}`, customerName: 'Customer', date, subtotal: total, discount: 0, total, status: 'Finalized', items: [] })
const product = (id: string, stock: number, lowStockThreshold: number, inactive = false): Product => ({ id, name: `Product ${id}`, gstRate: 0, salePrice: 0, stock, lowStockThreshold, inactive })

describe('dashboard snapshot', () => {
  it('sums current-month invoice values, bounds dates to today and sorts recent records', () => {
    const snapshot = summarizeDashboard([
      invoice('older', '2026-04-30T18:29:59.000Z', 900),
      invoice('month-start', '2026-04-30T18:30:00.000Z', 500),
      invoice('today', '2026-05-16T08:00:00.000Z', 1_250),
      invoice('later', '2026-06-01T00:00:00.000Z', 700),
      invoice('latest', '2026-05-15T08:00:00.000Z', 2_500),
    ], [], new Date('2026-05-16T12:00:00.000Z'))

    expect(snapshot.monthInvoices.map(row => row.id)).toEqual(['month-start', 'today', 'latest'])
    expect(snapshot.monthTotal).toBe(4_250)
    expect(snapshot.latestInvoices.map(row => row.id)).toEqual(['later', 'today', 'latest', 'month-start', 'older'])
  })

  it('excludes inactive products and flags zero or below-threshold stock', () => {
    const snapshot = summarizeDashboard([], [product('healthy', 8, 5), product('low', 3, 5), product('empty', 0, 0), product('inactive', 0, 8, true)], new Date('2026-05-16T12:00:00.000Z'))

    expect(snapshot.activeProducts.map(row => row.id)).toEqual(['healthy', 'low', 'empty'])
    expect(snapshot.lowStock.map(row => row.id)).toEqual(['low', 'empty'])
    expect(snapshot.latestStock.map(row => row.id)).toEqual(['empty', 'low'])
  })

  it('buckets invoice totals into India-time months, oldest first, ignoring future and out-of-range dates', () => {
    const months = monthlyInvoiceTotals([
      invoice('too-old', '2025-11-15T08:00:00.000Z', 999),
      invoice('dec', '2025-12-10T08:00:00.000Z', 300),
      invoice('apr-ist-start', '2026-03-31T18:30:00.000Z', 400),
      invoice('may-a', '2026-05-02T08:00:00.000Z', 100),
      invoice('may-b', '2026-05-15T08:00:00.000Z', 250),
      invoice('future', '2026-05-20T08:00:00.000Z', 700),
      invoice('bad-date', 'not a date', 50),
    ], new Date('2026-05-16T12:00:00.000Z'))

    expect(months.map(month => month.key)).toEqual(['2025-12', '2026-01', '2026-02', '2026-03', '2026-04', '2026-05'])
    expect(months.map(month => month.total)).toEqual([300, 0, 0, 0, 400, 350])
    expect(months[5].count).toBe(2)
  })

  it('finds India-time timeframe starts, with weeks beginning on Monday', () => {
    const now = new Date('2026-05-16T20:00:00.000Z') // Sun 17 May 2026, 01:30 IST
    expect(timeframeStart(now, 'today').toISOString()).toBe('2026-05-16T18:30:00.000Z')
    expect(timeframeStart(now, 'week').toISOString()).toBe('2026-05-10T18:30:00.000Z')
    expect(timeframeStart(now, 'month').toISOString()).toBe('2026-04-30T18:30:00.000Z')
    expect(timeframeStart(now, 'year').toISOString()).toBe('2025-12-31T18:30:00.000Z')
  })

  it('totals sales, money received and expenses inside the snapshot timeframe', () => {
    const now = new Date('2026-05-16T12:00:00.000Z')
    const payment = (id: string, date: string, amount: number, type?: string) => ({ id, date, amount, mode: 'UPI', type }) as Payment
    const expense = (id: string, date: string, amount: number) => ({ id, date, amount, mode: 'Cash', category: 'Rent' }) as Expense
    const snapshot = snapshotTotals(
      [invoice('today', '2026-05-16T05:00:00.000Z', 1_000), invoice('earlier', '2026-05-02T05:00:00.000Z', 500), invoice('future', '2026-05-17T05:00:00.000Z', 900)],
      [payment('in', '2026-05-16T06:00:00.000Z', 700, 'in'), payment('out', '2026-05-16T06:00:00.000Z', 300, 'out'), payment('legacy', '2026-05-16T07:00:00.000Z', 200)],
      [expense('rent', '2026-05-16T08:00:00.000Z', 400), expense('old', '2026-04-20T08:00:00.000Z', 999)],
      'today', now,
    )
    expect(snapshot).toEqual({ sales: 1_000, salesCount: 1, moneyIn: 900, moneyInCount: 2, expenses: 400, expenseCount: 1 })
    expect(snapshotTotals([invoice('today', '2026-05-16T05:00:00.000Z', 1_000), invoice('earlier', '2026-05-02T05:00:00.000Z', 500)], [], [], 'month', now).sales).toBe(1_500)
  })
})

describe('home figures, as the phone app shows them', () => {
  // 13 Dec 2026, 11:00 in India.
  const now = new Date('2026-12-13T05:30:00.000Z')
  const bill = (id: string, date: string, total: number, extra: Partial<Invoice> = {}): Invoice => ({ id, number: `INV-${id}`, customerName: 'Walk-in', date, subtotal: total, discount: 0, total, status: 'Unpaid', items: [], ...extra })
  const expense = (id: string, date: string, amount: number, category: string): Expense => ({ id, category, amount, mode: 'Cash', date })
  const party = (id: string, name: string, openingBalance = 0) => ({ id, name, openingBalance })
  const base = { invoices: [] as Invoice[], payments: [] as Payment[], expenses: [] as Expense[], products: [] as Product[], customers: [], suppliers: [], purchases: [], notes: [], partyUid: (p: { id: string }) => p.id }

  it('compares like for like: this month so far against the same days of last month', () => {
    expect(homePeriods('month', now)).toMatchObject({ cur: { from: '2026-12-01', to: '2026-12-31' }, prev: { from: '2026-11-01', to: '2026-11-13' }, label: 'vs last month', today: '2026-12-13' })
    expect(homePeriods('week', now)).toMatchObject({ cur: { from: '2026-12-07', to: '2026-12-13' }, prev: { from: '2026-11-30', to: '2026-12-06' } })
    expect(homePeriods('today', now)).toMatchObject({ cur: { from: '2026-12-13', to: '2026-12-13' }, prev: { from: '2026-12-12', to: '2026-12-12' } })
  })

  it('leaves out cancelled bills, keeps purchases apart from expenses and works out the change', () => {
    const snap = homeSnapshot({
      ...base,
      invoices: [bill('a', '2026-12-02', 10_000, { taxable: 8_000 }), bill('b', '2026-12-12T18:30:00.000Z', 5_000), bill('x', '2026-12-05', 99_999, { status: 'Cancelled' }), bill('old', '2026-11-04', 5_000)],
      expenses: [expense('p', '2026-12-03', 3_000, 'Purchase'), expense('r', '2026-12-04', 2_000, 'Rent'), expense('r0', '2026-11-02', 1_000, 'Rent'), expense('late', '2026-11-20', 9_000, 'Rent')],
    }, 'month', now)
    expect(snap).toMatchObject({ sales: 15_000, purchases: 3_000, expenses: 2_000, revenue: 13_000, profit: 11_000, comparisonLabel: 'vs last month' })
    expect(snap.trends.sales.formatted).toBe('+200.0%')
    expect(snap.trends.expenses.formatted).toBe('+100.0%')
    expect(snap.trends.purchases.formatted).toBe('+100%')
    expect(snap.salesHistory).toHaveLength(31)
    expect(snap.salesHistory[12]).toBe(5_000)
  })

  it('treats a period with nothing before it like the app does', () => {
    expect(trend(0, 0)).toMatchObject({ formatted: '0.0%', flat: true })
    expect(trend(500, 0)).toMatchObject({ formatted: '+100%', negative: false })
    expect(trend(90, 100)).toMatchObject({ formatted: '-10.0%', negative: true })
  })

  it('adds up what customers owe, with overdue parties, and what is owed to suppliers', () => {
    const input = {
      ...base,
      customers: [party('c1', 'Asha', 1_000), party('c2', 'Ravi'), party('c3', 'Paid up')],
      suppliers: [party('s1', 'Metro Wholesale')],
      invoices: [
        bill('1', '2026-12-01', 4_000, { customerId: 'c1', dueDate: '2026-12-05' }),
        bill('2', '2026-12-10', 2_000, { customerId: 'c2', dueDate: '2026-12-20' }),
        bill('3', '2026-12-10', 3_000, { customerId: 'c3' }),
        bill('4', '2026-12-11', 1_500, { customerName: 'Counter sale' }),
        bill('5', '2026-12-11', 7_000, { customerId: 'c2', status: 'Cancelled' }),
      ],
      payments: [{ id: 'p1', partyId: 'c3', amount: 3_000, mode: 'Cash', date: '2026-12-10', type: 'in', invoiceId: '3' }, { id: 'p2', partyName: 'Metro Wholesale', amount: 1_000, mode: 'Cash', date: '2026-12-10', type: 'out' }],
      purchases: [{ id: 'e1', uid: 'e1', number: 'PUR-1', supplierName: 'Metro Wholesale', date: '2026-12-03', total: 5_000, paid: 0, outstanding: 5_000, status: 'Unpaid', mode: 'Credit', notes: null, lines: [] }, { id: 'e2', uid: 'e2', number: 'PUR-2', supplierName: 'Direct vendor', date: '2026-12-03', total: 800, paid: 200, outstanding: 600, status: 'Partially paid', mode: 'Credit', notes: null, lines: [] }],
    }
    expect(receivablesSummary(input, '2026-12-13')).toEqual({ total: 8_500, partyCount: 3, overdueCount: 1, overdueAmount: 5_000 })
    expect(payablesSummary(input)).toEqual({ total: 4_600, partyCount: 2 })
  })
})

describe('Home custom range (the app\'s Custom Range)', () => {
  const bill = (id: string, date: string, total: number) => invoice(id, date, total)
  const input = { invoices: [bill('a', '2026-12-02', 1000), bill('b', '2026-12-10', 3000), bill('c', '2026-11-25', 500)], payments: [], expenses: [], products: [], customers: [], suppliers: [], purchases: [], notes: [], partyUid: () => '' } as unknown as Parameters<typeof homeCustom>[0]
  it('adds up the chosen days and compares with the equal period before it', () => {
    const snap = homeCustom(input, '2026-12-01', '2026-12-10')
    expect(snap.sales).toBe(4000)
    expect(snap.comparisonLabel).toBe('vs prev 10 d')
    expect(snap.salesHistory).toHaveLength(10)
    expect(snap.salesHistory[1]).toBe(1000)
    expect(snap.trends.sales.flat).toBe(false)
  })
  it('uses one bar per month for long ranges', () => {
    const snap = homeCustom(input, '2026-10-15', '2026-12-31')
    expect(snap.salesHistory).toHaveLength(3)
    expect(snap.sales).toBe(4500)
  })
})
