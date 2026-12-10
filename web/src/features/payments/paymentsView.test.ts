import { describe, expect, it } from 'vitest'
import type { Expense, Payment } from '../../lib/api'
import { buildFinanceActivity, filterFinanceActivity, summarizeFinanceActivity } from './paymentsView'

const payment = (id: string, date: string, amount: number, type: string, partyName = 'Northwind Stores'): Payment => ({ id, date, amount, type, mode: 'Cash', partyName })
const expense = (id: string, date: string, amount: number): Expense => ({ id, date, amount, mode: 'UPI', category: 'Travel', vendor: 'City Cab' })

describe('payments and expenses view helpers', () => {
  const rows = buildFinanceActivity([
    payment('in', '2026-05-16T08:00:00.000Z', 12_500, 'in'),
    payment('out', '2026-05-14T08:00:00.000Z', 4_000, 'out', 'Asha Suppliers'),
    payment('older', '2026-04-30T18:29:59.000Z', 900, 'in'),
    payment('legacy-expense-copy', '2026-05-15T08:00:00.000Z', 1_250, 'expense'),
  ], [expense('fuel', '2026-05-15T08:00:00.000Z', 1_250)])

  it('keeps payment direction and expense amounts distinct in paise', () => {
    expect(summarizeFinanceActivity(rows)).toEqual({ incoming: 13_400, outgoing: 4_000, expenses: 1_250 })
    expect(rows.map(row => row.kind)).toEqual(['incoming', 'expense', 'outgoing', 'incoming'])
  })

  it('filters by India calendar month, type, and searchable party/vendor text', () => {
    const currentMonth = filterFinanceActivity(rows, '', 'all', 'month', new Date('2026-05-16T12:00:00.000Z'))
    expect(currentMonth.map(row => row.id)).toEqual(['payment:in', 'expense:fuel', 'payment:out'])
    expect(filterFinanceActivity(rows, 'asha', 'outgoing', 'month', new Date('2026-05-16T12:00:00.000Z')).map(row => row.id)).toEqual(['payment:out'])
    expect(filterFinanceActivity(rows, 'city cab', 'all', 'all', new Date('2026-05-16T12:00:00.000Z')).map(row => row.id)).toEqual(['expense:fuel'])
  })
})
