import { useEffect, useMemo, useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { ArrowDownRight, ArrowRight, ArrowUpRight, Boxes, CalendarDays, CheckCircle2, ChevronDown, CircleAlert, Package, PackagePlus, ReceiptIndianRupee, RefreshCw, ShieldCheck, UserPlus, Users, Wallet } from 'lucide-react'
import { NavLink } from 'react-router-dom'
import { api, businessQueryKey, type Business, type DashboardSummary } from '../../lib/api'
import { Sk, SkeletonList, SkeletonRegion, SkeletonTable } from '../../components/Skeleton'
import { pullBusinessChanges } from '../../lib/sync'
import { TIMEFRAMES, type MonthTotal, type Timeframe } from './dashboardView'
import './DashboardPage.css'

const EMPTY_SNAPSHOT = { sales: 0, salesCount: 0, moneyIn: 0, moneyInCount: 0, expenses: 0, expenseCount: 0 }
const currency = new Intl.NumberFormat('en-IN', { style: 'currency', currency: 'INR', maximumFractionDigits: 2 })
const date = new Intl.DateTimeFormat('en-IN', { day: '2-digit', month: 'short', timeZone: 'Asia/Kolkata' })
const money = (paise: number) => currency.format(paise / 100)
const wholeCurrency = new Intl.NumberFormat('en-IN', { style: 'currency', currency: 'INR', maximumFractionDigits: 0 })
/** Snapshot figures drop paise once they reach ₹1,000 so three values fit side by side, as on the mobile card. */
const snapshotMoney = (paise: number) => (Math.abs(paise) >= 100_000 ? wholeCurrency.format(Math.round(paise / 100)) : money(paise))
const safeDate = (value: string) => {
  const parsed = new Date(value)
  return Number.isNaN(parsed.getTime()) ? '—' : date.format(parsed)
}

export function DashboardPage({ business, businessId, ownerName }: { business: Business; businessId: string; ownerName?: string }) {
  const client = useQueryClient()
  const [timeframe, setTimeframe] = useState<Timeframe>('month')
  // One small request: the server adds up the figures (backend/src/services/reportRoutes.ts) instead of
  // the browser downloading every bill, payment and expense.
  const dashboardKey = useMemo(() => businessQueryKey(businessId, 'dashboard'), [businessId])
  const dashboard = useQuery({ queryKey: dashboardKey, queryFn: api.dashboard, enabled: !!businessId, staleTime: 20_000 })

  useEffect(() => {
    let active = true
    const pull = async () => {
      try {
        await pullBusinessChanges(businessId, page => {
          if (!active) return
          const watched = ['invoice', 'invoices', 'product', 'products', 'stockmove', 'stock_move', 'customer', 'customers', 'supplier', 'suppliers', 'payment', 'payments', 'expense', 'expenses']
          if (page.changes.some(change => watched.includes(change.entity.toLowerCase()))) void client.invalidateQueries({ queryKey: dashboardKey })
        })
      } catch { /* Preserve the current snapshot and retry on the next poll. */ }
    }
    void pull()
    const timer = window.setInterval(() => { void pull() }, 45_000)
    return () => { active = false; window.clearInterval(timer) }
  }, [businessId, client, dashboardKey])

  const d: DashboardSummary | undefined = dashboard.data
  const loading = dashboard.isLoading
  const snapshot = d?.snapshots[timeframe] ?? EMPTY_SNAPSHOT
  const months = d?.months ?? []
  const fetchErrors = dashboard.error ? [dashboard.error] : []
  const fetching = dashboard.isFetching
  const retry = () => { void dashboard.refetch() }
  const timeframeLabel = TIMEFRAMES.find(item => item.value === timeframe)?.label ?? 'This month'
  const firstName = (ownerName?.trim() || business.name).split(' ')[0]

  return <div className="live-dashboard">
    <div className="dash-welcome">
      <div><h1>Good {greeting()}, {firstName}</h1><p>Here’s your business summary for <b>{business.name}</b>.</p></div>
      <div className="dash-actions"><span className="dash-date"><CalendarDays size={16}/>{todayLabel()}</span><button className="secondary-button" onClick={retry} disabled={fetching} aria-label="Refresh dashboard"><RefreshCw size={15} className={fetching ? 'spin-icon' : ''}/> Refresh</button></div>
    </div>

    {fetchErrors.length > 0 && <div className="dash-alert" role="status"><CircleAlert size={17}/><span>Some workspace data could not be loaded. Available figures remain visible.</span><button onClick={retry}>Retry</button></div>}

    <div className="dash-hero-row">
      <section className="dash-snapshot" aria-labelledby="dash-snapshot-title">
        <header>
          <h2 id="dash-snapshot-title">{timeframe === 'today' ? 'Today’s snapshot' : `${timeframeLabel}’s snapshot`}</h2>
          <label className="dash-timeframe"><span className="sr-only">Snapshot period</span><select value={timeframe} onChange={event => setTimeframe(event.target.value as Timeframe)}>{TIMEFRAMES.map(item => <option key={item.value} value={item.value}>{item.label}</option>)}</select><ChevronDown size={15} aria-hidden="true"/></label>
        </header>
        <div className="dash-snapshot-values">
          <SnapshotValue label="Sales" loading={loading} value={snapshotMoney(snapshot.sales)} hint={`${snapshot.salesCount} invoice${snapshot.salesCount === 1 ? '' : 's'}`} />
          <SnapshotValue label="Money in" loading={loading} value={snapshotMoney(snapshot.moneyIn)} hint={`${snapshot.moneyInCount} payment${snapshot.moneyInCount === 1 ? '' : 's'}`} />
          <SnapshotValue label="Expenses" loading={loading} value={snapshotMoney(snapshot.expenses)} hint={`${snapshot.expenseCount} entr${snapshot.expenseCount === 1 ? 'y' : 'ies'}`} />
        </div>
        <footer><NavLink to="/sales">Open sales <ArrowRight size={15}/></NavLink><NavLink to="/payments">Payments &amp; expenses <ArrowRight size={15}/></NavLink></footer>
      </section>
      <section className="dash-chart-card" aria-labelledby="dash-chart-title">
        <header><div><span className="dash-kicker">Last 6 months</span><h2 id="dash-chart-title">Invoice totals by month</h2></div></header>
        {loading ? <ChartSkeleton /> : !d ? <PanelState text="Invoice data is unavailable." retry={retry} /> : <MonthChart months={months} />}
      </section>
    </div>

    <section aria-labelledby="dash-quick-title">
      <h2 className="dash-section-title" id="dash-quick-title">Quick actions</h2>
      <div className="dash-quick">
        <QuickAction to="/sales" icon={ReceiptIndianRupee} label="Sales" detail="Invoices & print" primary />
        <QuickAction to="/payments" icon={Wallet} label="Payment in" detail="Money received" />
        <QuickAction to="/inventory" icon={PackagePlus} label="Add product" detail="Catalogue & stock" />
        <QuickAction to="/parties" icon={UserPlus} label="Add party" detail="Customers & suppliers" />
        <QuickAction to="/compliance" icon={ShieldCheck} label="GST center" detail="e-Invoice & e-Way bill" />
      </div>
    </section>

    <section aria-labelledby="dash-overview-title">
      <h2 className="dash-section-title" id="dash-overview-title">Business overview</h2>
      <div className="dash-metrics">
        <Metric icon={ArrowUpRight} label="Invoices this month" loading={loading} value={String(d?.monthInvoices ?? 0)} hint={`${money(d?.monthTotal ?? 0)} invoiced`} tone="blue" link="/sales" />
        <Metric icon={Boxes} label="Active products" loading={loading} value={String(d?.activeProducts ?? 0)} hint={`${d?.lowStock ?? 0} need stock attention`} tone="green" link="/inventory" />
        <Metric icon={Users} label="Customers & suppliers" loading={loading} value={String((d?.customers ?? 0) + (d?.suppliers ?? 0))} hint={`${d?.customers ?? 0} customers · ${d?.suppliers ?? 0} suppliers`} tone="orange" link="/parties" />
      </div>
    </section>

    <div className="dash-panels">
      <section className="dash-panel dash-invoices"><header><div><span className="dash-kicker">Recent activity</span><h2>Latest invoices</h2></div><NavLink to="/sales">View all <ArrowRight size={14}/></NavLink></header>
        {loading ? <SkeletonTable label="Loading latest invoices" rows={5} columns={4} /> : !d ? <PanelState text="Invoice data is unavailable." retry={retry} /> : d.latestInvoices.length === 0 ? <PanelState text="No invoices yet. Invoices created in Billket will appear here." /> : <div className="dash-table-wrap"><table className="dash-table"><thead><tr><th>Invoice</th><th>Customer</th><th>Date</th><th className="dash-amount">Total</th></tr></thead><tbody>{d.latestInvoices.map(invoice => <tr key={invoice.id}><td><b>{invoice.number || 'Invoice'}</b><small className={`dash-status ${statusTone(invoice.status)}`}>{invoice.status || 'Recorded'}</small></td><td>{invoice.customerName || 'Walk-in customer'}</td><td>{safeDate(invoice.date)}</td><td className="dash-amount"><b>{money(invoice.total)}</b></td></tr>)}</tbody></table></div>}
      </section>

      <section className="dash-panel dash-stock"><header><div><span className="dash-kicker">Alert center</span><h2>Stock attention</h2></div><NavLink to="/inventory">Inventory <ArrowRight size={14}/></NavLink></header>
        {loading ? <SkeletonList label="Loading stock alerts" rows={4} /> : !d ? <PanelState text="Product data is unavailable." retry={retry} /> : d.latestStock.length === 0 ? <div className="dash-all-clear"><span><CheckCircle2 size={20}/></span><b>All caught up</b><small>{d.activeProducts ? 'No products are at or below their stock threshold.' : 'Products added in Billket will appear here.'}</small></div> : <div className="dash-stock-list">{d.latestStock.map(product => <div className="dash-stock-item" key={product.id}><span className={`dash-stock-icon ${product.stock <= 0 ? 'is-empty' : ''}`}>{product.stock <= 0 ? <ArrowDownRight size={16}/> : <Package size={16}/>}</span><span className="dash-stock-name"><b>{product.name}</b><small>{product.stock <= 0 ? 'Out of stock' : 'Low stock'} · threshold {quantity(product.lowStockThreshold)} {product.unit || 'pc'}</small></span><span className={`dash-stock-qty ${product.stock <= 0 ? 'is-empty' : ''}`}>{quantity(product.stock)}<small>{product.unit || 'pc'}</small></span></div>)}</div>}
      </section>
    </div>
    <p className="dash-footnote">Figures come from your selected business and refresh automatically when the Billket app syncs.</p>
  </div>
}

function SnapshotValue({ label, value, hint, loading }: { label: string; value: string; hint: string; loading: boolean }) {
  return <div className="dash-snapshot-value"><span>{label}</span>{loading ? <><Sk className="sk-on-dark" w="78%" h={28} r={8} /><Sk className="sk-on-dark" w="44%" h={11} /></> : <><b>{value}</b><small>{hint}</small></>}</div>
}

function QuickAction({ to, icon: Icon, label, detail, primary }: { to: string; icon: typeof ReceiptIndianRupee; label: string; detail: string; primary?: boolean }) {
  return <NavLink to={to} className={`dash-quick-action ${primary ? 'is-primary' : ''}`}><span className="dash-quick-icon"><Icon size={22} strokeWidth={1.9}/></span><b>{label}</b><small>{detail}</small></NavLink>
}

function ChartSkeleton() {
  return <SkeletonRegion label="Loading invoice chart" className="dash-chart-skeleton"><Sk w={140} h={22} r={7} /><div>{[38, 62, 46, 80, 54, 92].map((height, index) => <Sk key={index} w="100%" h={`${height}%`} r="6px 6px 0 0" />)}</div></SkeletonRegion>
}

function MonthChart({ months }: { months: MonthTotal[] }) {
  const [active, setActive] = useState<number | null>(null)
  const max = Math.max(...months.map(month => month.total), 0)
  const scaleMax = max > 0 ? niceCeiling(max) : 1
  const ticks = [scaleMax, scaleMax / 2, 0]
  const shown = active ?? months.length - 1
  return <div className="dash-chart">
    <div className="dash-chart-readout" aria-live="polite"><b>{money(months[shown]?.total ?? 0)}</b><span>{months[shown]?.label} · {months[shown]?.count ?? 0} invoice{months[shown]?.count === 1 ? '' : 's'}</span></div>
    <div className="dash-chart-plot" onMouseLeave={() => setActive(null)}>
      <div className="dash-chart-grid" aria-hidden="true">{ticks.map(tick => <div key={tick}><span>{compactMoney(tick)}</span></div>)}</div>
      <div className="dash-chart-bars">{months.map((month, index) => <button type="button" key={month.key} className={`dash-bar ${index === shown ? 'is-active' : ''}`} onMouseEnter={() => setActive(index)} onFocus={() => setActive(index)} onBlur={() => setActive(null)} aria-label={`${month.label}: ${money(month.total)} from ${month.count} invoices`}>
        <span className="dash-bar-track"><span className="dash-bar-fill" style={{ height: `${month.total > 0 ? Math.max(2, (month.total / scaleMax) * 100) : 0}%` }}/></span>
        <span className="dash-bar-label">{month.label}</span>
      </button>)}</div>
    </div>
    <table className="sr-only"><caption>Invoice totals by month</caption><thead><tr><th>Month</th><th>Total</th><th>Invoices</th></tr></thead><tbody>{months.map(month => <tr key={month.key}><td>{month.label}</td><td>{money(month.total)}</td><td>{month.count}</td></tr>)}</tbody></table>
  </div>
}

function Metric({ icon: Icon, label, value, hint, tone, link, loading }: { icon: typeof ReceiptIndianRupee; label: string; value: string; hint: string; tone: string; link: string; loading: boolean }) {
  return <NavLink className="dash-metric" to={link}><span className={`dash-metric-icon ${tone}`}><Icon size={18}/></span><span className="dash-metric-copy"><span className="dash-metric-label">{label}</span>{loading ? <><Sk w={64} h={26} r={7} style={{ margin: '4px 0 6px' }} /><Sk w="70%" h={10} /></> : <><b className="dash-metric-value">{value}</b><span className="dash-metric-hint">{hint}</span></>}</span><ArrowRight className="dash-metric-arrow" size={16}/></NavLink>
}

function PanelState({ text, retry }: { text: string; retry?: () => void }) {
  return <div className="dash-panel-state"><span>{text}</span>{retry && <button onClick={retry}>Retry</button>}</div>
}

function statusTone(status: string) {
  const value = status.toLowerCase()
  if (value.includes('paid') || value.includes('complete')) return 'status-good'
  if (value.includes('cancel') || value.includes('overdue')) return 'status-warn'
  return 'status-neutral'
}

function niceCeiling(value: number) {
  const magnitude = 10 ** Math.floor(Math.log10(value))
  const step = [1, 2, 2.5, 5, 10].find(candidate => candidate * magnitude >= value) ?? 10
  return step * magnitude
}

function compactMoney(paise: number) {
  const rupees = paise / 100
  if (rupees >= 1e7) return `₹${trim(rupees / 1e7)}Cr`
  if (rupees >= 1e5) return `₹${trim(rupees / 1e5)}L`
  if (rupees >= 1e3) return `₹${trim(rupees / 1e3)}K`
  return `₹${trim(rupees)}`
}

function trim(value: number) { return value.toFixed(1).replace(/\.0$/, '') }

function todayLabel() { return new Intl.DateTimeFormat('en-IN', { weekday: 'short', day: '2-digit', month: 'short', year: 'numeric', timeZone: 'Asia/Kolkata' }).format(getNow()) }

function quantity(value: number) {
  return Number.isInteger(value) ? String(value) : value.toFixed(2).replace(/0+$/, '').replace(/\.$/, '')
}

function greeting() {
  const hour = Number(new Intl.DateTimeFormat('en-IN', { timeZone: 'Asia/Kolkata', hour: 'numeric', hourCycle: 'h23' }).format(getNow()))
  return hour < 12 ? 'morning' : hour < 17 ? 'afternoon' : 'evening'
}

function getNow() {
  return new Date()
}

