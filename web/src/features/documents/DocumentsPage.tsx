import { useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { ArrowRightLeft, CheckCircle2, ChevronDown, CircleAlert, FileText, Pencil, Plus, Printer, RefreshCw, Search, Trash2, X } from 'lucide-react'
import { api, ApiError, businessQueryKey, type Business } from '../../lib/api'
import { DOC_CONFIG, docsOf, docToDraftLines, type Doc, type DocKind } from '../../lib/documents'
import { indiaToday, pushRecord } from '../../lib/sync'
import { refreshSyncLog, useSyncLog } from '../../lib/syncLog'
import { Sk, SkeletonTable } from '../../components/Skeleton'
import { PrintableSheet, type SheetDoc } from '../../components/print/PrintSheet'
import { printDocument } from '../../components/print/printDocument'
import { businessSheetParts } from '../../components/print/sheetParts'
import { rupeesInWords } from '../../lib/amountWords'
import { NewInvoice } from '../sales/NewInvoice'
import { PurchaseBuilder } from '../purchases/PurchaseBuilder'
import { DocBuilder } from './DocBuilder'
import '../sales/SalesPage.css'
import './DocumentsPage.css'

const currency = new Intl.NumberFormat('en-IN', { style: 'currency', currency: 'INR', maximumFractionDigits: 2 })
const money = (paise = 0) => currency.format(paise / 100)
const shortDate = (value?: string | null) => { if (!value) return '—'; const d = new Date(value); return Number.isNaN(d.getTime()) ? value : d.toLocaleDateString('en-IN', { day: '2-digit', month: 'short', year: 'numeric' }) }
const statusClass = (status: string) => `invoice-status doc-status-${status.toLowerCase().replace(/\s+/g, '-')}`

export function DocumentsPage({ business, kinds, title, eyebrow, description }: { business: Business; kinds: DocKind[]; title: string; eyebrow: string; description: string }) {
  const [kind, setKind] = useState<DocKind>(kinds[0])
  const [search, setSearch] = useState('')
  const [filter, setFilter] = useState<'all' | 'open' | 'converted'>('all')
  const [selected, setSelected] = useState<Doc | null>(null)
  const [editing, setEditing] = useState<Doc | 'new' | null>(null)
  const [converting, setConverting] = useState<Doc | null>(null)
  const [notice, setNotice] = useState('')
  const client = useQueryClient()
  const log = useSyncLog(business.id)
  const invoices = useQuery({ queryKey: businessQueryKey(business.id, 'invoices'), queryFn: api.invoices, staleTime: 20_000, enabled: !!converting && DOC_CONFIG[converting.kind].convertsTo === 'invoice' })
  const config = DOC_CONFIG[kind]
  const docs = docsOf(log.data?.records, kind)
  const numbers = docsOf(log.data?.records, kind).map(doc => doc.number)
  const query = search.trim().toLowerCase()
  const visible = docs.filter(doc => (filter === 'all' || (filter === 'converted') === (doc.status === 'Converted')) && (!query || `${doc.number} ${doc.partyName}`.toLowerCase().includes(query)))
  const openDocs = docs.filter(doc => doc.status !== 'Converted' && doc.status !== 'Cancelled')

  const done = (message: string) => { setEditing(null); setConverting(null); setSelected(null); setNotice(message); void refreshSyncLog(client, business.id) }

  /** Marks the source document converted, as markQuotationConverted / convertSalesOrderToInvoice do. */
  const markConverted = async (doc: Doc, target: string, invoiceUid?: string) => {
    const changes: Record<string, unknown> = { status: 'Converted', notes: `Converted to ${DOC_CONFIG[doc.kind].convertsTo === 'purchase' ? 'Purchase' : 'Invoice'} ${target}` }
    if (doc.kind === 'challan') { changes.invoice_number = target; changes.invoice_uid = invoiceUid ?? null }
    await pushRecord(business.id, DOC_CONFIG[doc.kind].entity, doc.uid, { ...doc.raw, ...changes }, doc.kind === 'purchase_order' ? 'update' : 'upsert')
  }

  return <section className="sales-page docs-page">
    <div className="sales-title-row"><div><div className="eyebrow"><span/> {eyebrow}</div><h1>{title}</h1><p>{description}</p></div>
      <div className="docs-actions"><button className="secondary-button" onClick={() => void log.refetch()} disabled={log.isFetching}><RefreshCw size={16} className={log.isFetching ? 'spin-icon' : ''}/> Refresh</button><button className="primary-button" onClick={() => setEditing('new')} disabled={log.isLoading}><Plus size={16}/> New {config.title.toLowerCase()}</button></div></div>

    {notice && <div className="sales-notice" role="status"><CheckCircle2 size={18}/><span>{notice} Your phones receive it on their next sync.</span><button className="icon-button" aria-label="Dismiss" onClick={() => setNotice('')}><X size={16}/></button></div>}

    {kinds.length > 1 && <div className="docs-tabs" role="tablist">{kinds.map(item => <button key={item} role="tab" aria-selected={kind === item} className={kind === item ? 'active' : ''} onClick={() => { setKind(item); setFilter('all') }}>{DOC_CONFIG[item].plural}<span>{docsOf(log.data?.records, item).length}</span></button>)}</div>}

    <div className="sales-summary">
      <Metric label={config.plural} value={log.isLoading ? null : docs.length.toLocaleString('en-IN')} helper="All records" tone="lavender" />
      <Metric label="Total value" value={log.isLoading ? null : money(docs.reduce((sum, doc) => sum + doc.total, 0))} helper={config.statuses.length > 1 ? `${openDocs.length} open` : 'Including tax'} tone="mint" />
      <Metric label={config.convertsTo ? 'Converted' : 'This month'} value={log.isLoading ? null : config.convertsTo ? docs.filter(doc => doc.status === 'Converted').length.toLocaleString('en-IN') : money(docs.filter(doc => doc.date.slice(0, 7) === indiaToday().slice(0, 7)).reduce((sum, doc) => sum + doc.total, 0))} helper={config.convertsTo ? `Turned into ${config.convertsTo === 'invoice' ? 'invoices' : 'purchase bills'}` : 'Value raised'} tone="peach" />
    </div>

    <div className="invoice-card">
      <div className="invoice-toolbar docs-toolbar"><label className="invoice-search"><Search size={16}/><input aria-label={`Search ${config.plural}`} placeholder="Search number or party" value={search} onChange={event => setSearch(event.target.value)}/>{search && <button aria-label="Clear search" onClick={() => setSearch('')}><X size={14}/></button>}</label>
        {config.convertsTo && <label className="status-filter"><span>Show</span><select value={filter} onChange={event => setFilter(event.target.value as typeof filter)}><option value="all">All</option><option value="open">Open / pending</option><option value="converted">Converted</option></select><ChevronDown size={14}/></label>}
        <span className="result-count">{visible.length} shown</span></div>
      {log.isLoading ? <SkeletonTable label={`Loading ${config.plural}`} rows={6} columns={5} />
        : log.error ? <div className="sales-state sales-error"><CircleAlert size={24}/><b>Records could not be loaded</b><p>{log.error instanceof Error ? log.error.message : 'Check your connection and try again.'}</p><button className="secondary-button" onClick={() => void log.refetch()}>Try again</button></div>
        : visible.length === 0 ? <div className="sales-state"><div className="sales-empty-icon"><FileText size={20}/></div><b>{docs.length ? 'Nothing matches this view' : `No ${config.plural.toLowerCase()} yet`}</b><p>{docs.length ? 'Try another search or filter.' : `Create one here or in the Billket app — it appears on both.`}</p>{!docs.length && <button className="primary-button" onClick={() => setEditing('new')}><Plus size={16}/> New {config.title.toLowerCase()}</button>}</div>
        : <div className="invoice-table-wrap"><table className="invoice-table"><thead><tr><th>Number</th><th>{config.party === 'customer' ? 'Customer' : 'Supplier'}</th><th>Date</th><th>Status</th><th className="amount-cell">Amount</th></tr></thead><tbody>
          {visible.map(doc => <tr key={doc.uid} tabIndex={0} onClick={() => setSelected(doc)} onKeyDown={event => { if (event.key === 'Enter') setSelected(doc) }}><td><span className="invoice-number">{doc.number}</span><small>{doc.lines.length} item{doc.lines.length === 1 ? '' : 's'}{doc.isProforma ? ' · Proforma' : ''}</small></td><td className="customer-cell">{doc.partyName}</td><td>{shortDate(doc.date)}</td><td><span className={statusClass(doc.status)}>{doc.status}</span></td><td className="amount-cell"><b>{money(doc.total)}</b></td></tr>)}
        </tbody></table></div>}
      <div className="invoice-card-foot"><span><span className="status-dot"/> Shared with your Billket app</span><span>{config.title}s sync both ways</span></div>
    </div>

    {selected && <DocDetail business={business} doc={selected} onClose={() => setSelected(null)} onEdit={() => { setEditing(selected); setSelected(null) }} onConvert={() => { setConverting(selected); setSelected(null) }} onDeleted={() => done(`${DOC_CONFIG[selected.kind].title} ${selected.number} deleted.`)} />}
    {editing && <DocBuilder business={business} kind={editing === 'new' ? kind : editing.kind} existing={editing === 'new' ? undefined : editing} existingNumbers={editing === 'new' ? numbers : docsOf(log.data?.records, editing.kind).map(doc => doc.number)} onClose={() => setEditing(null)} onSaved={done} />}
    {converting && DOC_CONFIG[converting.kind].convertsTo === 'invoice' && (invoices.isLoading ? <div className="ni-backdrop"><div className="docs-wait"><span className="spinner"/> Preparing invoice…</div></div>
      : <NewInvoice business={business} invoices={invoices.data ?? []} prefill={{ source: `${DOC_CONFIG[converting.kind].title} ${converting.number}`, customerUid: converting.partyUid, customerName: converting.partyName, lines: docToDraftLines(converting), productTax: converting.kind === 'challan' }} onClose={() => setConverting(null)}
        onCreated={(number, uid) => { const source = converting; void markConverted(source, number, uid).finally(() => { void client.invalidateQueries({ queryKey: businessQueryKey(business.id, 'invoices') }); done(`Invoice ${number} created from ${DOC_CONFIG[source.kind].title.toLowerCase()} ${source.number}.`) }) }} />)}
    {converting && DOC_CONFIG[converting.kind].convertsTo === 'purchase' && <PurchaseBuilder business={business} prefill={{ source: `Purchase order ${converting.number}`, supplierUid: converting.partyUid, supplierName: converting.partyName, lines: docToDraftLines(converting) }} onClose={() => setConverting(null)}
      onSaved={(message, number) => { const source = converting; void markConverted(source, number).finally(() => { void client.invalidateQueries({ queryKey: businessQueryKey(business.id, 'expenses') }); done(message) }) }} />}
  </section>
}

function Metric({ label, value, helper, tone }: { label: string; value: string | null; helper: string; tone: string }) {
  return <div className="sales-metric"><span className={`metric-symbol ${tone}`}><FileText size={18}/></span><div><small>{label}</small><b>{value ?? <Sk w={96} h={26} r={7} />}</b><span>{helper}</span></div></div>
}

function DocDetail({ business, doc, onClose, onEdit, onConvert, onDeleted }: { business: Business; doc: Doc; onClose: () => void; onEdit: () => void; onConvert: () => void; onDeleted: () => void }) {
  const config = DOC_CONFIG[doc.kind]
  const [confirming, setConfirming] = useState(false)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const isReturn = doc.kind === 'credit_note' || doc.kind === 'debit_note'
  const converted = doc.status === 'Converted'
  const remove = async () => {
    setBusy(true); setError('')
    try { await pushRecord(business.id, config.entity, doc.uid, { ...doc.raw }, 'delete'); onDeleted() }
    catch (caught) { setError(caught instanceof ApiError ? caught.message : 'Could not delete. Check your connection and try again.'); setBusy(false) }
  }
  const log = useSyncLog(business.id)
  const challan = doc.kind === 'challan'
  const secondLabel = config.secondDate?.label ?? (isReturn ? 'Against invoice' : challan ? 'Vehicle' : '')
  const secondValue = config.secondDate ? (doc.secondDate ? shortDate(doc.secondDate) : '') : isReturn ? doc.invoiceNumber ?? '' : doc.vehicleNo ?? ''
  const sheet: SheetDoc = {
    ...businessSheetParts(business, log.data?.records),
    fileName: `${doc.number} ${doc.partyName}`,
    title: (doc.isProforma ? 'Proforma invoice' : config.title).toUpperCase(),
    number: doc.number,
    parties: [{ label: config.party === 'customer' ? 'Bill to' : 'Supplier', name: doc.partyName, lines: [doc.billingAddress, doc.phone && `Phone ${doc.phone}`, doc.gstin && `GSTIN ${doc.gstin}`] }],
    meta: [['Date', shortDate(doc.date)], ...(secondLabel && secondValue ? [[secondLabel, secondValue] as [string, string]] : []), ['Status', doc.isProforma ? 'Proforma' : doc.status]],
    extra: [doc.address && { label: 'Delivery address', value: doc.address }, doc.transport && { label: 'Transport', value: doc.transport }, doc.reason && { label: 'Reason', value: doc.reason }].filter((item): item is { label: string; value: string } => !!item),
    columns: [
      { key: 'n', label: '#', width: '26px' }, { key: 'item', label: 'Item' }, { key: 'qty', label: 'Qty', align: 'right' }, { key: 'rate', label: 'Rate', align: 'right' },
      ...(challan ? [] : [{ key: 'gst', label: 'GST', align: 'right' as const }]), { key: 'amount', label: 'Amount', align: 'right' },
    ],
    rows: doc.lines.map((line, index) => ({ key: `${index}`, cells: {
      n: index + 1, item: <><b>{line.name}</b>{line.hsn && <em>HSN {line.hsn}</em>}</>, qty: `${line.quantity} ${line.unit ?? ''}`.trim(), rate: money(line.price),
      gst: <>{line.gstRate}%<em>{money(line.tax)}</em></>, amount: <b>{money(challan ? Math.round(line.price * line.quantity) : line.taxable + line.tax)}</b>,
    } })),
    emptyText: 'No items recorded.',
    totals: challan ? [] : [
      { label: 'Taxable value', value: money(doc.taxable || doc.subtotal || doc.lines.reduce((sum, line) => sum + line.taxable, 0)) },
      ...(doc.igst > 0 ? [{ label: 'IGST', value: money(doc.igst) }] : doc.cgst > 0 ? [{ label: 'CGST', value: money(doc.cgst) }, { label: 'SGST', value: money(doc.sgst) }] : [{ label: 'GST', value: money(doc.tax) }]),
    ],
    grand: { label: challan ? 'Value of goods' : 'Total', value: money(doc.total) },
    words: rupeesInWords(doc.total),
    notes: doc.notes,
    footer: challan ? 'Goods received in good condition. Receiver’s signature: ____________________' : null,
  }
  return <div className="detail-backdrop" role="presentation" onMouseDown={event => { if (event.target === event.currentTarget && !busy) onClose() }}>
    <section className="invoice-detail" role="dialog" aria-modal="true" aria-label={`${config.title} ${doc.number}`}>
      <header className="detail-head"><div><small>{config.title.toUpperCase()}</small><h2>{doc.number}</h2></div>
        <div className="detail-actions">
          {config.convertsTo && !converted && <button className="primary-button" onClick={onConvert}><ArrowRightLeft size={16}/> Convert to {config.convertsTo === 'invoice' ? 'invoice' : 'purchase'}</button>}
          {!isReturn && !converted && <button className="secondary-button" onClick={onEdit}><Pencil size={15}/> Edit</button>}
          <button className="secondary-button" onClick={() => printDocument(sheet.fileName)}><Printer size={15}/> Print / PDF</button>
          <button className="icon-button" onClick={onClose} aria-label="Close"><X size={20}/></button>
        </div></header>
      <PrintableSheet doc={sheet} />
      <div className="detail-body">
        {!isReturn && !converted && <div className="doc-danger">{confirming ? <><span>Delete {doc.number} from every device?</span><button className="secondary-button" onClick={() => setConfirming(false)} disabled={busy}>Keep</button><button className="primary-button fd-danger" onClick={() => void remove()} disabled={busy}>{busy ? <><span className="spinner"/> Deleting…</> : 'Delete'}</button></> : <button className="doc-delete" onClick={() => setConfirming(true)}><Trash2 size={15}/> Delete {config.short.toLowerCase()}</button>}</div>}
        {error && <p className="ni-error" role="alert">{error}</p>}
      </div>
    </section>
  </div>
}
