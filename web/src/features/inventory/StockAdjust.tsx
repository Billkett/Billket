import { useRef, useState } from 'react'
import { SlidersHorizontal } from 'lucide-react'
import { ApiError, type Product } from '../../lib/api'
import { pushBusinessChanges, refUid } from '../../lib/sync'
import { Field, FormDialog, Segmented } from '../../components/FormDialog'
import { toPaise } from './productView'

type Mode = 'add' | 'reduce' | 'set'
const MODES = [['add', 'Add stock'], ['reduce', 'Reduce stock'], ['set', 'Set count']] as const
// The same reasons as the app's stock adjustment sheet.
const REASONS: Record<Mode, string[]> = {
  add: ['Stock Received', 'Surplus Found', 'Customer Return', 'Correction', 'Other'],
  reduce: ['Damaged / Broken', 'Expired', 'Theft / Lost', 'Internal Use', 'Correction', 'Other'],
  set: ['Physical Audit', 'Stocktake Count', 'Correction'],
}
const qty = (value: number) => Number.isInteger(value) ? value.toLocaleString('en-IN') : value.toLocaleString('en-IN', { maximumFractionDigits: 3 })

/**
 * Stock change in the app's format (Repository.adjustStock): the product record with the new figures and
 * _stockDelta, which each phone adds to its own stock. A count also sends _stockSet, which phones take as
 * the exact figure. New purchase price updates the average cost the same way the app does.
 */
export function StockAdjust({ businessId, product, onClose, onSaved }: { businessId: string; product: Product; onClose: () => void; onSaved: (message: string) => void }) {
  const [mode, setMode] = useState<Mode>('add')
  const [amount, setAmount] = useState('')
  const [reason, setReason] = useState(REASONS.add[0])
  const [note, setNote] = useState('')
  const [cost, setCost] = useState('')
  const [salePrice, setSalePrice] = useState('')
  const [expiry, setExpiry] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [attempted, setAttempted] = useState(false)
  const requestId = useRef(crypto.randomUUID())
  const unit = product.unit || 'pc'
  const entered = Number(amount)
  const valid = amount.trim() !== '' && Number.isFinite(entered) && (mode === 'set' ? entered >= 0 : entered > 0)
  const change = !valid ? 0 : mode === 'add' ? entered : mode === 'reduce' ? -entered : entered - product.stock
  const after = mode === 'set' ? entered : product.stock + change
  const costPaise = cost.trim() ? toPaise(cost) : 0
  const salePaise = salePrice.trim() ? toPaise(salePrice) : 0

  const save = async () => {
    setAttempted(true)
    if (!valid || (mode !== 'set' && change === 0)) return
    setBusy(true); setError('')
    const uid = refUid(businessId, product)
    const moveType = mode === 'add' ? 'adjustment_in' : mode === 'reduce' ? 'adjustment_out' : 'stock_audit'
    const payload: Record<string, unknown> = {
      uid, name: product.name, sku: product.sku ?? undefined, stock: after, _stockDelta: change,
      moveType, reason: [reason, note.trim()].filter(Boolean).join(' — '), originDevice: 'web', updatedAt: new Date().toISOString(),
    }
    if (mode === 'set') payload._stockSet = entered
    if (salePaise > 0) payload.sale_price = salePaise
    if (costPaise > 0) {
      payload.purchase_price = costPaise
      if (change > 0) {
        const oldStock = Math.max(product.stock, 0)
        const oldCost = oldStock * ((product.costAverage ?? 0) > 0 ? product.costAverage! : product.purchasePrice ?? 0)
        const total = oldStock + change
        if (total > 0) payload.cost_average = Math.round((oldCost + Math.round(change * costPaise)) / total)
      }
    }
    if (expiry) payload.expiry_date = expiry
    try {
      await pushBusinessChanges([{ businessId, entity: 'product', entityId: uid, op: 'upsert', payload, idempotencyKey: `web#stock#${requestId.current}` }])
      onSaved(`${product.name}: ${change >= 0 ? '+' : '−'}${qty(Math.abs(change))} ${unit}. Now ${qty(after)} ${unit} in stock.`)
    } catch (caught) { setError(caught instanceof ApiError ? caught.message : 'Could not update stock. Check your connection and try again.'); setBusy(false) }
  }

  return <FormDialog title="Adjust stock" kicker={product.name} icon={<SlidersHorizontal size={14}/>} width={520} busy={busy} busyLabel="Updating…" error={error} submitLabel="Update stock" onClose={onClose} onSubmit={() => void save()}
    footerNote={`In stock now: ${qty(product.stock)} ${unit}`}>
    <div className="fd-full"><Segmented label="Adjustment" value={mode} options={MODES} onChange={next => { setMode(next); setReason(REASONS[next][0]) }} /></div>
    <Field label={mode === 'set' ? `Counted quantity (${unit})` : `Quantity (${unit})`} error={attempted && !valid ? 'Enter a valid quantity' : undefined}
      hint={valid ? `${qty(product.stock)} → ${qty(after)} ${unit}` : undefined}><input autoFocus inputMode="decimal" type="number" min="0" step="any" value={amount} onChange={event => setAmount(event.target.value)} placeholder="0" /></Field>
    <Field label="Reason"><select value={reason} onChange={event => setReason(event.target.value)}>{REASONS[mode].map(item => <option key={item}>{item}</option>)}</select></Field>
    <Field label="Note" optional full><input value={note} onChange={event => setNote(event.target.value)} placeholder="e.g. Invoice from supplier, batch number" /></Field>
    {mode === 'add' && <>
      <Field label="Purchase price per unit" optional hint="Updates the average cost"><div className="fd-amount"><i>₹</i><input inputMode="decimal" type="number" min="0" step="0.01" value={cost} onChange={event => setCost(event.target.value)} placeholder={product.purchasePrice ? (product.purchasePrice / 100).toFixed(2) : '0.00'} /></div></Field>
      <Field label="New sale price" optional><div className="fd-amount"><i>₹</i><input inputMode="decimal" type="number" min="0" step="0.01" value={salePrice} onChange={event => setSalePrice(event.target.value)} placeholder={(product.salePrice / 100).toFixed(2)} /></div></Field>
      <Field label="Expiry date" optional><input type="date" value={expiry} onChange={event => setExpiry(event.target.value)} /></Field>
    </>}
    {mode === 'reduce' && valid && after < 0 && <div className="fd-callout is-warn">This takes stock below zero ({qty(after)} {unit}).</div>}
  </FormDialog>
}
