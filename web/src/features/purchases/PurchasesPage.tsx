import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { ArrowUpRight, CheckCircle2, ChevronDown, CircleAlert, Plus, Printer, RefreshCw, Search, ShoppingCart, X } from 'lucide-react'
import { api, businessQueryKey, type Business } from '../../lib/api'
import { purchaseLinesFromLog, purchasePaidFromLog, purchasesOf, purchaseTotals, type PurchaseBill } from '../../lib/purchases'
import { useSyncLog } from '../../lib/syncLog'
import { indiaToday } from '../../lib/sync'
import { Sk, SkeletonTable } from '../../components/Skeleton'
import { PrintableSheet, type SheetDoc } from '../../components/print/PrintSheet'
import { printDocument } from '../../components/print/printDocument'
import { businessSheetParts } from '../../components/print/sheetParts'
import { rupeesInWords } from '../../lib/amountWords'
import { PaymentForm } from '../payments/PaymentForm'
import { PurchaseBuilder } from './PurchaseBuilder'
import '../sales/SalesPage.css'
import '../documents/DocumentsPage.css'

const currency = new Intl.NumberFormat('en-IN', { style: 'currency', currency: 'INR', maximumFractionDigits: 2 })
const money = (paise = 0) => currency.format(paise / 100)
const shortDate = (value: string) => { const d = new Date(value); return Number.isNaN(d.getTime()) ? value : d.toLocaleDateString('en-IN', { day: '2-digit', month: 'short', year: 'numeric' }) }
const statusClass = (status: string) => `invoice-status doc-status-${status.toLowerCase().replace(/\s+/g, '-')}`

export function PurchasesPage({ business }: { business: Business }) {
  const client = useQueryClient()
  const expenses = useQuery({ queryKey: businessQueryKey(business.id, 'expenses'), queryFn: api.expenses, staleTime: 20_000, refetchInterval: 45_000 })
  const payments = useQuery({ queryKey: businessQueryKey(business.id, 'payments'), queryFn: api.payments, staleTime: 20_000, refetchInterval: 45_000 })
  const [search, setSearch] = useState('')
  const [status, setStatus] = useState('all')
  const [creating, setCreating] = useState(false)
  const [paying, setPaying] = useState(false)
  const [selected, setSelected] = useState<PurchaseBill | null>(null)
  const [notice, setNotice] = useState('')

  const log = useSyncLog(business.id)
  const bills = purchasesOf(expenses.data ?? [], payments.data ?? [], purchasePaidFromLog(log.data?.records), purchaseLinesFromLog(log.data?.records))
  const query = search.trim().toLowerCase()
  const visible = bills.filter(bill => (status === 'all' || bill.status.toLowerCase() === status) && (!query || `${bill.number} ${bill.supplierName}`.toLowerCase().includes(query)))
  const loading = expenses.isLoading || payments.isLoading
  const fetching = expenses.isFetching || payments.isFetching
  const month = indiaToday().slice(0, 7)
  const refresh = () => { void expenses.refetch(); void payments.refetch() }
  const done = (message: string) => { setCreating(false); setPaying(false); setNotice(message); void client.invalidateQueries({ queryKey: businessQueryKey(business.id, 'expenses') }); void client.invalidateQueries({ queryKey: businessQueryKey(business.id, 'payments') }) }

  return <section className="sales-page docs-page">
    <div className="sales-title-row"><div><div className="eyebrow"><span/> PURCHASES</div><h1>Purchases</h1><p>Record supplier bills for <b>{business.name}</b>. Stock and supplier balances update on every phone.</p></div>
      <div className="docs-actions"><button className="secondary-button" onClick={refresh} disabled={fetching}><RefreshCw size={16} className={fetching ? 'spin-icon' : ''}/> Refresh</button><button className="secondary-button" onClick={() => setPaying(true)}><ArrowUpRight size={16}/> Pay supplier</button><button className="primary-button" onClick={() => setCreating(true)}><Plus size={16}/> New purchase</button></div></div>

    {notice && <div className="sales-notice" role="status"><CheckCircle2 size={18}/><span>{notice} Your phones apply it on their next sync.</span><button className="icon-button" aria-label="Dismiss" onClick={() => setNotice('')}><X size={16}/></button></div>}

    <div className="sales-summary">
      <Metric label="Purchase bills" value={loading ? null : bills.length.toLocaleString('en-IN')} helper="All recorded bills" tone="lavender" />
      <Metric label="This month" value={loading ? null : money(bills.filter(bill => bill.date.slice(0, 7) === month).reduce((sum, bill) => sum + bill.total, 0))} helper="Purchased value" tone="mint" />
      <Metric label="To pay" value={loading ? null : money(bills.reduce((sum, bill) => sum + bill.outstanding, 0))} helper="Not paid at billing" tone="peach" />
    </div>

    <div className="invoice-card">
      <div className="invoice-toolbar docs-toolbar"><label className="invoice-search"><Search size={16}/><input aria-label="Search purchases" placeholder="Search bill or supplier" value={search} onChange={event => setSearch(event.target.value)}/>{search && <button aria-label="Clear search" onClick={() => setSearch('')}><X size={14}/></button>}</label>
        <label className="status-filter"><span>Status</span><select value={status} onChange={event => setStatus(event.target.value)}><option value="all">All bills</option><option value="paid">Paid</option><option value="partially paid">Partially paid</option><option value="unpaid">Unpaid</option></select><ChevronDown size={14}/></label><span className="result-count">{visible.length} shown</span></div>
      {loading ? <SkeletonTable label="Loading purchases" rows={6} columns={5} />
        : expenses.error ? <div className="sales-state sales-error"><CircleAlert size={24}/><b>Purchases could not be loaded</b><p>Check your connection and try again.</p><button className="secondary-button" onClick={refresh}>Try again</button></div>
        : visible.length === 0 ? <div className="sales-state"><div className="sales-empty-icon"><ShoppingCart size={20}/></div><b>{bills.length ? 'Nothing matches this view' : 'No purchase bills yet'}</b><p>{bills.length ? 'Try another search or status.' : 'Record the bills you receive from suppliers to keep stock and payables right.'}</p>{!bills.length && <button className="primary-button" onClick={() => setCreating(true)}><Plus size={16}/> New purchase</button>}</div>
        : <div className="invoice-table-wrap"><table className="invoice-table"><thead><tr><th>Bill</th><th>Supplier</th><th>Date</th><th>Status</th><th className="amount-cell">Total</th></tr></thead><tbody>
          {visible.map(bill => <tr key={bill.id} tabIndex={0} onClick={() => setSelected(bill)} onKeyDown={event => { if (event.key === 'Enter') setSelected(bill) }}><td><span className="invoice-number">{bill.number || '—'}</span><small>{bill.lines.length} item{bill.lines.length === 1 ? '' : 's'}</small></td><td className="customer-cell">{bill.supplierName}</td><td>{shortDate(bill.date)}</td><td><span className={statusClass(bill.status)}>{bill.status}</span></td><td className="amount-cell"><b>{money(bill.total)}</b></td></tr>)}
        </tbody></table></div>}
      <div className="invoice-card-foot"><span><span className="status-dot"/> Shared with your Billket app</span><span>Balances reflect payments made with the bill</span></div>
    </div>

    {selected && <PurchaseDetail business={business} bill={selected} onClose={() => setSelected(null)} />}
    {creating && <PurchaseBuilder business={business} onClose={() => setCreating(false)} onSaved={message => done(message)} />}
    {paying && <PaymentForm businessId={business.id} direction="out" onClose={() => setPaying(false)} onSaved={done} />}
  </section>
}

function Metric({ label, value, helper, tone }: { label: string; value: string | null; helper: string; tone: string }) {
  return <div className="sales-metric"><span className={`metric-symbol ${tone}`}><ShoppingCart size={18}/></span><div><small>{label}</small><b>{value ?? <Sk w={96} h={26} r={7} />}</b><span>{helper}</span></div></div>
}

function PurchaseDetail({ business, bill, onClose }: { business: Business; bill: PurchaseBill; onClose: () => void }) {
  const totals = purchaseTotals(bill.lines)
  const log = useSyncLog(business.id)
  const cancelled = bill.status.toLowerCase() === 'cancelled'
  const sheet: SheetDoc = {
    ...businessSheetParts(business, log.data?.records),
    fileName: `${bill.number || 'Purchase'} ${bill.supplierName}`,
    title: 'PURCHASE BILL',
    number: bill.number || 'Purchase',
    stamp: cancelled ? 'CANCELLED' : null,
    parties: [{ label: 'Supplier', name: bill.supplierName, lines: [] }],
    meta: [['Bill date', shortDate(bill.date)], ['Paid by', bill.paid > 0 ? bill.mode : 'Credit'], ['Status', bill.status]],
    columns: [
      { key: 'n', label: '#', width: '26px' }, { key: 'item', label: 'Item' }, { key: 'qty', label: 'Qty', align: 'right' },
      { key: 'rate', label: 'Cost', align: 'right' }, { key: 'gst', label: 'GST', align: 'right' }, { key: 'amount', label: 'Amount', align: 'right' },
    ],
    rows: bill.lines.map((line, index) => {
      const t = purchaseTotals([line])
      return { key: `${index}`, cells: { n: index + 1, item: <b>{line.name}</b>, qty: `${line.quantity} ${line.unit ?? ''}`.trim(), rate: money(line.price), gst: <>{line.gstRate}%<em>{money(t.tax)}</em></>, amount: <b>{money(t.total)}</b> } }
    }),
    emptyText: 'No item lines were saved with this bill.',
    totals: bill.lines.length ? [{ label: 'Items value', value: money(totals.subtotal) }, { label: 'GST', value: money(totals.tax) }] : [],
    grand: { label: 'Total', value: money(bill.total) },
    after: [{ label: 'Paid', value: money(bill.paid), tone: 'good' }, { label: 'Balance', value: money(bill.outstanding), tone: 'due' }],
    words: rupeesInWords(bill.total),
    notes: bill.notes,
  }
  return <div className="detail-backdrop" role="presentation" onMouseDown={event => { if (event.target === event.currentTarget) onClose() }}>
    <section className="invoice-detail" role="dialog" aria-modal="true" aria-label={`Purchase ${bill.number}`}>
      <header className="detail-head"><div><small>PURCHASE BILL</small><h2>{bill.number || 'Purchase'} <span className={statusClass(bill.status)}>{bill.status}</span></h2></div><div className="detail-actions"><button className="secondary-button" onClick={() => printDocument(sheet.fileName)}><Printer size={15}/> Print / PDF</button><button className="icon-button" onClick={onClose} aria-label="Close"><X size={20}/></button></div></header>
      <PrintableSheet doc={sheet} />
    </section>
  </div>
}
