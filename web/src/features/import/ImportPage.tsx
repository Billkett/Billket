import { useRef, useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { CheckCircle2, Cloud, DatabaseBackup, Download, Smartphone, FileSpreadsheet, Loader2, RotateCcw, Upload, X } from 'lucide-react'
import { api, ApiError, businessQueryKey, type Business } from '../../lib/api'
import { autoMapColumns, buildImportChanges, fieldsOf, IMPORT_ENTITIES, parseCsvText, type ImportEntity } from '../../lib/csvImport'
import { newUid, pushBusinessChanges } from '../../lib/sync'
import { refreshSyncLog, syncLogKey, useSyncLog, type LogRecord } from '../../lib/syncLog'
import { entityLabel, planRestore, readBackupFile, restoreChanges, type RestorePlan } from '../../lib/backupRestore'
import '../sales/SalesPage.css'
import '../documents/DocumentsPage.css'
import { TransferOverlay } from '../../components/TransferOverlay'
import './ImportPage.css'

const FIELD_LABELS: Record<string, string> = { name: 'Name', sale_price: 'Sale price', purchase_price: 'Purchase price', stock: 'Opening stock', hsn: 'HSN / SAC', gst_rate: 'GST %', unit: 'Unit', phone: 'Phone', gstin: 'GSTIN', address: 'Address', state: 'State', opening_balance: 'Opening balance', credit_limit: 'Credit limit', type: 'Party type', amount: 'Amount' }

function save(name: string, content: string, type: string) {
  const url = URL.createObjectURL(new Blob([content], { type }))
  const link = Object.assign(document.createElement('a'), { href: url, download: name })
  document.body.append(link); link.click(); link.remove(); URL.revokeObjectURL(url)
}

export function ImportPage({ business }: { business: Business }) {
  const client = useQueryClient()
  const key = (resource: string) => businessQueryKey(business.id, resource)
  const products = useQuery({ queryKey: key('products'), queryFn: api.products, staleTime: 30_000 })
  const customers = useQuery({ queryKey: key('customers'), queryFn: api.customers, staleTime: 30_000 })
  const suppliers = useQuery({ queryKey: key('suppliers'), queryFn: api.suppliers, staleTime: 30_000 })
  const log = useSyncLog(business.id)
  const [entity, setEntity] = useState<ImportEntity>('products')
  const [file, setFile] = useState('')
  const [rows, setRows] = useState<string[][]>([])
  const [mapping, setMapping] = useState<Record<string, number>>({})
  const [progress, setProgress] = useState<{ done: number; total: number } | null>(null)
  const [result, setResult] = useState('')
  const [error, setError] = useState('')
  const [backingUp, setBackingUp] = useState(false)
  const [fetchingBackup, setFetchingBackup] = useState('')
  const [restorePlan, setRestorePlan] = useState<RestorePlan | null>(null)
  const [restoring, setRestoring] = useState<{ done: number; total: number } | null>(null)
  const restoreInput = useRef<HTMLInputElement>(null)
  const cloud = useQuery({ queryKey: key('cloud-backups'), queryFn: api.cloudBackups, staleTime: 60_000, retry: 1 })
  const input = useRef<HTMLInputElement>(null)
  const headers = rows[0] ?? []
  const data = rows.slice(1)
  const ready = !products.isLoading && !customers.isLoading && !suppliers.isLoading

  const reset = (next: ImportEntity) => { setEntity(next); setRows([]); setFile(''); setMapping({}); setResult(''); setError('') }
  const load = async (picked?: File) => {
    if (!picked) return
    setResult(''); setError('')
    if (picked.size > 5 * 1024 * 1024) { setError('That file is over 5 MB. Split it into smaller sheets.'); return }
    const parsed = parseCsvText(await picked.text())
    if (parsed.length < 2) { setError('The file needs a header row and at least one data row. Save your sheet as CSV (File → Save as → CSV).'); return }
    setFile(picked.name); setRows(parsed); setMapping(autoMapColumns(parsed[0], entity))
  }
  const runImport = async () => {
    if (mapping.name === undefined) { setError('Choose which column holds the name.'); return }
    const { changes, skipped } = buildImportChanges(business.id, entity, data, mapping, { products: products.data ?? [], customers: customers.data ?? [], suppliers: suppliers.data ?? [] }, newUid)
    setError(''); setProgress({ done: 0, total: changes.length })
    let done = 0, failed = 0, firstError = ''
    for (const change of changes) {
      try { await pushBusinessChanges([change]) } catch (caught) { failed++; firstError ||= caught instanceof ApiError ? caught.message : 'Network error' }
      done++
      if (done % 5 === 0 || done === changes.length) setProgress({ done, total: changes.length })
    }
    setProgress(null)
    const label = IMPORT_ENTITIES.find(item => item.id === entity)!.label.toLowerCase()
    setResult(`${done - failed} ${label} imported${skipped ? `, ${skipped} rows without a name skipped` : ''}${failed ? `, ${failed} failed (${firstError})` : ''}. Your phones pick them up on their next sync.`)
    setRows([]); setFile('')
    for (const resource of ['products', 'customers', 'suppliers']) void client.invalidateQueries({ queryKey: key(resource) })
  }
  const backup = async () => {
    setBackingUp(true); setError('')
    try {
      const [invoices, payments, expenses] = await Promise.all([api.invoices(), api.payments(), api.expenses()])
      const snapshot = { app: 'Billket', kind: 'web-backup', version: 1, exportedAt: new Date().toISOString(), business, customers: customers.data ?? [], suppliers: suppliers.data ?? [], products: products.data ?? [], invoices, payments, expenses, records: log.data?.records ?? [] }
      save(`billket_backup_${business.name.replace(/[^a-zA-Z0-9_-]/g, '_')}_${new Date().toISOString().slice(0, 10)}.json`, JSON.stringify(snapshot, null, 2), 'application/json')
    } catch (caught) { setError(caught instanceof ApiError ? caught.message : 'Could not create the backup. Try again.') }
    finally { setBackingUp(false) }
  }

  const chooseRestore = async (picked?: File) => {
    if (!picked) return
    setError(''); setResult('')
    try {
      await refreshSyncLog(client, business.id)
      const fresh = client.getQueryData<{ records: LogRecord[]; deleted: LogRecord[] }>(syncLogKey(business.id))
      const backupFile = readBackupFile(await picked.text(), business.id)
      setRestorePlan(planRestore(backupFile, fresh?.records ?? log.data?.records ?? [], fresh?.deleted ?? log.data?.deleted ?? []))
    } catch (caught) { setError(caught instanceof Error ? caught.message : 'Could not read that file.') }
  }
  const runRestore = async () => {
    if (!restorePlan) return
    const changes = restoreChanges(business.id, restorePlan, new Date().toISOString())
    setRestoring({ done: 0, total: changes.length }); setError('')
    try {
      for (let index = 0; index < changes.length; index += 1) { await pushBusinessChanges([changes[index]]); setRestoring({ done: index + 1, total: changes.length }) }
      setResult(`Restored ${changes.length} record${changes.length === 1 ? '' : 's'} from the backup of ${new Date(restorePlan.file.exportedAt).toLocaleDateString('en-IN')}. Every device picks them up on its next sync.`)
      setRestorePlan(null)
      void client.invalidateQueries({ queryKey: [business.id] }); void refreshSyncLog(client, business.id)
    } catch (caught) { setError(caught instanceof ApiError ? `${caught.message} Records sent before this were restored; choose the file again to finish.` : 'Restore stopped. Choose the file again to finish.') }
    finally { setRestoring(null) }
  }

  // Cloud backups are copies of a phone's own database file; everything in them is already shared through the server.
  const downloadCloud = async (id: string) => {
    setFetchingBackup(id); setError('')
    try {
      const backup = await api.downloadCloudBackup(id)
      if (!backup.base64Data) throw new ApiError('That backup is empty or damaged.', 422)
      const bytes = Uint8Array.from(atob(backup.base64Data), char => char.charCodeAt(0))
      const url = URL.createObjectURL(new Blob([bytes], { type: 'application/octet-stream' }))
      const link = Object.assign(document.createElement('a'), { href: url, download: backup.filename || `billket_backup_${id}.enc` })
      document.body.append(link); link.click(); link.remove(); URL.revokeObjectURL(url)
    } catch (caught) { setError(caught instanceof ApiError ? caught.message : 'Could not download that backup. Try again.') }
    finally { setFetchingBackup('') }
  }
  const meta = IMPORT_ENTITIES.find(item => item.id === entity)!
  return <section className="sales-page import-page">
    <div className="sales-title-row"><div><div className="eyebrow"><span/> MANAGE</div><h1>Import & backup</h1><p>Bring in products and parties from a spreadsheet, or download a copy of everything in <b>{business.name}</b>.</p></div></div>
    {result && <div className="sales-notice" role="status"><CheckCircle2 size={18}/><span>{result}</span><button className="icon-button" aria-label="Dismiss" onClick={() => setResult('')}><X size={16}/></button></div>}
    {error && <div className="fd-callout is-warn imp-error" role="alert">{error}</div>}
    {progress && <TransferOverlay title={`Importing ${progress.total === 1 ? 'a record' : 'records'} into Billket`} done={progress.done} total={progress.total} />}
    {restoring && <TransferOverlay title="Restoring your backup" detail={`${restoring.done.toLocaleString('en-IN')} of ${restoring.total.toLocaleString('en-IN')} records put back`} done={restoring.done} total={restoring.total} />}

    <div className="imp-grid">
      <section className="imp-card">
        <header><span><FileSpreadsheet size={18}/></span><div><h2>Import from CSV</h2><p>Same columns as the app’s import. Rows matching an existing name are updated, not duplicated.</p></div></header>
        <div className="docs-tabs" role="tablist">{IMPORT_ENTITIES.map(item => <button key={item.id} role="tab" aria-selected={entity === item.id} className={entity === item.id ? 'active' : ''} onClick={() => reset(item.id)} disabled={!!progress}>{item.label}</button>)}</div>
        <p className="imp-hint">{meta.hint}. <button className="text-button" onClick={() => save(`billket_${entity}_template.csv`, meta.template, 'text/csv')}><Download size={13}/> Download template</button></p>
        {!rows.length ? <label className="imp-drop" onDragOver={event => event.preventDefault()} onDrop={event => { event.preventDefault(); void load(event.dataTransfer.files[0]) }}>
          <Upload size={22}/><b>Drop a CSV file here or click to choose</b><span>From Excel or Google Sheets: File → Download / Save as → CSV</span>
          <input ref={input} type="file" accept=".csv,text/csv,.txt" onChange={event => { void load(event.target.files?.[0]); event.target.value = '' }} />
        </label> : <>
          <div className="imp-file"><FileSpreadsheet size={16}/><b>{file}</b><span>{data.length} rows</span><button className="text-button" disabled={!!progress} onClick={() => { setRows([]); setFile('') }}>Choose another</button></div>
          <div className="imp-map">{fieldsOf(entity).map(field => <label key={field}><span>{FIELD_LABELS[field]}{field === 'name' && <em> *</em>}</span>
            <select value={mapping[field] ?? ''} onChange={event => setMapping(current => { const next = { ...current }; if (event.target.value === '') delete next[field]; else next[field] = Number(event.target.value); return next })}><option value="">— Not in file —</option>{headers.map((header, index) => <option key={index} value={index}>{header || `Column ${index + 1}`}</option>)}</select></label>)}</div>
          <div className="imp-preview"><table><thead><tr>{fieldsOf(entity).filter(field => mapping[field] !== undefined).map(field => <th key={field}>{FIELD_LABELS[field]}</th>)}</tr></thead>
            <tbody>{data.slice(0, 5).map((row, index) => <tr key={index}>{fieldsOf(entity).filter(field => mapping[field] !== undefined).map(field => <td key={field}>{row[mapping[field]] || '—'}</td>)}</tr>)}</tbody></table>
            {data.length > 5 && <p>…and {data.length - 5} more rows</p>}</div>
          <div className="imp-actions">{progress ? <div className="imp-progress"><div style={{ width: `${progress.total ? (progress.done / progress.total) * 100 : 0}%` }} /><span>Importing {progress.done} of {progress.total}…</span></div> : <span>{data.length} rows ready</span>}
            <button className="primary-button" disabled={!!progress || !ready || mapping.name === undefined} onClick={() => void runImport()}>{progress ? <><Loader2 size={16} className="spin-icon"/> Importing…</> : <><Upload size={16}/> Import {data.length} {meta.label.toLowerCase()}</>}</button></div>
        </>}
      </section>

      <section className="imp-card">
        <header><span><DatabaseBackup size={18}/></span><div><h2>Backup</h2><p>Download every bill, payment, expense, party, product and document as one file.</p></div></header>
        <ul className="imp-list"><li>Your data is already kept safe on the Billket server and on each phone.</li><li>This file is your own copy — keep it somewhere safe.</li></ul>
        <button className="secondary-button imp-backup" disabled={backingUp || !ready || log.isLoading} onClick={() => void backup()}>{backingUp ? <><Loader2 size={16} className="spin-icon"/> Preparing…</> : <><Download size={16}/> Download backup</>}</button>
        <div className="imp-restore"><h3><RotateCcw size={16}/> Restore from a backup file</h3>
          <p>Brings back anything in a downloaded backup that is no longer in your business. Records that are already here are not changed, and nothing is deleted.</p>
          {!restorePlan ? <><button className="secondary-button" disabled={!ready || log.isLoading} onClick={() => restoreInput.current?.click()}><Upload size={15}/> Choose backup file</button>
            <input ref={restoreInput} type="file" accept=".json,application/json" hidden onChange={event => { void chooseRestore(event.target.files?.[0]); event.target.value = '' }} /></>
          : <div className="imp-restore-plan">
            <b>Backup from {new Date(restorePlan.file.exportedAt).toLocaleString('en-IN', { day: '2-digit', month: 'short', year: 'numeric', hour: 'numeric', minute: '2-digit' })}</b>
            {restorePlan.missing.length ? <ul>{Object.entries(restorePlan.byEntity).map(([name, count]) => <li key={name}><span>{entityLabel(name)}</span><b>{count}</b></li>)}</ul> : <p>Everything in this backup is already in your business. Nothing to restore.</p>}
            <small>{restorePlan.present} already here{restorePlan.deleted ? ` · ${restorePlan.deleted} deleted since (use the recycle bin to bring those back)` : ''}</small>
            {restoring ? <div className="imp-progress"><div style={{ width: `${(restoring.done / Math.max(1, restoring.total)) * 100}%` }} /><span>Restoring {restoring.done} of {restoring.total}…</span></div>
              : <div className="imp-restore-actions"><button className="text-button" onClick={() => setRestorePlan(null)}>Cancel</button>{restorePlan.missing.length > 0 && <button className="primary-button" onClick={() => void runRestore()}><RotateCcw size={15}/> Restore {restorePlan.missing.length} record{restorePlan.missing.length === 1 ? '' : 's'}</button>}</div>}
          </div>}
        </div>
        <div className="imp-cloud"><h3><Cloud size={16}/> Cloud backups from your phones</h3>
          {cloud.isLoading ? <div className="imp-cloud-empty"><Loader2 size={16} className="spin-icon"/> Loading backups…</div>
            : cloud.error ? <div className="imp-cloud-empty">Cloud backups could not be loaded. <button className="text-button" onClick={() => void cloud.refetch()}>Try again</button></div>
            : !cloud.data?.length ? <div className="imp-cloud-empty">No cloud backups yet. Phones that turn on cloud backup upload a copy here.</div>
            : <ul>{cloud.data.slice(0, 8).map(item => <li key={item.id}><Smartphone size={16}/><div><b>{new Date(item.createdAt).toLocaleString('en-IN', { day: '2-digit', month: 'short', year: 'numeric', hour: 'numeric', minute: '2-digit' })}</b><span>{[item.deviceName, item.sizeFormatted, item.notes].filter(Boolean).join(' · ')}</span></div>
                <button className="secondary-button" disabled={!!fetchingBackup} onClick={() => void downloadCloud(item.id)} aria-label={`Download backup from ${item.createdAt}`}>{fetchingBackup === item.id ? <Loader2 size={15} className="spin-icon"/> : <Download size={15}/>}</button></li>)}</ul>}
          <p>These are copies of a phone’s own database, kept for safety. Everything in them is already shared with this workspace through the server.</p></div>
      </section>
    </div>
  </section>
}
