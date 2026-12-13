import { useEffect, useMemo, useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { ArrowDownLeft, ArrowDownRight, ArrowRight, ArrowUpRight, CalendarDays, CheckCircle2, ChevronDown, ChevronRight, CircleAlert, Minus, Package, PackagePlus, ReceiptIndianRupee, RefreshCw, ShieldCheck, TrendingDown, TrendingUp, UserPlus, Wallet } from 'lucide-react'
import { NavLink } from 'react-router-dom'
import { api, businessQueryKey, type Business, type DashboardSummary, type HomeTrend } from '../../lib/api'
import { Sk, SkeletonList, SkeletonRegion, SkeletonTable } from '../../components/Skeleton'
import { pullBusinessChanges } from '../../lib/sync'
import { TIMEFRAMES, type MonthTotal, type Timeframe } from './dashboardView'
import './DashboardPage.css'

const FLAT: HomeTrend = { percent: 0, formatted: '0.0%', negative: false, flat: true }
const EMPTY_HOME = { sales: 0, purchases: 0, expenses: 0, revenue: 0, profit: 0, trends: { sales: FLAT, purchases: FLAT, expenses: FLAT, revenue: FLAT, profit: FLAT }, comparisonLabel: 'vs last month', salesHistory: [] as number[], profitHistory: [] as number[] }
const currency = new Intl.NumberFormat('en-IN', { style: 'currency', currency: 'INR', maximumFractionDigits: 2 })
const date = new Intl.DateTimeFormat('en-IN', { day: '2-digit', month: 'short', timeZone: 'Asia/Kolkata' })
const money = (paise: number) => currency.format(paise / 100)
const wholeCurrency = new Intl.NumberFormat('en-IN', { style: 'currency', currency: 'INR', maximumFractionDigits: 0 })
/** Amounts as the app writes them (formatPaise): paise only when there are some, e.g. ₹66,592 and ₹3,552.98. */
const appMoney = (paise: number) => (paise % 100 === 0 ? wholeCurrency.format(paise / 100) : money(paise))
const safeDate = (value: string) => {
  const parsed = new Date(value)
  return Number.isNaN(parsed.getTime()) ? '—' : date.format(parsed)
}

export function DashboardPage({ business, businessId, ownerName, canViewCosts = true, canViewPL = true }: { business: Business; businessId: string; ownerName?: string; canViewCosts?: boolean; canViewPL?: boolean }) {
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
  // Same figures as the app's Home screen (backend/src/reportlib/dashboard.ts homeSnapshot).
  const home = d?.home?.[timeframe] ?? EMPTY_HOME
  const hidden = '••••'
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
          <SnapshotValue label="Sales" loading={loading} value={appMoney(home.sales)} trend={home.trends.sales} />
          <SnapshotValue label="Purchases" loading={loading} value={canViewCosts ? appMoney(home.purchases) : hidden} trend={canViewCosts ? home.trends.purchases : undefined} />
          <SnapshotValue label="Expenses" loading={loading} value={canViewCosts ? appMoney(home.expenses) : hidden} trend={canViewCosts ? home.trends.expenses : undefined} />
        </div>
        <footer><span className="dash-compare">Change {home.comparisonLabel}</span><NavLink to="/sales">Open sales <ArrowRight size={15}/></NavLink><NavLink to="/payments">Payments &amp; expenses <ArrowRight size={15}/></NavLink></footer>
      </section>
      <section className="dash-chart-card" aria-labelledby="dash-chart-title">
        <header><div><span className="dash-kicker">Last 6 months</span><h2 id="dash-chart-title">Invoice totals by month</h2></div></header>
        {loading ? <ChartSkeleton /> : !d ? <PanelState text="Invoice data is unavailable." retry={retry} /> : <MonthChart months={months} />}
      </section>
    </div>

    <div className={`dash-cashflow ${canViewCosts ? '' : 'is-single'}`}>
      <NavLink to="/parties" className="dash-flow is-collect" aria-label={`To collect: ${appMoney(d?.toCollect?.total ?? 0)}`}>
        <header><span className="dash-flow-icon"><ArrowDownLeft size={17}/></span><b>To Collect</b><ChevronRight size={16} className="dash-flow-go"/></header>
        {loading ? <Sk w="62%" h={28} r={8} /> : <strong>{appMoney(d?.toCollect?.total ?? 0)}</strong>}
        <footer><span>{(d?.toCollect?.partyCount ?? 0) > 0 ? `${d!.toCollect!.partyCount} ${d!.toCollect!.partyCount === 1 ? 'party' : 'parties'}` : 'All clear'}</span>{(d?.toCollect?.overdueCount ?? 0) > 0 && <em>{d!.toCollect!.overdueCount} overdue</em>}</footer>
      </NavLink>
      {canViewCosts && <NavLink to="/parties?tab=suppliers" className="dash-flow is-pay" aria-label={`To pay: ${appMoney(d?.toPay?.total ?? 0)}`}>
        <header><span className="dash-flow-icon"><ArrowUpRight size={17}/></span><b>To Pay</b><ChevronRight size={16} className="dash-flow-go"/></header>
        {loading ? <Sk w="62%" h={28} r={8} /> : <strong>{appMoney(d?.toPay?.total ?? 0)}</strong>}
        <footer><span>{(d?.toPay?.partyCount ?? 0) > 0 ? `${d!.toPay!.partyCount} ${d!.toPay!.partyCount === 1 ? 'supplier' : 'suppliers'}` : 'All clear'}</span></footer>
      </NavLink>}
    </div>

    <section aria-labelledby="dash-overview-title">
      <div className="dash-section-head"><h2 className="dash-section-title" id="dash-overview-title">Business overview</h2><span className="dash-section-note">{timeframeLabel}</span></div>
      <div className="dash-overview">
        <OverviewCard label="Revenue" loading={loading} value={appMoney(home.revenue)} trend={home.trends.revenue} comparison={home.comparisonLabel} data={home.salesHistory} />
        <OverviewCard label="Net Profit" loading={loading} value={canViewPL ? appMoney(home.profit) : hidden} trend={canViewPL ? home.trends.profit : undefined} comparison={home.comparisonLabel} data={canViewPL ? home.profitHistory : []} negativeValue={canViewPL && home.profit < 0} />
      </div>
    </section>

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

function SnapshotValue({ label, value, trend, loading }: { label: string; value: string; trend?: HomeTrend; loading: boolean }) {
  return <div className="dash-snapshot-value"><span>{label}</span>{loading ? <><Sk className="sk-on-dark" w="78%" h={28} r={8} /><Sk className="sk-on-dark" w="44%" h={11} /></> : <><b>{value}</b>{trend ? <TrendChip trend={trend} /> : <small>Restricted</small>}</>}</div>
}

/** The app's green/red/grey change pill. */
function TrendChip({ trend }: { trend: HomeTrend }) {
  const Icon = trend.flat ? Minus : trend.negative ? TrendingDown : TrendingUp
  return <span className={`dash-trend ${trend.flat ? 'is-flat' : trend.negative ? 'is-down' : 'is-up'}`}><Icon size={14} aria-hidden="true"/>{trend.flat ? 'No change' : trend.formatted}</span>
}

function OverviewCard({ label, value, trend, comparison, data, loading, negativeValue }: { label: string; value: string; trend?: HomeTrend; comparison: string; data: number[]; loading: boolean; negativeValue?: boolean }) {
  const tone = !trend || trend.flat ? 'is-flat' : negativeValue || trend.negative ? 'is-down' : 'is-up'
  const Icon = !trend || trend.flat ? Minus : trend.negative ? TrendingDown : TrendingUp
  return <article className={`dash-overview-card ${tone}`}>
    <header><span>{label}</span><span className="dash-overview-icon"><Icon size={16} aria-hidden="true"/></span></header>
    {loading ? <Sk w="60%" h={26} r={8} /> : <b className={negativeValue ? 'is-negative' : undefined}>{value}</b>}
    <small>{!trend ? 'Restricted' : trend.flat ? `No change ${comparison}` : `${trend.formatted} ${comparison}`}</small>
    <Sparkline data={data} />
  </article>
}

/** Small line chart of the period, like the app's sparkline. */
function Sparkline({ data }: { data: number[] }) {
  if (data.length < 2) return <div className="dash-spark is-empty" aria-hidden="true" />
  const min = Math.min(...data, 0), max = Math.max(...data, 0)
  const span = max - min || 1
  const points = data.map((value, index) => `${(index / (data.length - 1)) * 100},${36 - ((value - min) / span) * 32 - 2}`)
  return <svg className="dash-spark" viewBox="0 0 100 36" preserveAspectRatio="none" aria-hidden="true">
    <polygon points={`0,36 ${points.join(' ')} 100,36`} className="dash-spark-fill" />
    <polyline points={points.join(' ')} className="dash-spark-line" vectorEffect="non-scaling-stroke" />
  </svg>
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

