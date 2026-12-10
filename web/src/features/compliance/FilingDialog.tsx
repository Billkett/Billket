import { useMemo, useState } from 'react'
import { AlertCircle, Building2, CheckCircle2, FileCheck2, Package, Truck, UserRound, X } from 'lucide-react'
import { api, ApiError, type Business, type Invoice, type InvoiceItem, type Party, type Product } from '../../lib/api'
import { STATE_NAMES } from '../../lib/billing'
import { buyerOf, checkFiling, eInvoiceRequest, eWayBillRequest, GSTIN_PATTERN, resolveStateCode, sellerOf, toUqc, VEHICLE_PATTERN, type FilingParty } from '../../lib/compliance'
import { pushBusinessChanges, pushRecord, refUid } from '../../lib/sync'

const currency = new Intl.NumberFormat('en-IN', { style: 'currency', currency: 'INR', maximumFractionDigits: 2 })
const money = (paise = 0) => currency.format(paise / 100)
const today = () => new Date().toISOString().slice(0, 10)
const ddmmyyyy = (iso: string) => iso ? iso.split('-').reverse().join('/') : ''

type Props = { kind: 'einvoice' | 'ewaybill'; invoice: Invoice; business: Business; party?: Party; items: InvoiceItem[]; products: Product[]; onClose: () => void; onDone: (message: string) => void }

/**
 * Checks everything the government portal needs before submitting, and lets missing details (PIN codes,
 * addresses, customer GSTIN, HSN codes) be filled in here. Filled-in details are saved to the business,
 * customer and products too, so the next filing (and every phone) has them.
 */
export function FilingDialog({ kind, invoice, business, party, items, products, onClose, onDone }: Props) {
  const initialSeller = useMemo(() => sellerOf(business), [business])
  const initialBuyer = useMemo(() => buyerOf(invoice, party), [invoice, party])
  const [seller, setSeller] = useState<FilingParty>(initialSeller)
  const [buyer, setBuyer] = useState<FilingParty>(initialBuyer)
  const [buyerState, setBuyerState] = useState(party?.state ?? '')
  const [hsn, setHsn] = useState<string[]>(() => items.map(item => (item.hsn ?? '').trim()))
  const [saveDetails, setSaveDetails] = useState(true)
  const [transport, setTransport] = useState({ distanceKm: '', vehicleNo: '', mode: 'Road', transporterName: '', transporterId: '', transDocNo: '', transDocDate: today() })
  const [attempted, setAttempted] = useState(false)
  const [busy, setBusy] = useState('')
  const [error, setError] = useState('')

  const lines = items.map((item, index) => ({ ...item, hsn: hsn[index] }))
  const effectiveBuyer = { ...buyer, stateCode: resolveStateCode(buyer.gstin, buyerState) || buyer.stateCode }
  const problems = checkFiling(kind, seller, effectiveBuyer, lines, invoice)
  const transportProblems: string[] = []
  if (kind === 'ewaybill') {
    const km = Number(transport.distanceKm)
    if (!Number.isInteger(km) || km < 1 || km > 4000) transportProblems.push('Enter the distance in whole kilometres (1 to 4000).')
    const vehicle = transport.vehicleNo.trim().toUpperCase().replace(/[\s-]+/g, '')
    if (transport.mode === 'Road' && !VEHICLE_PATTERN.test(vehicle)) transportProblems.push('Enter a vehicle number like KA01AB1234.')
    if (transport.mode !== 'Road' && !transport.transDocNo.trim()) transportProblems.push('Rail, air and ship need the transport document number.')
    if (transport.transporterId.trim() && !GSTIN_PATTERN.test(transport.transporterId.trim().toUpperCase())) transportProblems.push('Transporter ID must be a 15-character GSTIN, or leave it empty.')
  }
  const allProblems = [...problems.map(problem => problem.message), ...transportProblems]
  const has = (field: string) => attempted && problems.some(problem => problem.field === field)

  const saveFilledDetails = async () => {
    if (!saveDetails) return
    const sellerChanges: Record<string, unknown> = {}
    if (seller.address !== initialSeller.address) sellerChanges.address = seller.address
    if (seller.city !== initialSeller.city) sellerChanges.city = seller.city
    if (seller.pin !== initialSeller.pin) { sellerChanges.pin_code = seller.pin; sellerChanges.pin = seller.pin }
    if (Object.keys(sellerChanges).length) { setBusy('Saving business details…'); await pushRecord(business.id, 'business', `business-${business.id}`, sellerChanges, 'update') }
    if (party) {
      const partyChanges: Record<string, unknown> = {}
      if (buyer.gstin !== initialBuyer.gstin) partyChanges.gstin = buyer.gstin
      if (buyer.address !== initialBuyer.address) partyChanges.billingAddress = buyer.address
      if (buyer.city !== initialBuyer.city) partyChanges.city = buyer.city
      if (buyer.pin !== initialBuyer.pin) partyChanges.pin = buyer.pin
      if (buyerState !== (party.state ?? '')) partyChanges.state = buyerState
      if (Object.keys(partyChanges).length) {
        setBusy('Saving customer details…')
        const uid = refUid(business.id, party)
        await pushBusinessChanges([{ businessId: business.id, entity: 'customer', entityId: uid, op: 'upsert', payload: { uid, name: party.name, ...partyChanges, originDevice: 'web', updatedAt: new Date().toISOString() }, idempotencyKey: `web#filing#customer#${uid}#${crypto.randomUUID()}` }])
      }
    }
    const productChanges = items.flatMap((item, index) => {
      if ((item.hsn ?? '').trim() === hsn[index] || !item.productId) return []
      const product = products.find(candidate => candidate.id === item.productId || candidate.syncUid === item.productId)
      if (!product) return []
      const uid = refUid(business.id, product)
      return [{ businessId: business.id, entity: 'product', entityId: uid, op: 'upsert' as const, payload: { uid, name: product.name, hsn: hsn[index], originDevice: 'web', updatedAt: new Date().toISOString() }, idempotencyKey: `web#filing#product#${uid}#${crypto.randomUUID()}` }]
    })
    if (productChanges.length) { setBusy('Saving HSN codes…'); await pushBusinessChanges(productChanges) }
  }

  const submit = async () => {
    setAttempted(true); setError('')
    if (allProblems.length) return
    try {
      await saveFilledDetails()
      if (kind === 'einvoice') {
        setBusy('Submitting to the government portal…')
        const result = await api.generateEInvoice(eInvoiceRequest(invoice, seller, effectiveBuyer, lines))
        onDone(`IRN generated for ${invoice.number}. Acknowledgement ${result.ackNo || 'received'}.`)
      } else {
        setBusy('Submitting to the government portal…')
        const result = await api.generateEWayBill(eWayBillRequest(invoice, seller, effectiveBuyer, lines, { ...transport, distanceKm: Number(transport.distanceKm), transDocDate: transport.transDocNo.trim() ? ddmmyyyy(transport.transDocDate) : '' }))
        onDone(`E-way bill ${result.ewbNo} generated for ${invoice.number}${result.validUntil ? `. Valid until ${new Date(result.validUntil).toLocaleString('en-IN', { day: '2-digit', month: 'short', hour: 'numeric', minute: '2-digit' })}` : ''}.`)
      }
    } catch (caught) {
      setError(caught instanceof ApiError || caught instanceof Error ? caught.message : 'The portal did not accept this. Try again.')
    } finally { setBusy('') }
  }

  const field = (label: string, value: string, onChange: (value: string) => void, opts: { invalid?: boolean; placeholder?: string; upper?: boolean; digits?: number; full?: boolean; readOnly?: boolean; hint?: string } = {}) =>
    <label className={`filing-field ${opts.full ? 'full' : ''} ${opts.invalid ? 'is-invalid' : ''}`}><span>{label}</span>
      <input value={value} readOnly={opts.readOnly} placeholder={opts.placeholder} inputMode={opts.digits ? 'numeric' : undefined} aria-invalid={opts.invalid || undefined}
        onChange={event => { let next = event.target.value; if (opts.digits) next = next.replace(/\D/g, '').slice(0, opts.digits); if (opts.upper) next = next.toUpperCase(); onChange(next) }} />
      {opts.hint && <small>{opts.hint}</small>}</label>

  const Icon = kind === 'einvoice' ? FileCheck2 : Truck
  return <div className="compliance-modal-backdrop" role="presentation" onMouseDown={event => { if (event.target === event.currentTarget && !busy) onClose() }}>
    <section className="compliance-modal filing-modal" role="dialog" aria-modal="true" aria-labelledby="filing-title">
      <header><div><small>{kind === 'einvoice' ? 'GOVERNMENT E-INVOICE' : 'GOODS TRANSPORT'}</small><h2 id="filing-title"><Icon size={20}/> {kind === 'einvoice' ? 'Generate IRN' : 'Generate e-way bill'}</h2><p>Invoice <b>{invoice.number}</b> · {new Date(invoice.date).toLocaleDateString('en-IN')} · {money(invoice.total)}</p></div><button className="icon-button" aria-label="Close" disabled={!!busy} onClick={onClose}><X size={18}/></button></header>
      <div className="filing-body">
        <section className="filing-section"><h3><Building2 size={16}/> Your business</h3><div className="filing-grid">
          {field('GSTIN', seller.gstin || 'Not set — add it in Business settings', () => undefined, { readOnly: true, invalid: has('seller.gstin') })}
          {field('PIN code', seller.pin, value => setSeller({ ...seller, pin: value }), { digits: 6, invalid: has('seller.pin'), placeholder: '560001' })}
          {field('Address', seller.address, value => setSeller({ ...seller, address: value }), { full: true, invalid: has('seller.address'), placeholder: 'Shop / street' })}
          {field('City', seller.city, value => setSeller({ ...seller, city: value }), { placeholder: 'City' })}
        </div></section>
        <section className="filing-section"><h3><UserRound size={16}/> {kind === 'einvoice' ? 'Buyer' : 'Deliver to'} · {buyer.name}</h3>
          {!party && <p className="filing-note">This is a walk-in sale. Details typed here are used for this filing only.</p>}
          <div className="filing-grid">
            {field(kind === 'einvoice' ? 'GSTIN' : 'GSTIN (empty if unregistered)', buyer.gstin, value => setBuyer({ ...buyer, gstin: value.slice(0, 15) }), { upper: true, invalid: has('buyer.gstin'), placeholder: '29ABCDE1234F1Z5' })}
            {field('PIN code', buyer.pin, value => setBuyer({ ...buyer, pin: value }), { digits: 6, invalid: has('buyer.pin'), placeholder: '560001' })}
            {field('Address', buyer.address, value => setBuyer({ ...buyer, address: value }), { full: true, invalid: has('buyer.address'), placeholder: 'Delivery address' })}
            {field('City', buyer.city, value => setBuyer({ ...buyer, city: value }), { placeholder: 'City' })}
            <label className={`filing-field ${has('buyer.state') ? 'is-invalid' : ''}`}><span>State</span><select value={buyerState} onChange={event => setBuyerState(event.target.value)}><option value="">{buyer.gstin ? 'From GSTIN' : 'Choose state'}</option>{STATE_NAMES.map(name => <option key={name}>{name}</option>)}</select></label>
          </div></section>
        <section className="filing-section"><h3><Package size={16}/> Items ({lines.length})</h3>
          {!lines.length ? <p className="filing-note is-warn">This invoice has no item lines. Open it in Sales & invoices, choose Edit and add its items.</p> :
          <div className="filing-items"><table><thead><tr><th>Item</th><th>HSN / SAC</th><th>Qty</th><th>Taxable</th><th>GST</th></tr></thead><tbody>{lines.map((item, index) => <tr key={index}>
            <td><b>{item.name}</b></td>
            <td><input className={attempted && problems.some(problem => problem.field === `item.${index}`) ? 'is-invalid' : ''} value={hsn[index]} inputMode="numeric" placeholder="e.g. 8471" aria-label={`HSN code for ${item.name}`} onChange={event => { const next = [...hsn]; next[index] = event.target.value.replace(/\D/g, '').slice(0, 8); setHsn(next) }} /></td>
            <td>{item.quantity} <small>{toUqc(item.unit)}</small></td><td>{money(item.taxable ?? Math.round(item.quantity * item.price) - (item.discount ?? 0))}</td><td>{item.gstRate}%</td></tr>)}</tbody></table></div>}
        </section>
        {kind === 'ewaybill' && <section className="filing-section"><h3><Truck size={16}/> Transport (Part B)</h3><div className="filing-grid">
          {field('Distance (km)', transport.distanceKm, value => setTransport({ ...transport, distanceKm: value }), { digits: 4, placeholder: 'e.g. 120', invalid: attempted && transportProblems.some(problem => problem.startsWith('Enter the distance')) })}
          <label className="filing-field"><span>Mode</span><select value={transport.mode} onChange={event => setTransport({ ...transport, mode: event.target.value })}><option>Road</option><option>Rail</option><option>Air</option><option>Ship</option></select></label>
          {field(transport.mode === 'Road' ? 'Vehicle number' : 'Vehicle number (optional)', transport.vehicleNo, value => setTransport({ ...transport, vehicleNo: value.slice(0, 15) }), { upper: true, placeholder: 'KA01AB1234', invalid: attempted && transportProblems.some(problem => problem.includes('vehicle number')) })}
          {field('Transporter name (optional)', transport.transporterName, value => setTransport({ ...transport, transporterName: value.slice(0, 100) }))}
          {field('Transporter ID (optional)', transport.transporterId, value => setTransport({ ...transport, transporterId: value.slice(0, 15) }), { upper: true, placeholder: 'GSTIN of transporter' })}
          {field(transport.mode === 'Road' ? 'LR / document no. (optional)' : 'RR / AWB / BL number', transport.transDocNo, value => setTransport({ ...transport, transDocNo: value.slice(0, 15) }))}
          <label className="filing-field"><span>Document date</span><input type="date" value={transport.transDocDate} max={today()} onChange={event => setTransport({ ...transport, transDocDate: event.target.value })} /></label>
        </div></section>}
        <label className="filing-save"><input type="checkbox" checked={saveDetails} onChange={event => setSaveDetails(event.target.checked)} /> Save filled-in details to the business, customer and products</label>
        {attempted && allProblems.length > 0 && <div className="filing-problems" role="alert"><b><AlertCircle size={16}/> Fix {allProblems.length === 1 ? 'this' : `these ${allProblems.length}`} before submitting</b><ul>{allProblems.map(problem => <li key={problem}>{problem}</li>)}</ul></div>}
        {!allProblems.length && <div className="filing-ready"><CheckCircle2 size={16}/> Everything the portal needs is filled in.</div>}
        {error && <div className="filing-problems" role="alert"><b><AlertCircle size={16}/> The portal did not accept this</b><p>{error}</p></div>}
      </div>
      <footer><button type="button" className="secondary-button" disabled={!!busy} onClick={onClose}>Cancel</button><button type="button" className="primary-button" disabled={!!busy || (attempted && allProblems.length > 0)} onClick={() => void submit()}>{busy ? <><span className="spinner"/> {busy}</> : kind === 'einvoice' ? 'Generate IRN' : 'Generate e-way bill'}</button></footer>
    </section>
  </div>
}
