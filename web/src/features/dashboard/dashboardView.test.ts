import { describe, expect, it } from 'vitest'
import type { Expense, Invoice, Payment, Product } from '../../lib/api'
import { monthlyInvoiceTotals, snapshotTotals, summarizeDashboard, timeframeStart } from './dashboardView'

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
