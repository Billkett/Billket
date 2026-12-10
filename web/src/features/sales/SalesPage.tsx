import { useEffect, useMemo, useState } from 'react'
import { keepPreviousData, useInfiniteQuery, useQuery, useQueryClient } from '@tanstack/react-query'
import { ArrowDownLeft, ArrowDownToLine, ArrowUpRight, Ban, CalendarDays, CheckCircle2, ChevronDown, CircleAlert, Pencil, Plus, Printer, RefreshCw, Search, X } from 'lucide-react'
import { api, businessQueryKey, type Business, type Invoice } from '../../lib/api'
import { NewInvoice } from './NewInvoice'
import { billProfile, designFromLog, readLogo } from '../../lib/billDesign'
import { useSettingsLog, useSyncLog } from '../../lib/syncLog'
import { invoiceLines } from '../../lib/compliance'
import { PrintableSheet } from '../../components/print/PrintSheet'
import { invoiceSheet } from '../../components/print/invoiceSheet'
import { printDocument } from '../../components/print/printDocument'
import { pullBusinessChanges, pushRecord, refUid } from '../../lib/sync'
import { ApiError } from '../../lib/api'
import { PaymentForm } from '../payments/PaymentForm'
import { Sk, SkeletonTable } from '../../components/Skeleton'
import './SalesPage.css'
import '../documents/DocumentsPage.css'

const currency = new Intl.NumberFormat('en-IN', { style: 'currency', currency: 'INR', maximumFractionDigits: 2 })
const money = (paise = 0) => currency.format(paise / 100)
const date = (value?: string | null) => value ? new Intl.DateTimeFormat('en-IN', { day: '2-digit', month: 'short', year: 'numeric' }).format(new Date(value)) : '—'
const EMPTY_INVOICES: Invoice[] = []
const NO_TOTALS = { count: 0, totalValue: 0, outstanding: 0 }

export function SalesPage({ business, businessId, businessName }: { business: Business; businessId: string; businessName: string }) {
  const [creating, setCreating] = useState(false)
  const [notice, setNotice] = useState('')
  const [search, setSearch] = useState('')
  const [status, setStatus] = useState('all')
  const [selectedId, setSelectedId] = useState<string | null>(null)
  const [paying, setPaying] = useState<Invoice | null>(null)
  const [editing, setEditing] = useState<Invoice | null>(null)
  const queryClient = useQueryClient()
  const queryKey = useMemo(() => businessQueryKey(businessId, 'invoices'), [businessId])
  // 50 bills at a time, searched and totalled on the server (backend/src/services/listRoutes.ts).
  const [query, setQuery] = useState('')
  useEffect(() => { const timer = window.setTimeout(() => setQuery(search.trim()), 300); return () => window.clearTimeout(timer) }, [search])
  const invoices = useInfiniteQuery({
    queryKey: [...queryKey, 'page', query, status],
    queryFn: ({ pageParam }) => api.invoicePage({ offset: pageParam, q: query, status }),
    initialPageParam: 0,
    getNextPageParam: last => last.nextOffset ?? undefined,
    enabled: !!businessId, staleTime: 20_000, placeholderData: keepPreviousData,
  })
  const numbers = useQuery({ queryKey: businessQueryKey(businessId, 'invoice-numbers'), queryFn: api.invoiceNumbers, enabled: creating || !!editing, staleTime: 0 })

  useEffect(() => {
    let active = true
    const pull = async () => {
      try {
        await pullBusinessChanges(businessId, page => {
          if (active && page.changes.some(change => ['invoice', 'invoices'].includes(change.entity.toLowerCase()))) {
            void queryClient.invalidateQueries({ queryKey })
          }
          if (active && page.changes.some(change => ['payment', 'payments'].includes(change.entity.toLowerCase()))) {
            void queryClient.invalidateQueries({ queryKey })
          }
        })
      } catch { /* Keep the current read view usable; the next polling pass retries. */ }
    }
    void pull()
    const timer = window.setInterval(() => { void pull() }, 45_000)
    return () => { active = false; window.clearInterval(timer) }
  }, [businessId, queryClient, queryKey])

  // The server folds later receipts into each bill's paid amount and status, as the app shows them.
  const pages = invoices.data?.pages
  const rows = useMemo(() => pages?.flatMap(page => page.items) ?? EMPTY_INVOICES, [pages])
  const saved = useMemo(() => Object.assign({}, ...(pages ?? []).map(page => page.saved)) as Record<string, { amountPaid: number; status: string }>, [pages])
  const selected = rows.find(invoice => invoice.id === selectedId) ?? null
  const filtered = rows
  const matching = pages?.[0]?.total ?? 0
  const metrics = pages?.[0]?.summary ?? NO_TOTALS
  const anyInvoices = metrics.count > 0
  const totalValue = metrics.totalValue
  const outstanding = metrics.outstanding

  return <section className="sales-page">
    <div className="sales-title-row"><div><div className="eyebrow"><span/> SALES WORKSPACE</div><h1>Sales & invoices</h1><p>Create GST invoices and collect payments for <b>{businessName}</b>. Every bill is shared with your Billket app.</p></div><button className="secondary-button" onClick={() => void invoices.refetch()} disabled={invoices.isFetching}><RefreshCw size={16} className={invoices.isFetching ? 'spin-icon' : ''}/> Refresh</button></div>
    {notice && <div className="sales-notice" role="status"><CheckCircle2 size={18}/><span>{notice}</span><button className="icon-button" aria-label="Dismiss" onClick={() => setNotice('')}><X size={16}/></button></div>}
    <div className="sales-summary"><div className="sales-metric"><span className="metric-symbol lavender"><ArrowUpRight size={18}/></span><div><small>Invoices</small><b>{invoices.isLoading ? <Sk w={64} h={26} r={7} /> : metrics.count.toLocaleString('en-IN')}</b><span>All recorded invoices</span></div></div><div className="sales-metric"><span className="metric-symbol mint"><ArrowDownToLine size={18}/></span><div><small>Invoice value</small><b>{invoices.isLoading ? <Sk w={120} h={26} r={7} /> : money(totalValue)}</b><span>Current business records</span></div></div><div className="sales-metric"><span className="metric-symbol peach"><CalendarDays size={18}/></span><div><small>Amount outstanding</small><b>{invoices.isLoading ? <Sk w={110} h={26} r={7} /> : money(outstanding)}</b><span>Still to be received</span></div></div></div>
    <div className="invoice-card"><div className="invoice-card-head"><div><h2>Invoices</h2><p>Shared with your Billket mobile app</p></div><button className="primary-button" onClick={() => setCreating(true)} disabled={invoices.isLoading || !!invoices.error}><Plus size={16}/> New invoice</button></div>
      <div className="invoice-toolbar"><label className="invoice-search"><Search size={16}/><input aria-label="Search invoices" placeholder="Search invoice or customer" value={search} onChange={e => setSearch(e.target.value)}/>{search && <button aria-label="Clear search" onClick={() => setSearch('')}><X size={14}/></button>}</label><label className="status-filter"><span>Status</span><select aria-label="Filter by status" value={status} onChange={e => setStatus(e.target.value)}><option value="all">All invoices</option><option value="paid">Paid</option><option value="partially paid">Partially paid</option><option value="unpaid">Unpaid</option><option value="cancelled">Cancelled</option></select><ChevronDown size={14}/></label><span className="result-count">{matching.toLocaleString('en-IN')} {matching === 1 ? 'invoice' : 'invoices'}</span></div>
      {invoices.isLoading ? <SkeletonTable label="Loading invoices" rows={6} columns={5} /> : invoices.error ? <div className="sales-state sales-error"><CircleAlert size={24}/><b>Invoices could not be loaded</b><p>{invoices.error instanceof Error ? invoices.error.message : 'Check your connection and try again.'}</p><button className="secondary-button" onClick={() => void invoices.refetch()}>Try again</button></div> : filtered.length === 0 ? <div className="sales-state"><div className="sales-empty-icon"><Search size={20}/></div><b>{anyInvoices ? 'No invoices match these filters' : 'No invoices yet'}</b><p>{anyInvoices ? 'Try another search or status.' : 'Invoices created in Billket will appear here after they sync.'}</p>{anyInvoices && <button className="text-button" onClick={() => { setSearch(''); setStatus('all') }}>Clear filters</button>}</div> : <div className="invoice-table-wrap"><table className="invoice-table"><thead><tr><th>INVOICE</th><th>CUSTOMER</th><th>DATE</th><th>STATUS</th><th className="amount-cell">TOTAL</th><th/></tr></thead><tbody>{filtered.map(invoice => <tr key={invoice.id} onClick={() => setSelectedId(invoice.id)} tabIndex={0} onKeyDown={e => { if (e.key === 'Enter') setSelectedId(invoice.id) }}><td><b className="invoice-number">{invoice.number}</b><small>{invoice.items?.length ?? 0} {(invoice.items?.length ?? 0) === 1 ? 'item' : 'items'}</small></td><td><span className="customer-cell">{invoice.customerName || 'Walk-in Customer'}</span></td><td>{date(invoice.date)}</td><td><span className={`invoice-status ${statusClass(invoice.status)}`}>{invoice.status || 'Finalized'}</span></td><td className="amount-cell"><b>{money(invoice.total)}</b></td><td><ArrowUpRight size={16} className="row-open"/></td></tr>)}</tbody></table>
        {invoices.hasNextPage && <div className="list-more"><span>Showing {rows.length.toLocaleString('en-IN')} of {matching.toLocaleString('en-IN')}</span><button className="secondary-button" onClick={() => void invoices.fetchNextPage()} disabled={invoices.isFetchingNextPage}>{invoices.isFetchingNextPage ? <><RefreshCw size={15} className="spin-icon"/> Loading…</> : 'Load more'}</button></div>}</div>}
      <div className="invoice-card-foot"><span><span className="status-dot"/> Connected to the shared business account</span><span>Showing live API records</span></div>
    </div>
    {creating && numbers.data && <NewInvoice business={business} invoices={numbers.data} onClose={() => setCreating(false)} onCreated={number => { setCreating(false); setNotice(`Invoice ${number} saved. Your phones add it, with its stock and payment, on their next sync.`); void queryClient.invalidateQueries({ queryKey: businessQueryKey(businessId, 'invoices') }) }} />}
    {selected && <InvoiceDetail invoice={selected} business={business} onClose={() => setSelectedId(null)} onPay={() => setPaying(selected)} onEdit={() => { setEditing(saved[selected.id] ? { ...selected, ...saved[selected.id] } : selected); setSelectedId(null) }} onCancelled={number => { setSelectedId(null); setNotice(`Invoice ${number} cancelled. Your phones put its stock back and reverse its entries on their next sync.`); void queryClient.invalidateQueries({ queryKey }) }} />}
    {editing && numbers.data && <NewInvoice business={business} invoices={numbers.data} editing={editing} onClose={() => setEditing(null)} onCreated={number => { setEditing(null); setNotice(`Invoice ${number} updated. Your phones redo its stock and entries on their next sync.`); void queryClient.invalidateQueries({ queryKey }) }} />}
    {paying && <PaymentForm businessId={businessId} direction="in" initialInvoiceId={paying.id} initialPartyId={paying.customerId ?? undefined} onClose={() => setPaying(null)} onSaved={message => { setPaying(null); setNotice(`${message} Your phones apply it on their next sync.`); void queryClient.invalidateQueries({ queryKey: businessQueryKey(businessId, 'payments') }); void queryClient.invalidateQueries({ queryKey }) }} />}
  </section>
}

function statusClass(status: string) { const s = (status || '').toLowerCase(); return s === 'paid' ? 'status-paid' : s === 'cancelled' ? 'status-cancelled' : s === 'unpaid' ? 'status-draft' : s === 'partially paid' ? 'status-partial' : 'status-finalized' }

function InvoiceDetail({ invoice, business, onClose, onPay, onEdit, onCancelled }: { invoice: Invoice; business: Business; onClose: () => void; onPay: () => void; onEdit: () => void; onCancelled: (number: string) => void }) {
  const [cancelling, setCancelling] = useState(false)
  const [reason, setReason] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const cancelled = invoice.status?.toLowerCase() === 'cancelled'
  const balance = Math.max(0, invoice.total - (invoice.amountPaid ?? 0))
  // Bill design and business profile come from the small settings list; the whole change log is read
  // only for an old bill whose lines the server copy lacks.
  const settings = useSettingsLog(business.id)
  const log = useSyncLog(business.id, !invoice.items?.length)
  const lines = invoiceLines(invoice, log.data?.records)
  const design = designFromLog(settings.data?.records)
  const profile = billProfile(settings.data?.records)
  const [logo] = useState(() => readLogo(business.id))
  const customers = useQuery({ queryKey: businessQueryKey(business.id, 'customers'), queryFn: api.customers, staleTime: 30_000 })
  const sheet = invoiceSheet({ invoice, business, design, profile, logo, lines,
    party: customers.data?.find(item => item.id === invoice.customerId) ?? customers.data?.find(item => item.name === invoice.customerName) })
  // Same record the app's cancelInvoice queues: each phone restores stock and reverses the bill's entries.
  const cancel = async () => {
    setBusy(true); setError('')
    const note = reason.trim() ? `[CANCELLED: ${reason.trim()}]` : '[CANCELLED]'
    try {
      await pushRecord(business.id, 'invoice', refUid(business.id, invoice), { number: invoice.number, status: 'Cancelled', notes: invoice.notes ? `${invoice.notes}\n${note}` : note, amount_paid: 0, amountPaid: 0 }, 'update')
      onCancelled(invoice.number)
    } catch (caught) { setError(caught instanceof ApiError ? caught.message : 'The invoice could not be cancelled. Check your connection and try again.'); setBusy(false) }
  }
  return <div className="detail-backdrop" role="presentation" onMouseDown={e => { if (e.target === e.currentTarget && !busy) onClose() }}><section className="invoice-detail" role="dialog" aria-modal="true" aria-label={`Invoice ${invoice.number}`}>
    <header className="detail-head"><div><small>{business.gstin ? 'TAX INVOICE' : 'BILL OF SUPPLY'}</small><h2>{invoice.number} <span className={`invoice-status ${statusClass(invoice.status)}`}>{invoice.status || 'Finalized'}</span></h2></div><div className="detail-actions">
      {!cancelled && balance > 0 && <button className="primary-button" onClick={onPay}><ArrowDownLeft size={16}/> Receive payment</button>}
      {!cancelled && !invoice.irn && <button className="secondary-button" onClick={onEdit} title="Change items, customer or amounts"><Pencil size={15}/> Edit</button>}
      <button className="secondary-button" onClick={() => printDocument(sheet.fileName)}><Printer size={15}/> Print / PDF</button>
      <button className="icon-button" aria-label="Close invoice detail" onClick={onClose}><X size={18}/></button></div></header>
    <PrintableSheet doc={sheet} />
    <div className="detail-body">
      {!cancelled && <div className="doc-danger">{cancelling ? <><input className="doc-reason" value={reason} onChange={event => setReason(event.target.value)} placeholder="Reason, e.g. duplicate bill" aria-label="Cancellation reason" autoFocus /><button className="secondary-button" onClick={() => setCancelling(false)} disabled={busy}>Keep invoice</button><button className="primary-button fd-danger" onClick={() => void cancel()} disabled={busy}>{busy ? <><span className="spinner"/> Cancelling…</> : 'Confirm cancellation'}</button></> : <button className="doc-delete" onClick={() => setCancelling(true)}><Ban size={15}/> Cancel invoice</button>}</div>}
      {error && <p className="ni-error" role="alert">{error}</p>}
    </div></section></div>
}
