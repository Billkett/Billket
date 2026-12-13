import { useEffect, useMemo, useRef, useState, type FormEvent } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Building2, CircleAlert, Mail, MapPin, Phone, Plus, RefreshCw, Search, ShieldCheck, Store, UserRound, X } from 'lucide-react'
import { api, businessQueryKey, type Party } from '../../lib/api'
import { contentKey, pullBusinessChanges, pushBusinessChanges, refUid } from '../../lib/sync'
import { inactiveUids, useBusinessLedger } from '../../lib/ledgerData'
import { partyStatement } from '../../lib/reports'
import { refreshSyncLog } from '../../lib/syncLog'
import { putInBin } from '../../lib/recycleBin'
import { filterParties, toPaise } from './partyView'
import { Sk, SkeletonList } from '../../components/Skeleton'
import './PartiesPage.css'

type PartyKind = 'customers' | 'suppliers'
const empty: Party[] = []
const formatMoney = (paise = 0) => new Intl.NumberFormat('en-IN', { style: 'currency', currency: 'INR', maximumFractionDigits: 2 }).format(paise / 100)

export function PartiesPage({ businessId, businessName }: { businessId: string; businessName: string }) {
  const [kind, setKind] = useState<PartyKind>(() => new URLSearchParams(window.location.search).get('tab') === 'suppliers' ? 'suppliers' : 'customers')
  const [search, setSearch] = useState('')
  const [selected, setSelected] = useState<Party | null>(null)
  const [formOpen, setFormOpen] = useState(false)
  const [editing, setEditing] = useState<Party | null>(null)
  const [notice, setNotice] = useState('')
  const queryClient = useQueryClient()
  const customersKey = useMemo(() => businessQueryKey(businessId, 'customers'), [businessId])
  const suppliersKey = useMemo(() => businessQueryKey(businessId, 'suppliers'), [businessId])
  const customers = useQuery({ queryKey: customersKey, queryFn: api.customers, enabled: !!businessId, staleTime: 30_000 })
  const suppliers = useQuery({ queryKey: suppliersKey, queryFn: api.suppliers, enabled: !!businessId, staleTime: 30_000 })
  const ledger = useBusinessLedger(businessId)
  const query = kind === 'customers' ? customers : suppliers
  // Deleted parties stay on record (old bills still need them) but are hidden, as in the app.
  const removed = useMemo(() => inactiveUids(ledger.data.records, 'customer', 'customers', 'supplier', 'suppliers'), [ledger.data.records])
  const parties = useMemo(() => (query.data ?? empty).filter(party => !party.inactive && !removed.has(refUid(businessId, party))), [query.data, removed, businessId])
  const balances = useMemo(() => {
    const map = new Map<string, number>()
    if (ledger.loading) return map
    for (const party of parties) map.set(party.id, partyStatement({ party, type: kind === 'customers' ? 'customer' : 'supplier', ...ledger.data, partyUid: refUid(businessId, party) }).closing)
    return map
  }, [parties, ledger.loading, ledger.data, kind, businessId])
  const visible = useMemo(() => filterParties(parties, search), [parties, search])

  // Pull the same business change log as Flutter; invalidate only the party list that changed.
  usePartySync(businessId, queryClient, customersKey, suppliersKey)

  async function addParty(values: PartyDraft, requestId: string, existing?: Party) {
    const uid = existing?.syncUid || existing?.id || `web-${requestId}`
    const payload: Record<string, unknown> = {
      uid,
      name: values.name.trim(),
      phone: optional(values.phone, !!existing),
      whatsapp: optional(values.phone, !!existing),
      email: optional(values.email, !!existing),
      gstin: optional(values.gstin, !!existing)?.toUpperCase(),
      pan: optional(values.pan, !!existing)?.toUpperCase(),
      state: optional(values.state, !!existing),
      city: optional(values.city, !!existing),
      pin: optional(values.pin, !!existing),
      openingBalance: toPaise(values.openingBalance),
      notes: optional(values.notes, !!existing),
    }
    if (kind === 'customers') {
      payload.billingAddress = optional(values.address, !!existing)
      payload.shippingAddress = values.shippingAddress.trim() ? values.shippingAddress.trim() : existing ? '' : optional(values.address)
      payload.customerType = values.customerType
      payload.creditLimit = toPaise(values.creditLimit)
      payload.paymentTerms = Number(values.paymentTerms) || 0
    } else {
      payload.address = optional(values.address, !!existing)
      payload.creditPeriod = Number(values.creditPeriod) || 0
    }
    await pushBusinessChanges([{ businessId, entity: kind === 'customers' ? 'customer' : 'supplier', entityId: uid, op: 'upsert', payload, idempotencyKey: contentKey(`web#party#${uid}`, payload) }])
    await queryClient.invalidateQueries({ queryKey: kind === 'customers' ? customersKey : suppliersKey })
    setNotice(`${kind === 'customers' ? 'Customer' : 'Supplier'} ${existing ? 'updated' : 'added'} and synced to ${businessName}.`)
    setFormOpen(false)
    setEditing(null)
    setSelected(null)
    window.setTimeout(() => setNotice(''), 5000)
  }

  async function deleteParty(party: Party) {
    const uid = refUid(businessId, party)
    // Same as the app: the record is kept but marked inactive, so old bills still show the name.
    await pushBusinessChanges([{ businessId, entity: kind === 'customers' ? 'customer' : 'supplier', entityId: uid, op: 'upsert', payload: { uid, name: party.name, phone: party.phone ?? undefined, inactive: 1, originDevice: 'web', updatedAt: new Date().toISOString() }, idempotencyKey: `web#delete#${uid}#${Date.now()}` }])
    await putInBin(businessId, { entity: kind === 'customers' ? 'customer' : 'supplier', title: party.name, subtitle: party.phone ?? '', snapshot: { id: party.id, uid } })
    await refreshSyncLog(queryClient, businessId)
    setSelected(null)
    setNotice(`${party.name} deleted. Their past bills are kept.`)
    window.setTimeout(() => setNotice(''), 5000)
  }

  return <section className="parties-page">
    <div className="parties-title-row"><div><div className="eyebrow"><span/> BUSINESS DIRECTORY</div><h1>Parties</h1><p>Keep your customers and suppliers together in <b>{businessName}</b>.</p></div><button className="primary-button" onClick={() => { setNotice(''); setFormOpen(true) }}><Plus size={16}/> Add {kind === 'customers' ? 'customer' : 'supplier'}</button></div>
    <div className="party-tabs" role="tablist" aria-label="Party type"><button role="tab" aria-selected={kind === 'customers'} className={kind === 'customers' ? 'selected' : ''} onClick={() => { setKind('customers'); setSearch('') }}><UserRound size={16}/> Customers <span>{customers.data ? customers.data.filter(party => !party.inactive && !removed.has(refUid(businessId, party))).length : '—'}</span></button><button role="tab" aria-selected={kind === 'suppliers'} className={kind === 'suppliers' ? 'selected' : ''} onClick={() => { setKind('suppliers'); setSearch('') }}><Store size={16}/> Suppliers <span>{suppliers.data ? suppliers.data.filter(party => !party.inactive && !removed.has(refUid(businessId, party))).length : '—'}</span></button></div>
    {notice && <div className="party-notice"><ShieldCheck size={16}/>{notice}<button aria-label="Dismiss message" onClick={() => setNotice('')}><X size={15}/></button></div>}
    <div className="party-list-card"><div className="party-list-head"><div><h2>{kind === 'customers' ? 'Your customers' : 'Your suppliers'}</h2><p>Shared with Billket on your other devices</p></div><button className="icon-button" aria-label="Refresh parties" onClick={() => void query.refetch()} disabled={query.isFetching}><RefreshCw size={17} className={query.isFetching ? 'spin-icon' : ''}/></button></div>
      <label className="party-search"><Search size={17}/><input aria-label={`Search ${kind}`} placeholder={`Search ${kind} by name, phone or GSTIN`} value={search} onChange={e => setSearch(e.target.value)}/>{search && <button aria-label="Clear search" onClick={() => setSearch('')}><X size={14}/></button>}</label>
      {query.isLoading ? <SkeletonList label={`Loading ${kind}`} rows={6} twoColumn /> : query.error ? <div className="party-state party-error"><CircleAlert size={24}/><b>Could not load {kind}</b><p>{query.error instanceof Error ? query.error.message : 'Check your connection and try again.'}</p><button className="secondary-button" onClick={() => void query.refetch()}>Try again</button></div> : visible.length === 0 ? <div className="party-state"><div className="party-empty-icon">{kind === 'customers' ? <UserRound size={21}/> : <Store size={21}/>}</div><b>{parties.length ? 'No matches found' : `No ${kind} yet`}</b><p>{parties.length ? 'Try another name, phone number or GSTIN.' : `Add a ${kind === 'customers' ? 'customer' : 'supplier'} to start building your directory.`}</p>{!parties.length && <button className="secondary-button" onClick={() => setFormOpen(true)}><Plus size={15}/> Add {kind === 'customers' ? 'customer' : 'supplier'}</button>}</div> : <div className="party-grid">{visible.map(party => <button className="party-card" key={party.id} onClick={() => setSelected(party)}><span className={`party-avatar ${kind === 'suppliers' ? 'supplier-avatar' : ''}`}>{party.name.trim().slice(0,1).toUpperCase() || '?'}</span><span className="party-card-main"><b>{party.name}</b><small>{party.phone || party.email || 'Contact details not added'}</small><span>{party.gstin ? `GSTIN · ${party.gstin}` : party.state || party.city ? [party.city, party.state].filter(Boolean).join(', ') : 'No GSTIN added'}</span></span><BalanceTag kind={kind} value={balances.get(party.id)} /></button>)}</div>}
      <div className="party-card-foot"><span><span className="status-dot"/> Connected to the shared business account</span><span>{visible.length} {visible.length === 1 ? 'record' : 'records'}</span></div>
    </div>
    {(formOpen || editing) && <PartyForm key={`${kind}-${editing?.id ?? 'new'}`} kind={kind} initial={editing ?? undefined} onClose={() => { setFormOpen(false); setEditing(null) }} onSave={addParty}/>}
    {selected && <PartyDetail party={selected} kind={kind} statement={ledger.loading ? null : partyStatement({ party: selected, type: kind === 'customers' ? 'customer' : 'supplier', ...ledger.data, partyUid: refUid(businessId, selected) })} onClose={() => setSelected(null)} onEdit={() => { setEditing(selected); setSelected(null) }} onDelete={() => deleteParty(selected)}/>}
  </section>
}

type PartyDraft = { name:string; phone:string; email:string; gstin:string; pan:string; state:string; city:string; pin:string; address:string; shippingAddress:string; openingBalance:string; creditLimit:string; customerType:string; paymentTerms:string; creditPeriod:string; notes:string }
const initialDraft = (): PartyDraft => ({ name:'', phone:'', email:'', gstin:'', pan:'', state:'', city:'', pin:'', address:'', shippingAddress:'', openingBalance:'', creditLimit:'', customerType:'Retail', paymentTerms:'0', creditPeriod:'0', notes:'' })
const optional = (value: string, keepEmpty = false) => value.trim() || (keepEmpty ? '' : undefined)
function draftFromParty(party?: Party): PartyDraft {
  if (!party) return initialDraft()
  return {
    ...initialDraft(), name: party.name, phone: party.phone ?? '', email: party.email ?? '', gstin: party.gstin ?? '', pan: party.pan ?? '', state: party.state ?? '', city: party.city ?? '', pin: party.pin ?? '',
    address: party.billingAddress ?? party.address ?? '', shippingAddress: party.shippingAddress ?? '',
    creditLimit: party.creditLimit ? (party.creditLimit / 100).toFixed(2) : '', openingBalance: party.openingBalance ? (party.openingBalance / 100).toFixed(2) : '', customerType: party.customerType ?? 'Retail',
    paymentTerms: String(party.paymentTerms ?? 0), creditPeriod: String(party.creditPeriod ?? 0), notes: party.notes ?? '',
  }
}

function usePartySync(businessId: string, queryClient: ReturnType<typeof useQueryClient>, customersKey: readonly unknown[], suppliersKey: readonly unknown[]) {
  useEffect(() => {
    let active = true
    const pull = async () => {
      try {
        await pullBusinessChanges(businessId, page => {
          if (!active) return
          const entities = page.changes.map(change => change.entity.toLowerCase())
          if (entities.some(entity => ['customer','customers'].includes(entity))) void queryClient.invalidateQueries({ queryKey: customersKey })
          if (entities.some(entity => ['supplier','suppliers'].includes(entity))) void queryClient.invalidateQueries({ queryKey: suppliersKey })
        })
      } catch { /* A later poll retries without blocking this read view. */ }
    }
    void pull()
    const timer = window.setInterval(() => { void pull() }, 45_000)
    return () => { active = false; window.clearInterval(timer) }
  }, [businessId, queryClient, customersKey, suppliersKey])
}

function PartyForm({ kind, initial, onClose, onSave }: { kind: PartyKind; initial?: Party; onClose: () => void; onSave: (values: PartyDraft, requestId: string, existing?: Party) => Promise<void> }) {
  const [draft, setDraft] = useState(() => draftFromParty(initial))
  const [error, setError] = useState('')
  const [saving, setSaving] = useState(false)
  const inFlight = useRef(false)
  const requestId = useRef(crypto.randomUUID())
  const set = (key: keyof PartyDraft, value: string) => setDraft(old => ({ ...old, [key]: value }))
  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); setError('')
    if (draft.pin.trim() && !/^[1-9][0-9]{5}$/.test(draft.pin.trim())) { setError('Enter a valid 6-digit PIN code, or leave it empty.'); return }
    if (inFlight.current) return
    inFlight.current = true; setSaving(true)
    try { await onSave(draft, requestId.current, initial) } catch (e) { setError(e instanceof Error ? e.message : 'Could not save this party. You can retry.'); inFlight.current = false } finally { setSaving(false) }
  }
  return <div className="party-modal-backdrop" role="presentation" onMouseDown={e => { if (e.target === e.currentTarget && !saving) onClose() }}><section className="party-form-modal" role="dialog" aria-modal="true" aria-labelledby="party-form-title"><header><div><small>{initial ? 'EDIT' : 'NEW'} {kind === 'customers' ? 'CUSTOMER' : 'SUPPLIER'}</small><h2 id="party-form-title">{initial ? 'Edit' : 'Add'} {kind === 'customers' ? 'customer' : 'supplier'}</h2></div><button className="icon-button" aria-label="Close form" onClick={onClose} disabled={saving}><X size={18}/></button></header><form onSubmit={submit}><div className="party-form-scroll"><div className="party-form-grid"><label className="full-field">Name <em>*</em><input autoFocus required minLength={2} maxLength={120} value={draft.name} onChange={e => set('name',e.target.value)} placeholder="Business or person name"/></label><label>Phone<input type="tel" autoComplete="tel" value={draft.phone} onChange={e => set('phone',e.target.value)} placeholder="Phone number"/></label><label>Email<input type="email" autoComplete="email" value={draft.email} onChange={e => set('email',e.target.value)} placeholder="name@example.com"/></label><label>GSTIN<input maxLength={15} value={draft.gstin} onChange={e => set('gstin',e.target.value.toUpperCase())} placeholder="15-character GSTIN"/></label><label>PAN<input maxLength={10} value={draft.pan} onChange={e => set('pan',e.target.value.toUpperCase())} placeholder="PAN (optional)"/></label><label>State<input value={draft.state} onChange={e => set('state',e.target.value)} placeholder="State"/></label>{kind === 'customers' && <label>City<input value={draft.city} onChange={e => set('city',e.target.value)} placeholder="City"/></label>}<label>PIN code<input value={draft.pin} onChange={e => set('pin',e.target.value.replace(/\D/g, '').slice(0, 6))} inputMode="numeric" placeholder="6-digit PIN" aria-invalid={!!draft.pin && draft.pin.length !== 6}/></label><label className="full-field">{kind === 'customers' ? 'Billing address' : 'Address'}<textarea rows={2} value={draft.address} onChange={e => set('address',e.target.value)} placeholder="Street, area, landmark"/></label>{kind === 'customers' && <label className="full-field">Shipping address<textarea rows={2} value={draft.shippingAddress} onChange={e => set('shippingAddress',e.target.value)} placeholder="Leave blank to use billing address"/></label>}{kind === 'customers' ? <><label>Credit limit <span className="field-unit">₹</span><input inputMode="decimal" type="number" min="0" step="0.01" value={draft.creditLimit} onChange={e => set('creditLimit',e.target.value)} placeholder="0.00"/></label><label>Customer type<select value={draft.customerType} onChange={e => set('customerType',e.target.value)}><option>Retail</option><option>Wholesale</option><option>Other</option></select></label><label>Payment terms <span className="field-unit">days</span><input type="number" min="0" max="365" value={draft.paymentTerms} onChange={e => set('paymentTerms',e.target.value)}/></label></> : <label>Credit period <span className="field-unit">days</span><input type="number" min="0" max="365" value={draft.creditPeriod} onChange={e => set('creditPeriod',e.target.value)}/></label>}<label>{kind === 'customers' ? 'Opening balance (to receive)' : 'Opening balance (to pay)'} <span className="field-unit">₹</span><input inputMode="decimal" type="number" step="0.01" value={draft.openingBalance} onChange={e => set('openingBalance',e.target.value)} placeholder="0.00"/></label><label className="full-field">Notes<textarea rows={2} value={draft.notes} onChange={e => set('notes',e.target.value)} placeholder="Optional note"/></label></div>{error && <p className="party-form-error" role="alert">{error}</p>}<p className="party-form-footnote"><ShieldCheck size={14}/> Saved through Billket sync and shared with the mobile app.</p></div><footer><button type="button" className="secondary-button" disabled={saving} onClick={onClose}>Cancel</button><button type="submit" className="primary-button" disabled={saving}>{saving ? <><span className="spinner"/> Saving…</> : `${initial ? 'Update' : 'Save'} ${kind === 'customers' ? 'customer' : 'supplier'}`}</button></footer></form></section></div>
}

type Statement = ReturnType<typeof partyStatement>
function BalanceTag({ kind, value }: { kind: PartyKind; value?: number }) {
  if (value === undefined) return <span className="party-opening"><small>BALANCE</small><Sk w={70} h={16} /></span>
  const label = Math.abs(value) < 1 ? 'SETTLED' : value > 0 ? (kind === 'customers' ? 'TO RECEIVE' : 'TO PAY') : 'ADVANCE'
  return <span className={`party-opening ${Math.abs(value) < 1 ? 'is-settled' : value > 0 ? (kind === 'customers' ? 'is-receive' : 'is-pay') : 'is-advance'}`}><small>{label}</small><b>{formatMoney(Math.abs(value))}</b></span>
}

function PartyDetail({ party, kind, statement, onClose, onEdit, onDelete }: { party: Party; kind: PartyKind; statement: Statement | null; onClose: () => void; onEdit: () => void; onDelete: () => Promise<void> }) {
  const address = party.billingAddress || party.address
  const [confirm, setConfirm] = useState(false)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const remove = async () => { setBusy(true); setError(''); try { await onDelete() } catch (e) { setError(e instanceof Error ? e.message : 'Could not delete. Try again.'); setBusy(false) } }
  const recent = statement ? [...statement.lines].reverse().slice(0, 6) : []
  return <div className="party-modal-backdrop" role="presentation" onMouseDown={e => { if (e.target === e.currentTarget) onClose() }}><section className="party-detail-modal" role="dialog" aria-modal="true" aria-label={`${kind === 'customers' ? 'Customer' : 'Supplier'} details`}><header><small>{kind === 'customers' ? 'CUSTOMER PROFILE' : 'SUPPLIER PROFILE'}</small><button className="icon-button" aria-label="Close details" onClick={onClose}><X size={18}/></button></header><div className="party-profile"><span className={`party-avatar party-avatar-large ${kind === 'suppliers' ? 'supplier-avatar' : ''}`}>{party.name.slice(0,1).toUpperCase()}</span><h2>{party.name}</h2><p>{kind === 'customers' ? party.customerType || 'Retail customer' : 'Supplier'}</p></div><div className="party-balance-box">{statement ? <><BalanceTag kind={kind} value={statement.closing} /><span>{kind === 'customers' ? `Billed ${formatMoney(statement.totalDebit)} · Received ${formatMoney(statement.totalCredit)}` : `Purchased ${formatMoney(statement.totalCredit)} · Paid ${formatMoney(statement.totalDebit)}`}</span></> : <Sk w="100%" h={44} r={12} />}</div>
    {recent.length > 0 && <div className="party-recent"><small>RECENT ACTIVITY</small>{recent.map((line, index) => <div key={index}><span><b>{line.particulars}</b><em>{line.reference || '—'} · {new Date(line.date).toLocaleDateString('en-IN', { day: '2-digit', month: 'short' })}</em></span><b className={line.debit ? 'dr' : 'cr'}>{formatMoney(line.debit || line.credit)}</b></div>)}</div>}
    <div className="party-detail-list">{party.phone && <div><Phone size={16}/><span><small>PHONE</small><b>{party.phone}</b></span></div>}{party.email && <div><Mail size={16}/><span><small>EMAIL</small><b>{party.email}</b></span></div>}{(address || party.state || party.city) && <div><MapPin size={16}/><span><small>ADDRESS</small><b>{[address,party.city,party.state].filter(Boolean).join(', ')}</b></span></div>}{party.gstin && <div><Building2 size={16}/><span><small>GSTIN</small><b>{party.gstin}</b></span></div>}<div><span className="party-detail-rupee">₹</span><span><small>OPENING BALANCE</small><b>{formatMoney(party.openingBalance)}</b></span></div>{kind === 'customers' && <div><ShieldCheck size={16}/><span><small>CREDIT LIMIT · PAYMENT TERMS</small><b>{formatMoney(party.creditLimit)} · {party.paymentTerms ?? 0} days</b></span></div>}{kind === 'suppliers' && <div><ShieldCheck size={16}/><span><small>CREDIT PERIOD</small><b>{party.creditPeriod ?? 0} days</b></span></div>}{party.notes && <div className="party-note-detail"><span/><span><small>NOTES</small><b>{party.notes}</b></span></div>}</div>{error && <p className="party-form-error" role="alert">{error}</p>}<footer>{confirm ? <><span className="party-confirm">Delete {party.name}?</span><button className="secondary-button" disabled={busy} onClick={() => setConfirm(false)}>Keep</button><button className="danger-button" disabled={busy} onClick={() => void remove()}>{busy ? <><span className="spinner"/> Deleting…</> : 'Delete'}</button></> : <><button className="text-button party-delete" onClick={() => setConfirm(true)}>Delete</button><button className="secondary-button" onClick={onClose}>Close</button><button className="primary-button" onClick={onEdit}>Edit details</button></>}</footer></section></div>
}
