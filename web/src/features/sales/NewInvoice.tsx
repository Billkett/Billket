import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { useQuery } from '@tanstack/react-query'
import { AlertTriangle, Minus, PackageSearch, Plus, ReceiptIndianRupee, ScanBarcode, Search, Trash2, UserRound, X } from 'lucide-react'
import { api, ApiError, businessQueryKey, type Business, type Invoice, type Party, type Product } from '../../lib/api'
import { calculateQuote, isSameState, nextInvoiceNumber, PAYMENT_MODES, resolveInvoiceStatus, rupeesToPaise, STATE_NAMES, type QuoteResult } from '../../lib/billing'
import { indiaToday, pushBusinessChanges, refUid } from '../../lib/sync'
import { Sk } from '../../components/Skeleton'
import { CameraScanner } from '../../components/CameraScanner'
import { cameraScanSupported } from '../../lib/scan'
import type { DraftLine } from '../../lib/documents'
import './NewInvoice.css'

const GST_RATES = [0, 3, 5, 12, 18, 28]
/** Lines copied from a document whose product is no longer in the catalogue. */
const UNLINKED = '__unlinked__'
const EMPTY_PARTIES: Party[] = []
const EMPTY_PRODUCTS: Product[] = []

type Line = { key: string; product: Product; quantity: string; price: string; discountPercent: string; gstRate: number; taxIncluded: boolean }
type Supply = 'auto' | 'intra' | 'inter'

const currency = new Intl.NumberFormat('en-IN', { style: 'currency', currency: 'INR', maximumFractionDigits: 2 })
const money = (paise: number) => currency.format(paise / 100)
const paiseToInput = (paise: number) => (paise / 100).toFixed(2).replace(/\.00$/, '')
const quantityValue = (value: string) => { const parsed = Number(value); return Number.isFinite(parsed) && parsed > 0 ? parsed : null }
const percentValue = (value: string) => { if (!value.trim()) return 0; const parsed = Number(value); return Number.isFinite(parsed) && parsed >= 0 && parsed <= 100 ? parsed : null }

/** Starting content when an estimate, sales order or challan is turned into a bill. */
export type InvoicePrefill = { source: string; customerId?: string | null; customerUid?: string | null; customerName?: string | null; notes?: string | null; lines: (DraftLine & { productId?: string | null })[]; productTax?: boolean }

/** Starting content to edit a saved bill (the app's updateSale): same uid and number, sent as an update. */
function editPrefill(invoice: Invoice): InvoicePrefill {
  return {
    source: invoice.number, customerId: invoice.customerId, customerName: invoice.customerName, notes: invoice.notes ?? '',
    lines: (invoice.items ?? []).map(item => {
      const gross = item.price * item.quantity
      return { productUid: null, productId: item.productId ?? null, name: item.name, hsn: item.hsn, unit: item.unit, quantity: item.quantity, price: item.price, gstRate: item.gstRate, discountPercent: gross > 0 && item.discount > 0 ? Math.round((item.discount / gross) * 10000) / 100 : 0 }
    }),
  }
}

export function NewInvoice({ business, invoices, prefill: givenPrefill, editing, onClose, onCreated }: { business: Business; invoices: Pick<Invoice, 'id' | 'number'>[]; prefill?: InvoicePrefill; editing?: Invoice; onClose: () => void; onCreated: (number: string, uid: string) => void }) {
  const prefill = givenPrefill ?? (editing ? editPrefill(editing) : undefined)
  const customersQuery = useQuery({ queryKey: businessQueryKey(business.id, 'customers'), queryFn: api.customers, staleTime: 20_000 })
  const productsQuery = useQuery({ queryKey: businessQueryKey(business.id, 'products'), queryFn: api.products, staleTime: 20_000 })
  const customers = (customersQuery.data ?? EMPTY_PARTIES).filter(customer => !customer.inactive)
  const products = (productsQuery.data ?? EMPTY_PRODUCTS).filter(product => !product.inactive)

  const suggestedNumber = useMemo(() => nextInvoiceNumber(business.invoicePrefix, invoices.map(invoice => invoice.number), Number(business.invoiceSequence) || 0), [business.invoicePrefix, business.invoiceSequence, invoices])
  const [number, setNumber] = useState(editing?.number ?? suggestedNumber)
  // The number shown is a preview unless it was typed; the real one is taken from the server on save.
  const [numberTyped, setNumberTyped] = useState(false)
  const reservedNumber = useRef<string | null>(null)
  const [date, setDate] = useState(editing?.date.slice(0, 10) ?? indiaToday())
  const [dueDate, setDueDate] = useState(editing?.dueDate?.slice(0, 10) ?? '')
  const [customerId, setCustomerId] = useState('')
  const [walkInName, setWalkInName] = useState('')
  const [placeOfSupply, setPlaceOfSupply] = useState(business.state ?? '')
  const [supply, setSupply] = useState<Supply>('auto')
  const [lines, setLines] = useState<Line[]>([])
  const [discountType, setDiscountType] = useState<'' | 'percent' | 'flat'>('')
  const [discountValue, setDiscountValue] = useState('')
  const [received, setReceived] = useState(editing?.amountPaid ? paiseToInput(editing.amountPaid) : '')
  const [mode, setMode] = useState<string>(editing?.paymentMode || 'Cash')
  const [notes, setNotes] = useState('')
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState('')
  const [attempted, setAttempted] = useState(false)
  // One uid and idempotency key per invoice, reused on retry so a resend can never create a second bill.
  const identity = useRef({ uid: editing ? refUid(business.id, editing) : crypto.randomUUID() })
  // Set once this bill has been sent: a retry is the same bill, so its own number is not "taken".
  const sentOnce = useRef(false)

  const [prefillDone, setPrefillDone] = useState(!prefill)
  if (prefill && !prefillDone && !customersQuery.isLoading && !productsQuery.isLoading) {
    // Applied once, after the catalogue loads, so each line links to the real product.
    setPrefillDone(true)
    const match = (prefill.customerId ? customers.find(item => item.id === prefill.customerId) : undefined) ?? (prefill.customerUid ? customers.find(item => refUid(business.id, item) === prefill.customerUid) : undefined)
      ?? (prefill.customerName ? customers.find(item => item.name.trim().toLowerCase() === prefill.customerName!.trim().toLowerCase()) : undefined)
    if (match) { setCustomerId(match.id); setPlaceOfSupply(match.state || business.state || '') } else if (prefill.customerName && prefill.customerName !== 'Walk-in') setWalkInName(prefill.customerName)
    setNotes(prefill.notes ?? `Converted from ${prefill.source}`)
    const savedSupply = (editing as unknown as { placeOfSupply?: string } | undefined)?.placeOfSupply
    if (savedSupply) setPlaceOfSupply(savedSupply)
    setLines(prefill.lines.map(item => {
      const product = products.find(candidate => item.productId && candidate.id === item.productId)
        ?? products.find(candidate => item.productUid && refUid(business.id, candidate) === item.productUid)
        ?? products.find(candidate => candidate.name.trim().toLowerCase() === item.name.trim().toLowerCase())
        ?? ({ id: `${UNLINKED}${crypto.randomUUID()}`, syncUid: item.productUid ?? null, name: item.name, hsn: item.hsn ?? null, unit: item.unit ?? 'pc', salePrice: item.price, gstRate: item.gstRate, stock: Number.POSITIVE_INFINITY } as unknown as Product)
      return { key: crypto.randomUUID(), product, quantity: String(item.quantity), price: paiseToInput(item.price), discountPercent: item.discountPercent ? String(item.discountPercent) : '', gstRate: prefill.productTax && !product.id.startsWith(UNLINKED) ? product.gstRate : item.gstRate, taxIncluded: false }
    }))
  }
  const customer = customers.find(item => item.id === customerId)
  useEffect(() => {
    const onKey = (event: KeyboardEvent) => { if (event.key === 'Escape' && !saving) onClose() }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [onClose, saving])

  const parsedLines = lines.map(line => ({ line, quantity: quantityValue(line.quantity), price: rupeesToPaise(line.price), discountPercent: percentValue(line.discountPercent) }))
  const lineErrors = parsedLines.some(item => item.quantity === null || item.price === null || item.discountPercent === null)
  const parsedDiscount = discountType ? (discountType === 'percent' ? percentValue(discountValue) : rupeesToPaise(discountValue || '0')) : 0
  const anyRated = lines.some(line => line.gstRate > 0)
  const taxRegistered = !!business.taxRegistered || anyRated
  const autoIntra = isSameState(business.state, placeOfSupply)

  const quote: QuoteResult | null = useMemo(() => {
    if (!parsedLines.length || lineErrors || parsedDiscount === null) return null
    return calculateQuote({
      lines: parsedLines.map(item => ({ quantity: item.quantity!, price: item.price!, discountPercent: item.discountPercent!, gstRate: item.line.gstRate, taxIncluded: item.line.taxIncluded })),
      invoiceDiscount: discountType === 'percent' ? { type: 'percent', value: parsedDiscount } : discountType === 'flat' ? { type: 'flat', value: parsedDiscount / 100 } : { type: '', value: 0 },
      gstEnabled: taxRegistered,
      businessTaxRegistered: taxRegistered,
      businessState: business.state || null,
      customerState: placeOfSupply || null,
      intraStateOverride: supply === 'auto' ? null : supply === 'intra',
    })
  }, [parsedLines, lineErrors, parsedDiscount, discountType, taxRegistered, business.state, placeOfSupply, supply])

  const receivedPaise = received.trim() ? rupeesToPaise(received) : 0
  const total = quote?.total ?? 0
  const balance = total - (receivedPaise ?? 0)
  const stockWarnings = lines.filter(line => { const quantity = quantityValue(line.quantity); return quantity !== null && quantity > line.product.stock })

  const problems: string[] = []
  if (!number.trim()) problems.push('Enter an invoice number.')
  else if (invoices.some(invoice => invoice.id !== editing?.id && invoice.number.trim().toLowerCase() === number.trim().toLowerCase())) problems.push(`Invoice number ${number.trim()} is already used.`)
  if (!date) problems.push('Choose the invoice date.')
  if (dueDate && date && dueDate < date) problems.push('The due date cannot be before the invoice date.')
  if (!lines.length) problems.push('Add at least one product.')
  if (lineErrors) problems.push('Check the quantity, price and discount on each line.')
  if (parsedDiscount === null) problems.push('Enter a valid invoice discount.')
  if (receivedPaise === null) problems.push('Enter a valid amount received.')
  else if (quote && receivedPaise > quote.total) problems.push('Amount received cannot be more than the invoice total.')

  const addProduct = (product: Product) => {
    setLines(current => {
      const existing = current.find(line => line.product.id === product.id)
      if (existing) return current.map(line => (line === existing ? { ...line, quantity: String((quantityValue(line.quantity) ?? 0) + 1) } : line))
      return [...current, { key: crypto.randomUUID(), product, quantity: '1', price: paiseToInput(product.salePrice), discountPercent: '', gstRate: product.gstRate, taxIncluded: !!product.taxIncluded }]
    })
  }
  const updateLine = (key: string, patch: Partial<Line>) => setLines(current => current.map(line => (line.key === key ? { ...line, ...patch } : line)))

  const save = async () => {
    setAttempted(true)
    if (problems.length || !quote) return
    setSaving(true)
    setError('')
    let finalNumber = number.trim()
    if (!editing) {
      try {
        if (numberTyped && !sentOnce.current) {
          if (!(await api.checkInvoiceNumber(finalNumber)).available) {
            setError(`${finalNumber} is already used by another bill. Choose a different number.`)
            setSaving(false)
            return
          }
        } else {
          // Kept for a retry, so a failed save does not use up another number.
          reservedNumber.current ??= (await api.nextInvoiceNumber(business.invoicePrefix)).number
          finalNumber = reservedNumber.current
          setNumber(finalNumber)
        }
      } catch (caught) {
        setError(caught instanceof ApiError ? caught.message : 'Could not get a bill number. Check your connection and try again.')
        setSaving(false)
        return
      }
    }
    const name = customer?.name ?? (walkInName.trim() || 'Walk-in')
    const amountPaid = receivedPaise ?? 0
    const customFields: Record<string, string> = {}
    const billingAddress = customer?.billingAddress || customer?.address || ''
    if (billingAddress) customFields.billing_address = billingAddress
    if (customer?.phone) customFields.customer_phone = customer.phone
    if (customer?.gstin) customFields.customer_gstin = customer.gstin
    const status = resolveInvoiceStatus(quote.total, amountPaid)
    const items = parsedLines.map((item, index) => ({
      product_uid: item.line.product.id.startsWith(UNLINKED) ? item.line.product.syncUid ?? null : refUid(business.id, item.line.product),
      name: item.line.product.name,
      hsn: item.line.product.hsn ?? null,
      gst_rate: item.line.gstRate,
      quantity: item.quantity,
      price: item.price,
      discount: quote.lines[index].discount,
      discount_percent: item.discountPercent,
      taxable: quote.lines[index].taxable,
      tax: quote.lines[index].tax,
      unit: item.line.product.unit || 'pc',
    }))
    // Same shape the app's sync queue sends for a sale (finalizeSale → _enqueueSync), so every phone
    // replays it through finalizeSale and applies stock, ledger and the initial payment itself.
    const payload = {
      uid: identity.current.uid,
      id: identity.current.uid,
      number: finalNumber,
      customer_uid: customer ? refUid(business.id, customer) : null,
      customer_name: name,
      customerName: name,
      billing_address: billingAddress || null,
      customer_phone: customer?.phone || null,
      customer_gstin: customer?.gstin || null,
      date,
      due_date: dueDate || null,
      gst_type: quote.intraState ? 'intra' : 'inter',
      subtotal: quote.subtotal,
      discount: quote.itemDiscount + quote.invoiceDiscount,
      discount_type: quote.lines.some(line => line.discount > 0) ? 'item' : null,
      taxable: quote.taxable > 0 ? quote.taxable : quote.total,
      cgst: quote.cgst,
      sgst: quote.sgst,
      igst: quote.igst,
      cess: quote.cess,
      round_off: quote.roundOff,
      total: quote.total,
      amount_paid: amountPaid,
      amountPaid,
      tcsTotal: 0,
      chargesSubtotal: 0,
      chargesTax: 0,
      payment_mode: amountPaid > 0 ? mode : null,
      status,
      notes: notes.trim() || null,
      place_of_supply: placeOfSupply || null,
      reverse_charge: 0,
      custom_fields_json: JSON.stringify(customFields),
      charges_json: '[]',
      items,
      originDevice: 'web',
      updatedAt: new Date().toISOString(),
    }
    try {
      sentOnce.current = true
      const response = await pushBusinessChanges([{ businessId: business.id, entity: 'invoice', entityId: identity.current.uid, op: editing ? 'update' : 'create', payload, idempotencyKey: editing ? `web#invoice#${identity.current.uid}#update#${payload.updatedAt}` : `web#invoice#${identity.current.uid}#create` }])
      onCreated(response.numbers[0] ?? payload.number, identity.current.uid)
    } catch (caught) {
      setError(caught instanceof ApiError ? caught.message : 'The invoice could not be saved. Check your connection and try again — retrying will not create a duplicate.')
      setSaving(false)
    }
  }

  const loading = customersQuery.isLoading || productsQuery.isLoading
  return <div className="ni-backdrop" role="presentation" onMouseDown={event => { if (event.target === event.currentTarget && !saving) onClose() }}>
    <section className="ni-sheet" role="dialog" aria-modal="true" aria-labelledby="ni-title">
      <header className="ni-head">
        <div><span className="ni-kicker"><ReceiptIndianRupee size={14}/> {editing ? `Invoice ${editing.number}` : prefill ? `From ${prefill.source}` : 'New sale'}</span><h2 id="ni-title">{editing ? 'Edit invoice' : prefill ? 'Convert to invoice' : 'Create invoice'}</h2></div>
        <button className="icon-button" onClick={onClose} disabled={saving} aria-label="Close"><X size={20}/></button>
      </header>

      <div className="ni-body">
        <div className="ni-main">
          <section className="ni-card">
            <div className="ni-grid">
              <label className="ni-field"><span>Invoice number</span><input value={number} readOnly={!!editing} onChange={event => { setNumber(event.target.value); setNumberTyped(true) }} /></label>
              <label className="ni-field"><span>Invoice date</span><input type="date" value={date} onChange={event => setDate(event.target.value)} /></label>
              <label className="ni-field"><span>Due date <em>Optional</em></span><input type="date" value={dueDate} min={date} onChange={event => setDueDate(event.target.value)} /></label>
            </div>
          </section>

          <section className="ni-card">
            <h3><UserRound size={16}/> Bill to</h3>
            {loading ? <Sk h={46} r={10} /> : <div className="ni-grid ni-grid-2">
              <label className="ni-field"><span>Customer</span><select value={customerId} onChange={event => { const next = customers.find(item => item.id === event.target.value); setCustomerId(event.target.value); setPlaceOfSupply(next?.state || business.state || '') }}><option value="">Walk-in customer</option>{customers.map(item => <option key={item.id} value={item.id}>{item.name}{item.phone ? ` · ${item.phone}` : ''}</option>)}</select></label>
              {customer ? <div className="ni-party"><b>{customer.name}</b><small>{[customer.phone, customer.gstin && `GSTIN ${customer.gstin}`, customer.city || customer.state].filter(Boolean).join(' · ') || 'No contact details'}</small></div>
                : <label className="ni-field"><span>Customer name <em>Optional</em></span><input value={walkInName} onChange={event => setWalkInName(event.target.value)} placeholder="Walk-in" /></label>}
              <label className="ni-field"><span>Place of supply</span><select value={placeOfSupply} onChange={event => setPlaceOfSupply(event.target.value)}><option value="">Not specified</option>{STATE_NAMES.map(state => <option key={state}>{state}</option>)}{placeOfSupply && !STATE_NAMES.includes(placeOfSupply) && <option>{placeOfSupply}</option>}</select></label>
              <div className="ni-field"><span>GST type</span><div className="ni-segment" role="radiogroup" aria-label="GST type">
                {([['auto', `Auto · ${autoIntra ? 'CGST + SGST' : 'IGST'}`], ['intra', 'CGST + SGST'], ['inter', 'IGST']] as const).map(([value, label]) => <button type="button" role="radio" aria-checked={supply === value} key={value} className={supply === value ? 'active' : ''} onClick={() => setSupply(value)}>{label}</button>)}
              </div></div>
            </div>}
          </section>

          <section className="ni-card ni-items">
            <div className="ni-items-head"><h3><PackageSearch size={16}/> Items</h3><span>{lines.length} item{lines.length === 1 ? '' : 's'}</span></div>
            <ProductPicker products={products} loading={productsQuery.isLoading} onPick={addProduct} />
            {lines.length === 0 ? <div className={`ni-empty ${attempted ? 'is-error' : ''}`}><PackageSearch size={22}/><b>No items yet</b><span>Search your catalogue above to add products to this invoice.</span></div>
              : <div className="ni-lines">{lines.map((line, index) => {
                const calc = quote?.lines[index]
                const quantity = quantityValue(line.quantity)
                const overStock = quantity !== null && quantity > line.product.stock
                return <div className="ni-line" key={line.key}>
                  <div className="ni-line-top"><div className="ni-line-name"><b>{line.product.name}</b><small>{[line.product.sku, line.product.hsn && `HSN ${line.product.hsn}`, Number.isFinite(line.product.stock) ? `${line.product.stock} ${line.product.unit || 'pc'} in stock` : 'Not in your product list'].filter(Boolean).join(' · ')}</small></div><button className="icon-button" onClick={() => setLines(current => current.filter(item => item.key !== line.key))} aria-label={`Remove ${line.product.name}`}><Trash2 size={16}/></button></div>
                  <div className="ni-line-fields">
                    <label className="ni-field"><span>Qty</span><div className="ni-stepper"><button type="button" aria-label="Decrease quantity" onClick={() => updateLine(line.key, { quantity: String(Math.max(1, (quantity ?? 1) - 1)) })}><Minus size={14}/></button><input inputMode="decimal" value={line.quantity} aria-invalid={quantity === null} onChange={event => updateLine(line.key, { quantity: event.target.value })} /><button type="button" aria-label="Increase quantity" onClick={() => updateLine(line.key, { quantity: String((quantity ?? 0) + 1) })}><Plus size={14}/></button></div></label>
                    <label className="ni-field"><span>Price (₹){line.taxIncluded ? ' incl. GST' : ''}</span><input inputMode="decimal" value={line.price} aria-invalid={rupeesToPaise(line.price) === null} onChange={event => updateLine(line.key, { price: event.target.value })} /></label>
                    <label className="ni-field"><span>Discount %</span><input inputMode="decimal" value={line.discountPercent} placeholder="0" aria-invalid={percentValue(line.discountPercent) === null} onChange={event => updateLine(line.key, { discountPercent: event.target.value })} /></label>
                    <label className="ni-field"><span>GST</span><select value={line.gstRate} onChange={event => updateLine(line.key, { gstRate: Number(event.target.value) })}>{[...new Set([...GST_RATES, line.gstRate])].sort((a, b) => a - b).map(rate => <option key={rate} value={rate}>{rate}%</option>)}</select></label>
                    <div className="ni-line-amount"><span>Amount</span><b>{calc ? money(calc.taxable + calc.tax) : '—'}</b></div>
                  </div>
                  {line.gstRate > 0 && <label className="ni-check"><input type="checkbox" checked={line.taxIncluded} onChange={event => updateLine(line.key, { taxIncluded: event.target.checked })} /> Price includes GST</label>}
                  {overStock && <p className="ni-warn"><AlertTriangle size={14}/> Only {line.product.stock} {line.product.unit || 'pc'} in stock as last synced. The app will not let stock go below zero, so check before saving.</p>}
                </div>
              })}</div>}
          </section>

          <section className="ni-card">
            <label className="ni-field"><span>Notes <em>Optional</em></span><textarea rows={2} value={notes} onChange={event => setNotes(event.target.value)} placeholder="Terms, delivery details or a thank-you note" /></label>
          </section>
        </div>

        <aside className="ni-side">
          <section className="ni-summary">
            <h3>Summary</h3>
            <Row label="Subtotal" value={quote ? money(quote.subtotal) : '—'} />
            {!!quote?.itemDiscount && <Row label="Item discount" value={`− ${money(quote.itemDiscount)}`} />}
            <div className="ni-discount">
              <span>Invoice discount</span>
              <div><select value={discountType} onChange={event => { setDiscountType(event.target.value as typeof discountType); setDiscountValue('') }} aria-label="Invoice discount type"><option value="">None</option><option value="percent">%</option><option value="flat">₹</option></select>
                {discountType && <input inputMode="decimal" value={discountValue} onChange={event => setDiscountValue(event.target.value)} placeholder="0" aria-label="Invoice discount value" aria-invalid={parsedDiscount === null} />}</div>
            </div>
            {!!quote?.invoiceDiscount && <Row label="Discount applied" value={`− ${money(quote.invoiceDiscount)}`} />}
            <Row label="Taxable value" value={quote ? money(quote.taxable) : '—'} />
            {quote && (quote.intraState ? <><Row label="CGST" value={money(quote.cgst)} /><Row label="SGST" value={money(quote.sgst)} /></> : <Row label="IGST" value={money(quote.igst)} />)}
            {!!quote?.roundOff && <Row label="Round off" value={`${quote.roundOff > 0 ? '+' : '−'} ${money(Math.abs(quote.roundOff))}`} />}
            <div className="ni-total"><span>Total</span><b>{money(total)}</b></div>

            <div className="ni-payment">
              <label className="ni-field"><span>Amount received (₹)</span><div className="ni-received"><input inputMode="decimal" value={received} placeholder="0" aria-invalid={receivedPaise === null || (!!quote && (receivedPaise ?? 0) > quote.total)} onChange={event => setReceived(event.target.value)} /><button type="button" onClick={() => setReceived(paiseToInput(total))} disabled={!quote}>Full</button></div></label>
              {(receivedPaise ?? 0) > 0 && <label className="ni-field"><span>Payment mode</span><select value={mode} onChange={event => setMode(event.target.value)}>{PAYMENT_MODES.map(item => <option key={item}>{item}</option>)}</select></label>}
              <div className="ni-balance"><span>{quote ? resolveInvoiceStatus(total, receivedPaise ?? 0) : 'Balance due'}</span><b>{money(Math.max(0, balance))}</b></div>
            </div>
            {stockWarnings.length > 0 && <p className="ni-warn"><AlertTriangle size={14}/> {stockWarnings.length} item{stockWarnings.length === 1 ? '' : 's'} above synced stock.</p>}
            {attempted && problems.length > 0 && <ul className="ni-problems" role="alert">{problems.map(problem => <li key={problem}>{problem}</li>)}</ul>}
            {error && <p className="ni-error" role="alert">{error}</p>}
            <button className="primary-button ni-save" onClick={() => void save()} disabled={saving}>{saving ? <><span className="spinner"/> Saving invoice…</> : `${editing ? 'Update' : 'Save'} invoice · ${money(total)}`}</button>
            <p className="ni-foot">Saved to your shared account. Your phones apply the stock and payment when they next sync.</p>
          </section>
        </aside>
      </div>
    </section>
  </div>
}

function Row({ label, value }: { label: string; value: string }) {
  return <div className="ni-row"><span>{label}</span><b>{value}</b></div>
}

export function ProductPicker({ products, loading, onPick }: { products: Product[]; loading: boolean; onPick: (product: Product) => void }) {
  const [query, setQuery] = useState('')
  const [open, setOpen] = useState(false)
  const [active, setActive] = useState(0)
  const [scanning, setScanning] = useState(false)
  const [scanMiss, setScanMiss] = useState('')
  const [canScan] = useState(cameraScanSupported)
  const wrap = useRef<HTMLDivElement>(null)
  const results = useMemo(() => {
    const value = query.trim().toLowerCase()
    return products.filter(product => !value || [product.name, product.sku, product.itemCode, product.hsn, product.category].filter(Boolean).join(' ').toLowerCase().includes(value)).slice(0, 8)
  }, [products, query])
  useEffect(() => {
    const close = (event: MouseEvent) => { if (!wrap.current?.contains(event.target as Node)) setOpen(false) }
    document.addEventListener('mousedown', close)
    return () => document.removeEventListener('mousedown', close)
  }, [])
  const pick = (product?: Product) => { if (!product) return; onPick(product); setQuery(''); setActive(0); setOpen(false) }
  const byCode = useCallback((code: string) => { const value = code.trim().toLowerCase(); return products.find(product => [product.sku, product.itemCode].some(item => item?.trim().toLowerCase() === value)) }, [products])
  const onScan = useCallback((code: string) => { setScanning(false); const hit = byCode(code); if (hit) { setScanMiss(''); onPick(hit) } else { setScanMiss(code); setQuery(code); setOpen(true) } }, [byCode, onPick])
  const closeScan = useCallback(() => setScanning(false), [])
  return <div className="ni-picker" ref={wrap}>
    <div className="ni-picker-input"><Search size={16}/><input value={query} placeholder={loading ? 'Loading products…' : 'Search products by name, SKU or HSN'} disabled={loading} role="combobox" aria-expanded={open} aria-controls="ni-product-results" aria-label="Search products"
      onFocus={() => setOpen(true)} onChange={event => { setQuery(event.target.value); setOpen(true); setActive(0); setScanMiss('') }}
      onKeyDown={event => {
        if (event.key === 'ArrowDown') { event.preventDefault(); setOpen(true); setActive(value => Math.min(results.length - 1, value + 1)) }
        else if (event.key === 'ArrowUp') { event.preventDefault(); setActive(value => Math.max(0, value - 1)) }
        else if (event.key === 'Enter') { event.preventDefault(); pick((query.trim() && byCode(query)) || results[active]) }
        else if (event.key === 'Escape') { event.stopPropagation(); setOpen(false) }
      }} />{canScan && <button type="button" className="ni-scan" aria-label="Scan barcode with camera" title="Scan barcode" disabled={loading} onClick={() => setScanning(true)}><ScanBarcode size={17}/></button>}</div>
    {scanMiss && <p className="ni-scan-miss" role="status">No product has the code <b>{scanMiss}</b>. Add it as the product’s SKU in Products & inventory.</p>}
    {scanning && <CameraScanner onCode={onScan} onClose={closeScan} />}
    {open && !loading && <ul className="ni-results" id="ni-product-results" role="listbox">
      {results.length === 0 ? <li className="ni-results-empty">{products.length ? 'No matching products' : 'No products yet. Add products in Products & inventory.'}</li>
        : results.map((product, index) => <li key={product.id} role="option" aria-selected={index === active}><button type="button" className={index === active ? 'active' : ''} onMouseEnter={() => setActive(index)} onClick={() => pick(product)}>
          <span><b>{product.name}</b><small>{[product.sku, `${product.stock} ${product.unit || 'pc'} in stock`, `GST ${product.gstRate}%`].filter(Boolean).join(' · ')}</small></span><em>{money(product.salePrice)}</em></button></li>)}
    </ul>}
  </div>
}
