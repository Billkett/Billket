import { useRef, useState } from 'react'
import { useQuery } from '@tanstack/react-query'
import { ArrowDownLeft, ArrowUpRight, Info } from 'lucide-react'
import { api, ApiError, businessQueryKey, type Invoice, type Party } from '../../lib/api'
import { PAYMENT_MODES, rupeesToPaise } from '../../lib/billing'
import { allocate, invoiceBalances } from '../../lib/ledger'
import { indiaToday, newUid, pushRecord, refUid } from '../../lib/sync'
import { Field, FormDialog } from '../../components/FormDialog'
import { Sk } from '../../components/Skeleton'

const WALK_IN = '__walk_in__'
const currency = new Intl.NumberFormat('en-IN', { style: 'currency', currency: 'INR', maximumFractionDigits: 2 })
const money = (paise: number) => currency.format(paise / 100)
const toInput = (paise: number) => (paise % 100 === 0 ? String(paise / 100) : (paise / 100).toFixed(2))
const shortDate = (value: string) => { const d = new Date(value); return Number.isNaN(d.getTime()) ? value : d.toLocaleDateString('en-IN', { day: '2-digit', month: 'short', year: 'numeric' }) }

/**
 * Payment in (from a customer, settling chosen bills) or payment out (to a supplier).
 * Sends the record the app's recordPayment queues, with `allocations` so every phone splits it the same way.
 */
export function PaymentForm({ businessId, direction, initialPartyId, initialInvoiceId, onClose, onSaved }: {
  businessId: string; direction: 'in' | 'out'; initialPartyId?: string; initialInvoiceId?: string; onClose: () => void; onSaved: (message: string) => void
}) {
  const isIn = direction === 'in'
  const parties = useQuery({ queryKey: businessQueryKey(businessId, isIn ? 'customers' : 'suppliers'), queryFn: isIn ? api.customers : api.suppliers, staleTime: 20_000 })
  const invoices = useQuery({ queryKey: businessQueryKey(businessId, 'invoices'), queryFn: api.invoices, staleTime: 20_000, enabled: isIn })
  const payments = useQuery({ queryKey: businessQueryKey(businessId, 'payments'), queryFn: api.payments, staleTime: 20_000, enabled: isIn })

  const initialInvoice = invoices.data?.find(invoice => invoice.id === initialInvoiceId)
  const [partyId, setPartyId] = useState(initialPartyId ?? '')
  const [selected, setSelected] = useState<string[]>(initialInvoiceId ? [initialInvoiceId] : [])
  const [amount, setAmount] = useState('')
  const [amountTouched, setAmountTouched] = useState(false)
  const [mode, setMode] = useState('Cash')
  const [date, setDate] = useState(indiaToday())
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState('')
  const [attempted, setAttempted] = useState(false)
  const uid = useRef(newUid())

  const activeParties = (parties.data ?? []).filter(party => !party.inactive)
  const effectivePartyId = partyId || (initialInvoice ? initialInvoice.customerId ? activeParties.find(p => p.id === initialInvoice.customerId)?.id ?? WALK_IN : WALK_IN : '')
  const party: Party | undefined = activeParties.find(item => item.id === effectivePartyId)
  const isWalkIn = isIn && effectivePartyId === WALK_IN

  const balances = invoiceBalances(invoices.data ?? [], payments.data ?? [])
  const unpaid: (Invoice & { outstanding: number })[] = !isIn || !effectivePartyId ? [] : (invoices.data ?? [])
      .filter(invoice => isWalkIn ? !invoice.customerId : invoice.customerId === effectivePartyId || (!invoice.customerId && !!party && invoice.customerName === party.name))
      .map(invoice => ({ ...invoice, outstanding: balances.get(invoice.id)?.outstanding ?? 0 }))
      .filter(invoice => invoice.outstanding > 0)
      .sort((a, b) => a.date.localeCompare(b.date))

  const selectedBills = selected.map(id => unpaid.find(bill => bill.id === id)).filter((bill): bill is Invoice & { outstanding: number } => !!bill)
  const selectedTotal = selectedBills.reduce((sum, bill) => sum + bill.outstanding, 0)
  // Like the app: the amount follows the bills you tick until you type your own.
  const shownAmount = amountTouched ? amount : selectedTotal > 0 ? toInput(selectedTotal) : unpaid.length === 1 && !selected.length && !attempted ? toInput(unpaid[0].outstanding) : amount
  const effectiveSelected = !amountTouched && !selected.length && unpaid.length === 1 ? [unpaid[0]] : selectedBills
  const paise = rupeesToPaise(shownAmount)
  const split = paise ? allocate(paise, effectiveSelected) : { allocations: [], advance: 0 }

  const partyError = !effectivePartyId ? (isIn ? 'Select a customer' : 'Select a supplier') : ''
  const amountError = !paise || paise <= 0 ? 'Enter a valid amount' : ''

  const toggle = (id: string) => setSelected(current => current.includes(id) ? current.filter(item => item !== id) : [...current, id])

  const save = async () => {
    setAttempted(true)
    if (partyError || amountError || !paise) return
    setSaving(true)
    setError('')
    const partyName = party?.name ?? (isWalkIn ? 'Walk-in customer' : null)
    const allocations = split.allocations.map(item => { const bill = unpaid.find(b => b.id === item.id)!; return { invoice_uid: refUid(businessId, bill), invoice_number: bill.number, amount: item.amount } })
    const last = allocations.at(-1)
    const partyType = isIn ? 'customer' : 'supplier'
    const partyUid = party ? refUid(businessId, party) : null
    try {
      await pushRecord(businessId, 'payment', uid.current, {
        id: uid.current,
        party_type: partyType, partyType,
        party_uid: partyUid, partyUid, party_id: partyUid, partyId: partyUid,
        party_name: partyName, partyName,
        amount: paise, mode, date,
        type: isIn ? 'in' : 'out',
        reference: 'receipt',
        invoice_uid: last?.invoice_uid ?? null, invoice_number: last?.invoice_number ?? null, invoiceNumber: last?.invoice_number ?? null,
        allocations,
      })
      onSaved(`${isIn ? 'Payment received' : 'Payment made'}: ${money(paise)} ${isIn ? 'from' : 'to'} ${partyName}.`)
    } catch (caught) {
      setError(caught instanceof ApiError ? caught.message : 'The payment could not be saved. Check your connection and try again — retrying will not record it twice.')
      setSaving(false)
    }
  }

  const loading = parties.isLoading || (isIn && (invoices.isLoading || payments.isLoading))
  return <FormDialog title={isIn ? 'Record payment in' : 'Record payment out'} kicker={isIn ? 'Money in' : 'Money out'} icon={isIn ? <ArrowDownLeft size={14}/> : <ArrowUpRight size={14}/>} busy={saving} error={error}
    submitLabel={paise ? `Save · ${money(paise)}` : 'Save payment'} onClose={onClose} onSubmit={() => void save()} width={600}
    footerNote="Your phones add this payment on their next sync.">
    {loading ? <><Sk h={64} r={10} /><Sk h={64} r={10} /></> : <>
      <Field label={isIn ? 'Customer' : 'Supplier'} error={attempted ? partyError : undefined} full>
        <select value={effectivePartyId} onChange={event => { setPartyId(event.target.value); setSelected([]); setAmount(''); setAmountTouched(false) }}>
          <option value="">{isIn ? 'Select a customer' : 'Select a supplier'}</option>
          {isIn && <option value={WALK_IN}>Walk-in customer</option>}
          {activeParties.map(item => <option key={item.id} value={item.id}>{item.name}{item.phone ? ` · ${item.phone}` : ''}</option>)}
        </select>
      </Field>
      {isIn && effectivePartyId && <>
        <div className="fd-section-title">Settle bills</div>
        {unpaid.length === 0 ? <div className="fd-empty">No outstanding invoices — this payment will be recorded as an advance.</div>
          : <div className="fd-bills">{unpaid.map(bill => {
            const checked = selected.includes(bill.id) || (effectiveSelected.length === 1 && effectiveSelected[0].id === bill.id && !selected.length)
            return <label key={bill.id} className={`fd-bill ${checked ? 'is-selected' : ''}`}><input type="checkbox" checked={checked} onChange={() => toggle(bill.id)} /><span><b>{bill.number}</b><small>{shortDate(bill.date)} · outstanding {money(bill.outstanding)}</small></span><em>{money(bill.outstanding)}</em></label>
          })}</div>}
      </>}
      <Field label="Amount" error={attempted ? amountError : undefined}>
        <div className="fd-amount"><i>₹</i><input inputMode="decimal" value={shownAmount} placeholder="0" onChange={event => { setAmount(event.target.value); setAmountTouched(true) }} /></div>
      </Field>
      <Field label="Payment mode"><select value={mode} onChange={event => setMode(event.target.value)}>{PAYMENT_MODES.filter(item => item !== 'Credit').map(item => <option key={item}>{item}</option>)}</select></Field>
      <Field label="Date"><input type="date" value={date} max={indiaToday()} onChange={event => setDate(event.target.value)} /></Field>
      {isIn && paise && paise > 0 && effectivePartyId ? <div className="fd-callout"><Info size={15}/><span>{split.allocations.length
        ? <>Settles {split.allocations.map(item => `${unpaid.find(b => b.id === item.id)?.number} (${money(item.amount)})`).join(', ')}{split.advance > 0 ? `; ${money(split.advance)} kept as advance` : ''}.</>
        : <>Recorded as an advance from {party?.name ?? 'the walk-in customer'}.</>}</span></div> : null}
    </>}
  </FormDialog>
}
