import { useEffect, useMemo, useState, type ReactNode } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { ArrowDownLeft, ArrowUpRight, CalendarDays, CheckCircle2, CircleAlert, CreditCard, ReceiptText, RefreshCw, Search, WalletCards, X } from 'lucide-react'
import { api, businessQueryKey } from '../../lib/api'
import { pullBusinessChanges } from '../../lib/sync'
import { buildFinanceActivity, filterFinanceActivity, summarizeFinanceActivity, type FinancePeriod, type PaymentFilter } from './paymentsView'
import { Sk, SkeletonTable } from '../../components/Skeleton'
import { PaymentForm } from './PaymentForm'
import { purchasePaidFromLog, purchasesOf } from '../../lib/purchases'
import { withPaymentsAtBilling } from '../../lib/reports'
import { useSyncLog } from '../../lib/syncLog'
import { ExpenseForm } from './ExpenseForm'
import './PaymentsPage.css'

const currency = new Intl.NumberFormat('en-IN', { style: 'currency', currency: 'INR', maximumFractionDigits: 2 })
const date = new Intl.DateTimeFormat('en-IN', { day: '2-digit', month: 'short', year: 'numeric', timeZone: 'Asia/Kolkata' })
const EMPTY_PAYMENTS: Awaited<ReturnType<typeof api.payments>> = []
const EMPTY_EXPENSES: Awaited<ReturnType<typeof api.expenses>> = []

const money = (paise: number) => currency.format(paise / 100)
const formatDate = (value: string) => {
  const parsed = new Date(value)
  return Number.isNaN(parsed.getTime()) ? '—' : date.format(parsed)
}

export function PaymentsPage({ businessId, businessName }: { businessId: string; businessName: string }) {
  const [filter, setFilter] = useState<PaymentFilter>('all')
  const [period, setPeriod] = useState<FinancePeriod>('month')
  const [search, setSearch] = useState('')
  const [form, setForm] = useState<'in' | 'out' | 'expense' | null>(null)
  const [notice, setNotice] = useState('')
  const client = useQueryClient()
  const paymentKey = useMemo(() => businessQueryKey(businessId, 'payments'), [businessId])
  const expenseKey = useMemo(() => businessQueryKey(businessId, 'expenses'), [businessId])
  const payments = useQuery({ queryKey: paymentKey, queryFn: api.payments, enabled: !!businessId, staleTime: 20_000 })
  const expenses = useQuery({ queryKey: expenseKey, queryFn: api.expenses, enabled: !!businessId, staleTime: 20_000 })
  const invoices = useQuery({ queryKey: businessQueryKey(businessId, 'invoices'), queryFn: api.invoices, enabled: !!businessId, staleTime: 20_000 })
  const log = useSyncLog(businessId)

  useEffect(() => {
    let active = true
    const pull = async () => {
      try {
        await pullBusinessChanges(businessId, page => {
          if (!active) return
          const entities = new Set(page.changes.map(change => change.entity.toLowerCase()))
          if (['payment', 'payments'].some(entity => entities.has(entity))) void client.invalidateQueries({ queryKey: paymentKey })
          if (['expense', 'expenses', 'purchase', 'purchases'].some(entity => entities.has(entity))) void client.invalidateQueries({ queryKey: expenseKey })
        })
      } catch { /* Keep the current view and retry on the next sync poll. */ }
    }
    void pull()
    const timer = window.setInterval(() => { void pull() }, 45_000)
    return () => { active = false; window.clearInterval(timer) }
  }, [businessId, client, expenseKey, paymentKey])

  // Money taken with a bill (or paid with a purchase) on a phone is stored on that bill; show it as the app does.
  const allRows = useMemo(() => {
    const purchases = purchasesOf(expenses.data ?? EMPTY_EXPENSES, payments.data ?? EMPTY_PAYMENTS, purchasePaidFromLog(log.data?.records))
    return buildFinanceActivity(withPaymentsAtBilling(invoices.data ?? [], purchases, payments.data ?? EMPTY_PAYMENTS), expenses.data ?? EMPTY_EXPENSES)
  }, [payments.data, expenses.data, invoices.data, log.data])
  const summaryRows = useMemo(() => filterFinanceActivity(allRows, '', 'all', period, getNow()), [allRows, period])
  const visibleRows = useMemo(() => filterFinanceActivity(allRows, search, filter, period, getNow()), [allRows, filter, period, search])
  const summary = summarizeFinanceActivity(summaryRows)
  const loading = payments.isLoading || expenses.isLoading
  const fetching = payments.isFetching || expenses.isFetching
  const hasError = payments.error || expenses.error
  const done = (message: string) => { setForm(null); setNotice(`${message} Your phones apply it on their next sync.`); void client.invalidateQueries({ queryKey: paymentKey }); void client.invalidateQueries({ queryKey: expenseKey }) }
  const retry = () => { void Promise.all([payments.refetch(), expenses.refetch()]) }

  return <div className="finance-page">
    <div className="finance-heading"><div><div className="finance-eyebrow"><span/> FINANCE</div><h1>Payments &amp; expenses</h1><p>Record and review money in, money out and expenses for <b>{businessName}</b>.</p></div><div className="finance-actions"><button className="finance-refresh" onClick={retry} disabled={fetching}><RefreshCw size={15} className={fetching ? 'finance-spin' : ''}/> Refresh</button><button className="secondary-button" onClick={() => setForm('expense')}><ReceiptText size={16}/> Add expense</button><button className="secondary-button" onClick={() => setForm('out')}><ArrowUpRight size={16}/> Payment out</button><button className="primary-button" onClick={() => setForm('in')}><ArrowDownLeft size={16}/> Payment in</button></div></div>

    {notice && <div className="finance-notice" role="status"><CheckCircle2 size={18}/><span>{notice}</span><button className="icon-button" aria-label="Dismiss" onClick={() => setNotice('')}><X size={16}/></button></div>}

    {hasError && <div className="finance-alert" role="status"><CircleAlert size={17}/><span>Some finance records could not be loaded. Available records are still shown.</span><button onClick={retry}>Retry</button></div>}

    <div className="finance-period" role="group" aria-label="Transaction period"><CalendarDays size={15}/><span>Showing</span><button className={period === 'month' ? 'active' : ''} onClick={() => setPeriod('month')}>This month</button><button className={period === 'all' ? 'active' : ''} onClick={() => setPeriod('all')}>All records</button></div>

    <div className="finance-summary">
      <Summary icon={ArrowDownLeft} label="Money received" value={loading ? <Sk w={120} h={28} r={7} /> : money(summary.incoming)} helper={`${summaryRows.filter(row => row.kind === 'incoming').length} payment${summaryRows.filter(row => row.kind === 'incoming').length === 1 ? '' : 's'}`} tone="received" />
      <Summary icon={ArrowUpRight} label="Money paid out" value={loading ? <Sk w={120} h={28} r={7} /> : money(summary.outgoing)} helper={`${summaryRows.filter(row => row.kind === 'outgoing').length} payment${summaryRows.filter(row => row.kind === 'outgoing').length === 1 ? '' : 's'}`} tone="paid" />
      <Summary icon={ReceiptText} label="Expenses recorded" value={loading ? <Sk w={120} h={28} r={7} /> : money(summary.expenses)} helper={`${summaryRows.filter(row => row.kind === 'expense').length} entr${summaryRows.filter(row => row.kind === 'expense').length === 1 ? 'y' : 'ies'}`} tone="expense" />
    </div>

    <section className="finance-ledger"><header className="finance-ledger-head"><div><span className="finance-kicker">BUSINESS RECORDS</span><h2>Transaction history</h2></div><div className="finance-search"><Search size={15}/><input value={search} onChange={event => setSearch(event.target.value)} placeholder="Search party, vendor, notes…" aria-label="Search transactions"/></div></header>
      <div className="finance-filters" role="tablist" aria-label="Transaction type">{([['all', 'All activity'], ['incoming', 'Money in'], ['outgoing', 'Money out'], ['expense', 'Expenses']] as const).map(([value, label]) => <button key={value} role="tab" aria-selected={filter === value} className={filter === value ? 'active' : ''} onClick={() => setFilter(value)}>{label}</button>)}</div>
      {loading ? <SkeletonTable label="Loading transactions" rows={6} columns={4} avatar /> : visibleRows.length === 0 ? <div className="finance-state"><span className="finance-empty-icon"><WalletCards size={22}/></span><b>{search ? 'No matching transactions' : allRows.length ? 'No records match this view' : 'No transactions yet'}</b><p>{search ? 'Try a different name, reference, category, or note.' : 'Payments and expenses recorded in Billket will appear here.'}</p></div> : <div className="finance-table-scroll"><table className="finance-table"><thead><tr><th>TRANSACTION</th><th>PARTY / VENDOR</th><th>DATE</th><th>METHOD</th><th className="finance-amount">AMOUNT</th></tr></thead><tbody>{visibleRows.map(row => <tr key={row.id}><td><span className={`finance-kind-icon ${row.kind}`}>{row.kind === 'incoming' ? <ArrowDownLeft size={15}/> : row.kind === 'outgoing' ? <ArrowUpRight size={15}/> : <CreditCard size={15}/>}</span><span className="finance-kind-copy"><b>{row.title}</b><small>{row.kind === 'expense' ? 'Expense' : row.kind === 'incoming' ? 'Payment received' : 'Payment sent'}</small></span></td><td><b className="finance-party">{row.subtitle}</b>{row.reference && <small className="finance-reference">Ref. {row.reference}</small>}</td><td>{formatDate(row.date)}</td><td>{row.mode}</td><td className={`finance-amount finance-value ${row.kind === 'incoming' ? 'value-in' : 'value-out'}`}>{row.kind === 'incoming' ? '+' : '−'}{money(row.amount)}</td></tr>)}</tbody></table></div>}
      <footer className="finance-ledger-foot"><span>{visibleRows.length} record{visibleRows.length === 1 ? '' : 's'}</span><span>Shared with your Billket app</span></footer>
    </section>
    {form && (form === 'expense'
      ? <ExpenseForm businessId={businessId} onClose={() => setForm(null)} onSaved={done} />
      : <PaymentForm businessId={businessId} direction={form} onClose={() => setForm(null)} onSaved={done} />)}
  </div>
}

function Summary({ icon: Icon, label, value, helper, tone }: { icon: typeof ArrowDownLeft; label: string; value: ReactNode; helper: string; tone: string }) {
  return <article className="finance-summary-card"><span className={`finance-summary-icon ${tone}`}><Icon size={18}/></span><span className="finance-summary-label">{label}</span><b>{value}</b><small>{helper}</small></article>
}

function getNow() { return new Date() }
