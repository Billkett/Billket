import { useEffect, useRef, useState } from 'react'
import { useQuery } from '@tanstack/react-query'
import { Minus, PackageSearch, Plus, ShoppingCart, Trash2, Truck, X } from 'lucide-react'
import { api, ApiError, businessQueryKey, type Business, type Product } from '../../lib/api'
import { PAYMENT_MODES, rupeesToPaise } from '../../lib/billing'
import { nextPurchaseNumber, purchaseTotals } from '../../lib/purchases'
import type { DraftLine } from '../../lib/documents'
import { indiaToday, newUid, pushRecord, refUid } from '../../lib/sync'
import { ProductPicker } from '../sales/NewInvoice'
import { Sk } from '../../components/Skeleton'
import '../sales/NewInvoice.css'

const GST_RATES = [0, 3, 5, 12, 18, 28]
const currency = new Intl.NumberFormat('en-IN', { style: 'currency', currency: 'INR', maximumFractionDigits: 2 })
const money = (paise: number) => currency.format(paise / 100)
const toInput = (paise: number) => (paise / 100).toFixed(2).replace(/\.00$/, '')
const qty = (value: string) => { const n = Number(value); return Number.isFinite(n) && n > 0 ? n : null }

type Line = { key: string; productUid: string | null; name: string; unit: string; stock?: number; quantity: string; price: string; gstRate: number }
export type PurchasePrefill = { source: string; supplierUid?: string | null; supplierName?: string | null; lines: DraftLine[] }

/**
 * Purchase bill, sent as the record the app's createPurchase queues. Each phone replays it: stock goes up,
 * the purchase price and average cost update, and any amount paid is posted — unless it came from a
 * purchase order, whose stock was already added when the order was saved.
 */
export function PurchaseBuilder({ business, prefill, onClose, onSaved }: { business: Business; prefill?: PurchasePrefill; onClose: () => void; onSaved: (message: string, number: string) => void }) {
  const suppliers = useQuery({ queryKey: businessQueryKey(business.id, 'suppliers'), queryFn: api.suppliers, staleTime: 20_000 })
  const products = useQuery({ queryKey: businessQueryKey(business.id, 'products'), queryFn: api.products, staleTime: 20_000 })
  const expenses = useQuery({ queryKey: businessQueryKey(business.id, 'expenses'), queryFn: api.expenses, staleTime: 20_000 })

  const [number, setNumber] = useState('')
  const [date, setDate] = useState(indiaToday())
  const [supplierId, setSupplierId] = useState('')
  const [lines, setLines] = useState<Line[]>(() => (prefill?.lines ?? []).map(line => ({ key: newUid(), productUid: line.productUid, name: line.name, unit: line.unit ?? 'pc', quantity: String(line.quantity), price: toInput(line.price), gstRate: line.gstRate })))
  const [paid, setPaid] = useState('')
  const [mode, setMode] = useState('Cash')
  const [notes, setNotes] = useState(prefill ? `Converted from ${prefill.source}` : '')
  const [saving, setSaving] = useState(false)
  const [attempted, setAttempted] = useState(false)
  const [error, setError] = useState('')
  const uid = useRef(newUid())

  useEffect(() => {
    const onKey = (event: KeyboardEvent) => { if (event.key === 'Escape' && !saving) onClose() }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [onClose, saving])

  const supplierList = (suppliers.data ?? []).filter(item => !item.inactive)
  const effectiveSupplierId = supplierId || (prefill?.supplierUid ? supplierList.find(item => refUid(business.id, item) === prefill.supplierUid)?.id ?? '' : '')
  const supplier = supplierList.find(item => item.id === effectiveSupplierId)
  const productList = (products.data ?? []).filter(item => !item.inactive)
  const suggested = nextPurchaseNumber(expenses.data ?? [])
  const shownNumber = number || suggested
  const usedNumbers = (expenses.data ?? []).filter(item => item.category === 'Purchase').map(item => /^Purchase (\S+) from/.exec(item.description ?? '')?.[1]?.toLowerCase()).filter(Boolean)

  const parsed = lines.map(line => ({ line, quantity: qty(line.quantity), price: rupeesToPaise(line.price) }))
  const lineErrors = parsed.some(item => item.quantity === null || item.price === null)
  const totals = purchaseTotals(lineErrors ? [] : parsed.map(item => ({ quantity: item.quantity!, price: item.price!, gstRate: item.line.gstRate })))
  const paidPaise = paid.trim() ? rupeesToPaise(paid) : 0

  const problems: string[] = []
  if (!shownNumber.trim()) problems.push('Enter the bill number.')
  else if (usedNumbers.includes(shownNumber.trim().toLowerCase())) problems.push(`Bill number ${shownNumber.trim()} is already used.`)
  if (!lines.length) problems.push('Add at least one item.')
  if (lineErrors) problems.push('Check the quantity and cost on each line.')
  if (paidPaise === null) problems.push('Enter a valid amount paid.')
  else if (paidPaise > totals.total) problems.push('Amount paid cannot be more than the bill total.')

  const addProduct = (product: Product) => {
    const productUid = refUid(business.id, product)
    setLines(current => {
      const found = current.find(line => line.productUid === productUid)
      if (found) return current.map(line => line === found ? { ...line, quantity: String((qty(line.quantity) ?? 0) + 1) } : line)
      return [...current, { key: newUid(), productUid, name: product.name, unit: product.unit || 'pc', stock: product.stock, quantity: '1', price: toInput(product.purchasePrice ? product.purchasePrice : 100), gstRate: product.gstRate }]
    })
  }
  const update = (key: string, patch: Partial<Line>) => setLines(current => current.map(line => line.key === key ? { ...line, ...patch } : line))

  const save = async () => {
    setAttempted(true)
    if (problems.length) return
    setSaving(true)
    setError('')
    const supplierName = supplier?.name ?? 'Direct vendor'
    const amountPaid = paidPaise ?? 0
    const billNumber = shownNumber.trim()
    const cleanNotes = notes.trim() || null
    const paymentMode = amountPaid > 0 ? mode : 'Credit'
    try {
      await pushRecord(business.id, 'purchase', uid.current, {
        id: uid.current, number: billNumber, vendor: supplierName, supplier_uid: supplier ? refUid(business.id, supplier) : null,
        supplierId: supplier ? refUid(business.id, supplier) : null, supplierName, supplier_name: supplierName,
        category: 'Purchase', amount: totals.total, amountPaid, mode: paymentMode, date,
        description: cleanNotes ? `Purchase ${billNumber} from ${supplierName} — ${cleanNotes}` : `Purchase ${billNumber} from ${supplierName}`,
        notes: cleanNotes,
        items: parsed.map(item => ({ product_uid: item.line.productUid, name: item.line.name, quantity: item.quantity, price: item.price, tax: item.line.gstRate, gstRate: item.line.gstRate, unit: item.line.unit })),
        isConvertedFromPO: !!prefill,
      })
      onSaved(`Purchase ${billNumber} saved: ${money(totals.total)} from ${supplierName}.`, billNumber)
    } catch (caught) {
      setError(caught instanceof ApiError ? caught.message : 'The purchase could not be saved. Check your connection and try again — retrying will not create a duplicate.')
      setSaving(false)
    }
  }

  return <div className="ni-backdrop" role="presentation" onMouseDown={event => { if (event.target === event.currentTarget && !saving) onClose() }}>
    <section className="ni-sheet" role="dialog" aria-modal="true" aria-labelledby="pur-title">
      <header className="ni-head">
        <div><span className="ni-kicker"><ShoppingCart size={14}/> {prefill ? `From ${prefill.source}` : 'New purchase'}</span><h2 id="pur-title">{prefill ? 'Convert to purchase bill' : 'Record purchase bill'}</h2></div>
        <button className="icon-button" onClick={onClose} disabled={saving} aria-label="Close"><X size={20}/></button>
      </header>
      <div className="ni-body">
        <div className="ni-main">
          <section className="ni-card"><div className="ni-grid">
            <label className="ni-field"><span>Bill number</span>{expenses.isLoading ? <Sk h={42} r={10} /> : <input value={shownNumber} onChange={event => setNumber(event.target.value)} />}</label>
            <label className="ni-field"><span>Bill date</span><input type="date" value={date} onChange={event => setDate(event.target.value)} /></label>
            <span />
          </div></section>
          <section className="ni-card">
            <h3><Truck size={16}/> Supplier</h3>
            {suppliers.isLoading ? <Sk h={46} r={10} /> : <div className="ni-grid ni-grid-2">
              <label className="ni-field"><span>Supplier</span><select value={effectiveSupplierId} onChange={event => setSupplierId(event.target.value)}><option value="">Direct vendor</option>{supplierList.map(item => <option key={item.id} value={item.id}>{item.name}{item.phone ? ` · ${item.phone}` : ''}</option>)}</select></label>
              {supplier ? <div className="ni-party"><b>{supplier.name}</b><small>{[supplier.phone, supplier.gstin && `GSTIN ${supplier.gstin}`, supplier.city || supplier.state].filter(Boolean).join(' · ') || 'No contact details'}</small></div> : <span />}
            </div>}
          </section>
          <section className="ni-card ni-items">
            <div className="ni-items-head"><h3><PackageSearch size={16}/> Items</h3><span>{lines.length} item{lines.length === 1 ? '' : 's'}</span></div>
            <ProductPicker products={productList} loading={products.isLoading} onPick={addProduct} />
            {lines.length === 0 ? <div className={`ni-empty ${attempted ? 'is-error' : ''}`}><PackageSearch size={22}/><b>No items yet</b><span>Search your products above. Stock goes up on every phone when the bill syncs.</span></div>
              : <div className="ni-lines">{lines.map(line => {
                const quantity = qty(line.quantity)
                const price = rupeesToPaise(line.price)
                const amount = quantity && price !== null ? purchaseTotals([{ quantity, price, gstRate: line.gstRate }]).total : null
                return <div className="ni-line" key={line.key}>
                  <div className="ni-line-top"><div className="ni-line-name"><b>{line.name}</b><small>{line.stock !== undefined ? `${line.stock} ${line.unit} in stock · +${quantity ?? 0} on save` : line.unit}</small></div><button className="icon-button" onClick={() => setLines(current => current.filter(item => item.key !== line.key))} aria-label={`Remove ${line.name}`}><Trash2 size={16}/></button></div>
                  <div className="ni-line-fields" style={{ gridTemplateColumns: '132px minmax(0, 1fr) 86px minmax(100px, auto)' }}>
                    <label className="ni-field"><span>Qty</span><div className="ni-stepper"><button type="button" aria-label="Decrease quantity" onClick={() => update(line.key, { quantity: String(Math.max(1, (quantity ?? 1) - 1)) })}><Minus size={14}/></button><input inputMode="decimal" value={line.quantity} aria-invalid={quantity === null} onChange={event => update(line.key, { quantity: event.target.value })} /><button type="button" aria-label="Increase quantity" onClick={() => update(line.key, { quantity: String((quantity ?? 0) + 1) })}><Plus size={14}/></button></div></label>
                    <label className="ni-field"><span>Cost per unit (₹, excl. GST)</span><input inputMode="decimal" value={line.price} aria-invalid={price === null} onChange={event => update(line.key, { price: event.target.value })} /></label>
                    <label className="ni-field"><span>GST</span><select value={line.gstRate} onChange={event => update(line.key, { gstRate: Number(event.target.value) })}>{[...new Set([...GST_RATES, line.gstRate])].sort((a, b) => a - b).map(rate => <option key={rate} value={rate}>{rate}%</option>)}</select></label>
                    <div className="ni-line-amount"><span>Amount</span><b>{amount !== null ? money(amount) : '—'}</b></div>
                  </div>
                </div>
              })}</div>}
          </section>
          <section className="ni-card"><label className="ni-field"><span>Notes <em>Optional</em></span><textarea rows={2} value={notes} onChange={event => setNotes(event.target.value)} /></label></section>
        </div>
        <aside className="ni-side"><section className="ni-summary">
          <h3>Summary</h3>
          <div className="ni-row"><span>Items value</span><b>{money(totals.subtotal)}</b></div>
          <div className="ni-row"><span>GST (input credit)</span><b>{money(totals.tax)}</b></div>
          <div className="ni-total"><span>Bill total</span><b>{money(totals.total)}</b></div>
          <div className="ni-payment">
            <label className="ni-field"><span>Amount paid (₹)</span><div className="ni-received"><input inputMode="decimal" value={paid} placeholder="0" aria-invalid={paidPaise === null || (paidPaise ?? 0) > totals.total} onChange={event => setPaid(event.target.value)} /><button type="button" onClick={() => setPaid(toInput(totals.total))} disabled={!totals.total}>Full</button></div></label>
            {(paidPaise ?? 0) > 0 && <label className="ni-field"><span>Paid by</span><select value={mode} onChange={event => setMode(event.target.value)}>{PAYMENT_MODES.filter(item => item !== 'Credit').map(item => <option key={item}>{item}</option>)}</select></label>}
            <div className="ni-balance"><span>Balance to pay</span><b>{money(Math.max(0, totals.total - (paidPaise ?? 0)))}</b></div>
          </div>
          {attempted && problems.length > 0 && <ul className="ni-problems" role="alert">{problems.map(problem => <li key={problem}>{problem}</li>)}</ul>}
          {error && <p className="ni-error" role="alert">{error}</p>}
          <button className="primary-button ni-save" onClick={() => void save()} disabled={saving}>{saving ? <><span className="spinner"/> Saving…</> : `Save purchase · ${money(totals.total)}`}</button>
          <p className="ni-foot">Your phones add the stock and payment on their next sync.</p>
        </section></aside>
      </div>
    </section>
  </div>
}
