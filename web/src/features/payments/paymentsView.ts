import type { Expense, Payment } from '../../lib/api'

export type PaymentFilter = 'all' | 'incoming' | 'outgoing' | 'expense'
export type FinancePeriod = 'month' | 'all'
export type FinanceActivity = {
  id: string
  kind: Exclude<PaymentFilter, 'all'>
  date: string
  amount: number
  mode: string
  title: string
  subtitle: string
  reference?: string | null
  notes?: string | null
}

export function buildFinanceActivity(payments: Payment[], expenses: Expense[]): FinanceActivity[] {
  const paymentRows = payments.filter(payment => payment.type?.toLowerCase() !== 'expense').map(payment => {
    const outgoing = payment.type?.toLowerCase() === 'out'
    const party = payment.partyName?.trim()
    return {
      id: `payment:${payment.id}`,
      kind: outgoing ? 'outgoing' as const : 'incoming' as const,
      date: payment.date,
      amount: safeAmount(payment.amount),
      mode: payment.mode || '—',
      title: outgoing ? 'Payment out' : 'Payment in',
      subtitle: party || payment.invoiceNumber || (payment.partyType ? titleCase(payment.partyType) : 'Unassigned party'),
      reference: payment.reference,
      notes: payment.notes,
    }
  })
  const expenseRows = expenses.map(expense => ({
    id: `expense:${expense.id}`,
    kind: 'expense' as const,
    date: expense.date,
    amount: safeAmount(expense.amount),
    mode: expense.mode || '—',
    title: expense.category || 'Expense',
    subtitle: expense.vendor || expense.description || 'No vendor details',
    reference: null,
    notes: expense.description,
  }))
  return [...paymentRows, ...expenseRows].sort((a, b) => timestamp(b.date) - timestamp(a.date))
}

export function filterFinanceActivity(rows: FinanceActivity[], query: string, filter: PaymentFilter, period: FinancePeriod, now: Date) {
  const monthStart = indiaMonthStart(now).getTime()
  const normalized = query.trim().toLocaleLowerCase('en-IN')
  return rows.filter(row => {
    const time = timestamp(row.date)
    const matchesPeriod = period === 'all' || (time >= monthStart && time <= now.getTime())
    const matchesKind = filter === 'all' || row.kind === filter
    const searchable = [row.title, row.subtitle, row.mode, row.reference, row.notes].filter(Boolean).join(' ').toLocaleLowerCase('en-IN')
    return matchesPeriod && matchesKind && (!normalized || searchable.includes(normalized))
  })
}

export function summarizeFinanceActivity(rows: FinanceActivity[]) {
  return rows.reduce((summary, row) => {
    if (row.kind === 'incoming') summary.incoming += row.amount
    else if (row.kind === 'outgoing') summary.outgoing += row.amount
    else summary.expenses += row.amount
    return summary
  }, { incoming: 0, outgoing: 0, expenses: 0 })
}

function timestamp(value: string) {
  const time = new Date(value).getTime()
  return Number.isFinite(time) ? time : 0
}

function safeAmount(value: number) {
  return Number.isFinite(value) ? Math.trunc(value) : 0
}

function titleCase(value: string) {
  return value.charAt(0).toUpperCase() + value.slice(1)
}

function indiaMonthStart(now: Date) {
  const parts = new Intl.DateTimeFormat('en-US', { timeZone: 'Asia/Kolkata', year: 'numeric', month: 'numeric' }).formatToParts(now)
  const year = Number(parts.find(part => part.type === 'year')?.value)
  const month = Number(parts.find(part => part.type === 'month')?.value)
  return new Date(Date.UTC(year, month - 1, 1) - 330 * 60 * 1000)
}
