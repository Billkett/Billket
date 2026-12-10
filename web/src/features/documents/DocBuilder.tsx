import { useEffect, useRef, useState } from 'react'
import { useQuery } from '@tanstack/react-query'
import { FileText, Minus, PackageSearch, Plus, Trash2, UserRound, X } from 'lucide-react'
import { api, ApiError, businessQueryKey, type Business, type Party, type Product } from '../../lib/api'
import { rupeesToPaise } from '../../lib/billing'
import { computeDoc, DOC_CONFIG, docToDraftLines, itemsPayload, nextDocNumber, type Doc, type DocKind, type DraftLine } from '../../lib/documents'
import { indiaToday, newUid, pushRecord, refUid } from '../../lib/sync'
import { invoiceBalances } from '../../lib/ledger'
import { ProductPicker } from '../sales/NewInvoice'
import { Sk } from '../../components/Skeleton'
import '../sales/NewInvoice.css'

const GST_RATES = [0, 3, 5, 12, 18, 28]
const currency = new Intl.NumberFormat('en-IN', { style: 'currency', currency: 'INR', maximumFractionDigits: 2 })
const money = (paise: number) => currency.format(paise / 100)
const toInput = (paise: number) => (paise / 100).toFixed(2).replace(/\.00$/, '')
const qty = (value: string) => { const n = Number(value); return Number.isFinite(n) && n > 0 ? n : null }
const pct = (value: string) => { if (!value.trim()) return 0; const n = Number(value); return Number.isFinite(n) && n >= 0 && n <= 100 ? n : null }

type Line = { key: string; productUid: string | null; name: string; hsn?: string | null; unit?: string | null; quantity: string; price: string; discountPercent: string; gstRate: number }

/**
 * Builder for estimates, sales orders, delivery challans, purchase orders and credit/debit notes.
 * Saves the same txn_* record the app's builder screens queue, so every phone stores an identical copy
 * (and, for purchase orders and notes, applies the stock and account effects itself).
 */
export function DocBuilder({ business, kind, existing, existingNumbers, onClose, onSaved }: {
  business: Business; kind: DocKind; existing?: Doc; existingNumbers: string[]; onClose: () => void; onSaved: (message: string) => void
}) {
  const config = DOC_CONFIG[kind]
  const isReturn = kind === 'credit_note' || kind === 'debit_note'
  const isChallan = kind === 'challan'
  const parties = useQuery({ queryKey: businessQueryKey(business.id, config.party === 'customer' ? 'customers' : 'suppliers'), queryFn: config.party === 'customer' ? api.customers : api.suppliers, staleTime: 20_000 })
  const products = useQuery({ queryKey: businessQueryKey(business.id, 'products'), queryFn: api.products, staleTime: 20_000 })
  const invoices = useQuery({ queryKey: businessQueryKey(business.id, 'invoices'), queryFn: api.invoices, staleTime: 20_000, enabled: kind === 'credit_note' || isChallan })
  const payments = useQuery({ queryKey: businessQueryKey(business.id, 'payments'), queryFn: api.payments, staleTime: 20_000, enabled: kind === 'credit_note' })

  const [number, setNumber] = useState(existing?.number ?? nextDocNumber(config.prefix, existingNumbers))
  const [date, setDate] = useState(existing?.date || indiaToday())
  const [secondDate, setSecondDate] = useState(existing?.secondDate ?? '')
  const [partyId, setPartyId] = useState('')
  const [invoiceId, setInvoiceId] = useState('')
  const [reason, setReason] = useState(existing?.reason ?? '')
  const [address, setAddress] = useState(existing?.address ?? '')
  const [transport, setTransport] = useState(existing?.transport ?? '')
  const [vehicle, setVehicle] = useState(existing?.vehicleNo ?? '')
  const [proforma, setProforma] = useState(!!existing?.isProforma)
  const [notes, setNotes] = useState(existing?.notes ?? '')
  const [lines, setLines] = useState<Line[]>(() => (existing ? docToDraftLines(existing) : []).map(line => ({ key: newUid(), productUid: line.productUid, name: line.name, hsn: line.hsn, unit: line.unit, quantity: String(line.quantity), price: toInput(line.price), discountPercent: line.discountPercent ? String(line.discountPercent) : '', gstRate: line.gstRate })))
  const [saving, setSaving] = useState(false)
  const [attempted, setAttempted] = useState(false)
  const [error, setError] = useState('')
  const uid = useRef(existing?.uid ?? newUid())

  useEffect(() => {
    const onKey = (event: KeyboardEvent) => { if (event.key === 'Escape' && !saving) onClose() }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [onClose, saving])

  const partyList = (parties.data ?? []).filter(item => !item.inactive)
  // An edited document points at its party by uid; select the matching row once the list has loaded.
  const effectivePartyId = partyId || (existing?.partyUid ? partyList.find(item => refUid(business.id, item) === existing.partyUid)?.id ?? '' : '')
  const party: Party | undefined = partyList.find(item => item.id === effectivePartyId)
  const productList = (products.data ?? []).filter(item => !item.inactive)

  const partyInvoices = (invoices.data ?? []).filter(invoice => party && (invoice.customerId === party.id || invoice.customerName === party.name) && invoice.status?.toLowerCase() !== 'cancelled')
  const balances = invoiceBalances(invoices.data ?? [], payments.data ?? [])
  const linkedInvoice = partyInvoices.find(invoice => invoice.id === invoiceId)

  const parsed = lines.map(line => ({ line, quantity: qty(line.quantity), price: rupeesToPaise(line.price), discountPercent: isChallan ? 0 : pct(line.discountPercent) }))
  const lineErrors = parsed.some(item => item.quantity === null || item.price === null || item.discountPercent === null)
  const drafts: DraftLine[] = lineErrors ? [] : parsed.map(item => ({ productUid: item.line.productUid, name: item.line.name, hsn: item.line.hsn, unit: item.line.unit, quantity: item.quantity!, price: item.price!, gstRate: isChallan ? 0 : item.line.gstRate, discountPercent: item.discountPercent! }))
  const totals = computeDoc(drafts, { gst: config.gst, businessState: business.state, partyState: party?.state })

  const problems: string[] = []
  if (!number.trim()) problems.push(`Enter the ${config.short.toLowerCase()} number.`)
  else if (existingNumbers.some(item => item.trim().toLowerCase() === number.trim().toLowerCase() && item !== existing?.number)) problems.push(`${number.trim()} is already used.`)
  if (!date) problems.push('Choose the date.')
  if (!party) problems.push(config.party === 'customer' ? 'Select a customer.' : 'Select a supplier.')
  if (!lines.length) problems.push('Add at least one item.')
  if (lineErrors) problems.push('Check the quantity, price and discount on each line.')
  if (kind === 'credit_note' && linkedInvoice && totals.total > linkedInvoice.total) problems.push(`The note cannot be more than invoice ${linkedInvoice.number} (${money(linkedInvoice.total)}).`)

  const addProduct = (product: Product) => {
    const productUid = refUid(business.id, product)
    setLines(current => {
      const found = current.find(line => line.productUid === productUid)
      if (found) return current.map(line => line === found ? { ...line, quantity: String((qty(line.quantity) ?? 0) + 1) } : line)
      const price = config.party === 'supplier' ? (product.purchasePrice || product.salePrice) : product.salePrice
      return [...current, { key: newUid(), productUid, name: product.name, hsn: product.hsn, unit: product.unit || 'pc', quantity: '1', price: toInput(price), discountPercent: '', gstRate: product.gstRate }]
    })
  }
  const productUidFor = (productId?: string | null) => { const product = productId ? productList.find(candidate => candidate.id === productId) : undefined; return product ? refUid(business.id, product) : null }
  const update = (key: string, patch: Partial<Line>) => setLines(current => current.map(line => line.key === key ? { ...line, ...patch } : line))

  const save = async () => {
    setAttempted(true)
    if (problems.length || !party) return
    setSaving(true)
    setError('')
    const items = itemsPayload(kind, totals.lines)
    const partyUid = refUid(business.id, party)
    const customer = { customer_uid: partyUid, customer_name: party.name, billing_address: party.billingAddress || party.address || null, customer_phone: party.phone || null, customer_gstin: party.gstin || null }
    const base = existing ? { ...existing.raw } : {}
    let payload: Record<string, unknown>
    if (kind === 'quotation') payload = { ...base, ...customer, number: number.trim(), date, expiry_date: secondDate || null, gst_type: totals.interState ? 'inter' : 'intra', subtotal: totals.subtotal, discount: 0, taxable: totals.taxable, cgst: totals.cgst, sgst: totals.sgst, igst: totals.igst, total: totals.total, status: existing?.status ?? config.newStatus, notes: notes.trim() || null, is_proforma: proforma ? 1 : 0, items }
    else if (kind === 'sales_order') payload = { ...base, ...customer, number: number.trim(), date, due_date: secondDate || null, status: existing?.status ?? config.newStatus, total: totals.total, notes: notes.trim() || null, items }
    else if (kind === 'challan') payload = { ...base, ...customer, number: number.trim(), date, address: address.trim() || null, transport_details: transport.trim() || null, vehicle_no: vehicle.trim().toUpperCase() || null, status: existing?.status ?? config.newStatus, invoice_uid: existing?.invoiceUid ?? null, invoice_number: existing?.invoiceNumber ?? null, total: totals.total, notes: notes.trim() || null, items }
    else if (kind === 'purchase_order') payload = { ...base, supplier_uid: partyUid, supplier_name: party.name, number: number.trim(), date, expected_date: secondDate || null, status: existing?.status ?? config.newStatus, total: totals.total, notes: notes.trim() || null, items }
    else payload = { number: number.trim(), invoice_uid: linkedInvoice ? refUid(business.id, linkedInvoice) : null, invoice_number: linkedInvoice?.number ?? null, party_uid: partyUid, party_id: partyUid, party_name: party.name, party_type: config.party, date, subtotal: totals.subtotal, taxable: totals.taxable, tax: totals.tax, total: totals.total, reason: reason.trim() || null, status: 'Finalized', items }
    // The app queues new purchase orders and notes as 'create'; estimates, orders and challans as 'upsert'.
    const op = kind === 'purchase_order' ? (existing ? 'update' : 'create') : isReturn ? 'create' : 'upsert'
    try {
      await pushRecord(business.id, config.entity, uid.current, { ...payload, id: uid.current }, op)
      onSaved(`${config.title} ${number.trim()} ${existing ? 'updated' : 'saved'}.`)
    } catch (caught) {
      setError(caught instanceof ApiError ? caught.message : `The ${config.short.toLowerCase()} could not be saved. Check your connection and try again — retrying will not create a duplicate.`)
      setSaving(false)
    }
  }

  const loading = parties.isLoading
  return <div className="ni-backdrop" role="presentation" onMouseDown={event => { if (event.target === event.currentTarget && !saving) onClose() }}>
    <section className="ni-sheet" role="dialog" aria-modal="true" aria-labelledby="doc-title">
      <header className="ni-head">
        <div><span className="ni-kicker"><FileText size={14}/> {config.plural}</span><h2 id="doc-title">{existing ? `Edit ${config.title.toLowerCase()}` : `New ${config.title.toLowerCase()}`}</h2></div>
        <button className="icon-button" onClick={onClose} disabled={saving} aria-label="Close"><X size={20}/></button>
      </header>
      <div className="ni-body">
        <div className="ni-main">
          <section className="ni-card"><div className="ni-grid">
            <label className="ni-field"><span>{config.short} number</span><input value={number} onChange={event => setNumber(event.target.value)} /></label>
            <label className="ni-field"><span>Date</span><input type="date" value={date} onChange={event => setDate(event.target.value)} /></label>
            {config.secondDate ? <label className="ni-field"><span>{config.secondDate.label} <em>Optional</em></span><input type="date" value={secondDate} min={date} onChange={event => setSecondDate(event.target.value)} /></label>
              : isChallan ? <label className="ni-field"><span>Vehicle number <em>Optional</em></span><input value={vehicle} onChange={event => setVehicle(event.target.value)} placeholder="KA01AB1234" /></label> : <span />}
          </div></section>

          <section className="ni-card">
            <h3><UserRound size={16}/> {config.party === 'customer' ? 'Customer' : 'Supplier'}</h3>
            {loading ? <Sk h={46} r={10} /> : <div className="ni-grid ni-grid-2">
              <label className="ni-field"><span>{config.party === 'customer' ? 'Customer' : 'Supplier'}</span><select value={effectivePartyId} aria-invalid={attempted && !party} onChange={event => { setPartyId(event.target.value); setInvoiceId('') }}><option value="">Select…</option>{partyList.map(item => <option key={item.id} value={item.id}>{item.name}{item.phone ? ` · ${item.phone}` : ''}</option>)}</select></label>
              {party ? <div className="ni-party"><b>{party.name}</b><small>{[party.phone, party.gstin && `GSTIN ${party.gstin}`, party.city || party.state].filter(Boolean).join(' · ') || 'No contact details'}</small></div> : <span />}
              {kind === 'credit_note' && party && <label className="ni-field"><span>Against invoice <em>Optional</em></span><select value={invoiceId} onChange={event => setInvoiceId(event.target.value)}><option value="">Not linked</option>{partyInvoices.map(invoice => <option key={invoice.id} value={invoice.id}>{invoice.number} · {money(invoice.total)}{balances.get(invoice.id)?.outstanding ? ` · ${money(balances.get(invoice.id)!.outstanding)} due` : ''}</option>)}</select></label>}
              {isReturn && <label className="ni-field"><span>Reason <em>Optional</em></span><input value={reason} onChange={event => setReason(event.target.value)} placeholder={kind === 'credit_note' ? 'Damaged, wrong item…' : 'Defective, excess supply…'} /></label>}
              {isChallan && <><label className="ni-field"><span>Delivery address <em>Optional</em></span><input value={address} onChange={event => setAddress(event.target.value)} placeholder={party?.shippingAddress || party?.address || ''} /></label><label className="ni-field"><span>Transport details <em>Optional</em></span><input value={transport} onChange={event => setTransport(event.target.value)} placeholder="Courier, LR number…" /></label></>}
              {kind === 'quotation' && <label className="ni-check"><input type="checkbox" checked={proforma} onChange={event => setProforma(event.target.checked)} /> Proforma invoice</label>}
            </div>}
          </section>

          <section className="ni-card ni-items">
            <div className="ni-items-head"><h3><PackageSearch size={16}/> Items</h3><span>{lines.length} item{lines.length === 1 ? '' : 's'}</span></div>
            <ProductPicker products={productList} loading={products.isLoading} onPick={addProduct} />
            {kind === 'credit_note' && linkedInvoice && linkedInvoice.items.length > 0 && <button type="button" className="secondary-button doc-copy" onClick={() => setLines(linkedInvoice.items.map(item => ({ key: newUid(), productUid: productUidFor(item.productId), name: item.name, hsn: item.hsn, unit: item.unit || 'pc', quantity: String(item.quantity), price: toInput(item.price), discountPercent: '', gstRate: item.gstRate ?? 0 })))}>Copy items from {linkedInvoice.number}</button>}
            {lines.length === 0 ? <div className={`ni-empty ${attempted ? 'is-error' : ''}`}><PackageSearch size={22}/><b>No items yet</b><span>Search your products above to add them.</span></div>
              : <div className="ni-lines">{lines.map((line, index) => {
                const calc = totals.lines[index]
                const quantity = qty(line.quantity)
                return <div className="ni-line" key={line.key}>
                  <div className="ni-line-top"><div className="ni-line-name"><b>{line.name}</b><small>{[line.hsn && `HSN ${line.hsn}`, line.unit].filter(Boolean).join(' · ') || ' '}</small></div><button className="icon-button" onClick={() => setLines(current => current.filter(item => item.key !== line.key))} aria-label={`Remove ${line.name}`}><Trash2 size={16}/></button></div>
                  <div className="ni-line-fields" style={isChallan ? { gridTemplateColumns: '132px minmax(0, 1fr) minmax(100px, auto)' } : undefined}>
                    <label className="ni-field"><span>Qty</span><div className="ni-stepper"><button type="button" aria-label="Decrease quantity" onClick={() => update(line.key, { quantity: String(Math.max(1, (quantity ?? 1) - 1)) })}><Minus size={14}/></button><input inputMode="decimal" value={line.quantity} aria-invalid={quantity === null} onChange={event => update(line.key, { quantity: event.target.value })} /><button type="button" aria-label="Increase quantity" onClick={() => update(line.key, { quantity: String((quantity ?? 0) + 1) })}><Plus size={14}/></button></div></label>
                    <label className="ni-field"><span>{config.party === 'supplier' ? 'Cost' : 'Price'} (₹)</span><input inputMode="decimal" value={line.price} aria-invalid={rupeesToPaise(line.price) === null} onChange={event => update(line.key, { price: event.target.value })} /></label>
                    {!isChallan && <label className="ni-field"><span>Discount %</span><input inputMode="decimal" value={line.discountPercent} placeholder="0" aria-invalid={pct(line.discountPercent) === null} onChange={event => update(line.key, { discountPercent: event.target.value })} /></label>}
                    {!isChallan && <label className="ni-field"><span>GST</span><select value={line.gstRate} onChange={event => update(line.key, { gstRate: Number(event.target.value) })}>{[...new Set([...GST_RATES, line.gstRate])].sort((a, b) => a - b).map(rate => <option key={rate} value={rate}>{rate}%</option>)}</select></label>}
                    <div className="ni-line-amount"><span>Amount</span><b>{calc ? money(calc.taxable + calc.tax) : '—'}</b></div>
                  </div>
                </div>
              })}</div>}
          </section>

          <section className="ni-card"><label className="ni-field"><span>Notes <em>Optional</em></span><textarea rows={2} value={notes} onChange={event => setNotes(event.target.value)} placeholder="Terms, delivery details or other notes" /></label></section>
        </div>

        <aside className="ni-side"><section className="ni-summary">
          <h3>Summary</h3>
          {!isChallan && <div className="ni-row"><span>Taxable value</span><b>{money(totals.subtotal)}</b></div>}
          {!isChallan && totals.discount > 0 && <div className="ni-row"><span>Discount given</span><b>− {money(totals.discount)}</b></div>}
          {!isChallan && (totals.interState ? <div className="ni-row"><span>IGST</span><b>{money(totals.igst)}</b></div> : <><div className="ni-row"><span>CGST</span><b>{money(totals.cgst)}</b></div><div className="ni-row"><span>SGST</span><b>{money(totals.sgst)}</b></div></>)}
          <div className="ni-total"><span>{isChallan ? 'Goods value' : 'Total'}</span><b>{money(totals.total)}</b></div>
          {kind === 'purchase_order' && !existing && <p className="ni-foot" style={{ textAlign: 'left' }}>As in the app, saving a purchase order adds its items to stock on every phone.</p>}
          {isReturn && <p className="ni-foot" style={{ textAlign: 'left' }}>{kind === 'credit_note' ? 'Items come back into stock and the amount is credited to the customer on every phone.' : 'Items leave stock and the amount is debited to the supplier on every phone.'}</p>}
          {attempted && problems.length > 0 && <ul className="ni-problems" role="alert">{problems.map(problem => <li key={problem}>{problem}</li>)}</ul>}
          {error && <p className="ni-error" role="alert">{error}</p>}
          <button className="primary-button ni-save" onClick={() => void save()} disabled={saving}>{saving ? <><span className="spinner"/> Saving…</> : `${existing ? 'Update' : 'Save'} ${config.short.toLowerCase()} · ${money(totals.total)}`}</button>
          <p className="ni-foot">Saved to your shared account. Your phones receive it on their next sync.</p>
        </section></aside>
      </div>
    </section>
  </div>
}
