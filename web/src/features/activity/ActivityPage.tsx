import { useMemo, useState } from 'react'
import { useQueryClient } from '@tanstack/react-query'
import { CheckCircle2, Clock3, History, Laptop, RefreshCw, RotateCcw, Search, Smartphone, Trash2, X } from 'lucide-react'
import { ApiError, businessQueryKey, type Business } from '../../lib/api'
import { binEntries, RECYCLE_WINDOW_MS, restoreEntry, type BinEntry } from '../../lib/recycleBin'
import { refreshSyncLog, useSyncLog, type LogEvent } from '../../lib/syncLog'
import { SkeletonList } from '../../components/Skeleton'
import '../sales/SalesPage.css'
import '../documents/DocumentsPage.css'
import './ActivityPage.css'

const money = (paise: number) => new Intl.NumberFormat('en-IN', { style: 'currency', currency: 'INR', maximumFractionDigits: 2 }).format(paise / 100)
const when = (value: string) => { const d = new Date(value); return Number.isNaN(d.getTime()) ? value : d.toLocaleString('en-IN', { day: '2-digit', month: 'short', hour: 'numeric', minute: '2-digit' }) }

const ENTITY_LABELS: Record<string, string> = {
  invoice: 'Invoice', payment: 'Payment', expense: 'Expense', purchase: 'Purchase', customer: 'Customer', supplier: 'Supplier', product: 'Product',
  staff: 'Staff', business: 'Business settings', bank_account: 'Bank account', cheque: 'Cheque', txn_quotation: 'Estimate', txn_sales_order: 'Sales order',
  txn_challan: 'Delivery challan', txn_purchase_order: 'Purchase order', txn_return: 'Return', txn_invoice_settings: 'Bill design', txn_recycle_bin: 'Recycle bin', txn_transfer: 'Transfer',
}
const entityLabel = (entity: string) => ENTITY_LABELS[entity.replace(/s$/, '')] ?? ENTITY_LABELS[entity] ?? entity.replace(/^txn_/, '').replace(/_/g, ' ')
const opLabel = (event: LogEvent) => event.op === 'delete' ? 'Deleted' : event.op === 'create' ? 'Created' : 'Updated'
const binKind: Record<string, string> = { invoice: 'Invoice', customer: 'Customer', supplier: 'Supplier', staff: 'Staff', payment: 'Payment', purchase: 'Purchase' }

export function ActivityPage({ business }: { business: Business }) {
  const client = useQueryClient()
  const log = useSyncLog(business.id)
  const [tab, setTab] = useState<'activity' | 'bin'>('activity')
  const [search, setSearch] = useState('')
  const [notice, setNotice] = useState('')
  const [now] = useState(() => Date.now())
  const events = useMemo(() => {
    const q = search.trim().toLowerCase()
    return [...(log.data?.events ?? [])].filter(event => event.entity !== 'txn_recycle_bin' && event.entity !== 'txn_app_lock')
      .filter(event => !q || `${entityLabel(event.entity)} ${event.label} ${event.op}`.toLowerCase().includes(q))
      .reverse().slice(0, 400)
  }, [log.data, search])
  const bin = useMemo(() => binEntries(log.data?.records, now), [log.data, now])
  const pending = bin.filter(entry => !entry.restoredAt).length

  return <section className="sales-page activity-page">
    <div className="sales-title-row"><div><div className="eyebrow"><span/> MANAGE</div><h1>Activity & recycle bin</h1><p>Every change shared by your phones and this browser, and anything deleted in the last 12 hours.</p></div>
      <div className="docs-actions"><button className="secondary-button" onClick={() => void log.refetch()} disabled={log.isFetching}><RefreshCw size={16} className={log.isFetching ? 'spin-icon' : ''}/> Refresh</button></div></div>
    {notice && <div className="sales-notice" role="status"><CheckCircle2 size={18}/><span>{notice}</span><button className="icon-button" aria-label="Dismiss" onClick={() => setNotice('')}><X size={16}/></button></div>}
    <div className="docs-tabs" role="tablist"><button role="tab" aria-selected={tab === 'activity'} className={tab === 'activity' ? 'active' : ''} onClick={() => setTab('activity')}><History size={15}/> Activity</button><button role="tab" aria-selected={tab === 'bin'} className={tab === 'bin' ? 'active' : ''} onClick={() => setTab('bin')}><Trash2 size={15}/> Recycle bin {pending > 0 && <span className="act-count">{pending}</span>}</button></div>

    {log.isLoading ? <SkeletonList label="Loading activity" rows={7} />
      : log.error ? <div className="state-card error-state"><h3>Couldn’t load activity</h3><p>Check your connection and try again.</p><button className="secondary-button" onClick={() => void log.refetch()}>Try again</button></div>
      : tab === 'activity' ? <div className="act-card">
        <label className="act-search"><Search size={16}/><input value={search} onChange={event => setSearch(event.target.value)} placeholder="Search by bill number, name or type" aria-label="Search activity" /></label>
        {events.length === 0 ? <p className="act-empty">No changes yet.</p> : <ol className="act-list">{events.map((event, index) => <li key={`${event.uid}-${event.timestamp}-${index}`}>
          <span className={`act-dot op-${event.op}`} />
          <div><b>{opLabel(event)} {entityLabel(event.entity).toLowerCase()}{event.label ? ` · ${event.label}` : ''}</b>
            <small>{when(event.timestamp)} · {event.device === 'web' ? <><Laptop size={12}/> Web</> : <><Smartphone size={12}/> Phone</>}</small></div>
          {event.amount != null && event.amount > 0 && ['invoice', 'payment', 'expense', 'purchase'].includes(event.entity) && <span className="act-amount">{money(event.amount)}</span>}
        </li>)}</ol>}
        <p className="act-foot">Showing the latest {events.length} changes. Each phone also keeps its own detailed audit trail.</p>
      </div>
      : <div className="act-card">{bin.length === 0 ? <div className="act-empty"><Trash2 size={22}/><b>Recycle bin is empty</b><span>Deleted bills, parties, staff, payments and purchases stay here for 12 hours.</span></div>
        : <ul className="bin-list">{bin.map(entry => <BinRow key={entry.uid} entry={entry} now={now} onRestore={async () => {
          const message = await restoreEntry(business.id, entry, log.data?.deleted ?? [])
          setNotice(`${message}. Your phones apply it on their next sync.`)
          await refreshSyncLog(client, business.id)
          for (const resource of ['invoices', 'payments', 'expenses', 'customers', 'suppliers']) void client.invalidateQueries({ queryKey: businessQueryKey(business.id, resource) })
        }} />)}</ul>}</div>}
  </section>
}

function BinRow({ entry, now, onRestore }: { entry: BinEntry; now: number; onRestore: () => Promise<void> }) {
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const left = RECYCLE_WINDOW_MS - (now - new Date(entry.deletedAt).getTime())
  const hours = Math.max(0, Math.floor(left / 3_600_000)), minutes = Math.max(0, Math.floor((left % 3_600_000) / 60_000))
  const restore = async () => { setBusy(true); setError(''); try { await onRestore() } catch (caught) { setError(caught instanceof ApiError || caught instanceof Error ? caught.message : 'Could not restore.') } finally { setBusy(false) } }
  return <li className={entry.restoredAt ? 'is-restored' : ''}>
    <span className="bin-kind">{binKind[entry.entity] ?? entry.entity}</span>
    <div><b>{entry.title}</b><small>{[entry.subtitle, `Deleted ${when(entry.deletedAt)}${entry.deletedBy ? ` by ${entry.deletedBy}` : ''}`].filter(Boolean).join(' · ')}</small>{error && <em className="bin-error">{error}</em>}</div>
    {entry.amount > 0 && <span className="act-amount">{money(entry.amount)}</span>}
    {entry.restoredAt ? <span className="bin-done"><CheckCircle2 size={14}/> {entry.restoredAs || 'Restored'}</span>
      : <><span className="bin-left"><Clock3 size={13}/> {hours}h {minutes}m left</span><button className="secondary-button" disabled={busy} onClick={() => void restore()}>{busy ? <><RefreshCw size={14} className="spin-icon"/> Restoring…</> : <><RotateCcw size={14}/> Restore</>}</button></>}
  </li>
}
