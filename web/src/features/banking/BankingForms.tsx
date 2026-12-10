import { useState } from 'react'
import { ArrowLeftRight, Banknote, CheckCircle2, Landmark, XCircle } from 'lucide-react'
import { ApiError, type BankAccount, type Cheque, type Party } from '../../lib/api'
import { chequeLedgerEffect } from '../../lib/banking'
import { indiaToday, newUid, pushRecord, refUid } from '../../lib/sync'
import { Field, FormDialog } from '../../components/FormDialog'

const toPaise = (value: string) => Math.round((Number(value.replace(/[,₹\s]/g, '')) || 0) * 100)
const rupeeText = (paise?: number) => paise ? (paise / 100).toFixed(2) : ''
const IFSC = /^[A-Z]{4}0[A-Z0-9]{6}$/
const failure = (caught: unknown) => caught instanceof ApiError ? caught.message : 'Could not save. Check your connection and try again.'

/** The app's upsertBankAccount record. */
export function BankAccountForm({ businessId, account, onClose, onSaved }: { businessId: string; account?: BankAccount; onClose: () => void; onSaved: (message: string) => void }) {
  const [form, setForm] = useState({ bankName: account?.bankName ?? '', accountName: account?.accountName ?? '', accountNumber: account?.accountNumber ?? '', ifsc: account?.ifsc ?? '', accountType: account?.accountType ?? 'Current', opening: rupeeText(account?.openingBalance) })
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [attempted, setAttempted] = useState(false)
  const set = (key: keyof typeof form, value: string) => setForm(current => ({ ...current, [key]: value }))
  const errors = {
    bankName: !form.bankName.trim() ? 'Enter the bank name' : '',
    accountNumber: form.accountNumber.trim() && !/^\d{6,18}$/.test(form.accountNumber.trim()) ? 'Account number is 6 to 18 digits' : '',
    ifsc: form.ifsc.trim() && !IFSC.test(form.ifsc.trim().toUpperCase()) ? 'IFSC looks like HDFC0001234' : '',
  }
  const save = async (inactive = account?.inactive ?? false) => {
    setAttempted(true)
    if (Object.values(errors).some(Boolean)) return
    setBusy(true); setError('')
    const uid = account ? refUid(businessId, account) : newUid()
    try {
      await pushRecord(businessId, 'bank_account', uid, { bank_name: form.bankName.trim(), account_name: form.accountName.trim() || null, account_number: form.accountNumber.trim() || null, ifsc: form.ifsc.trim().toUpperCase() || null, account_type: form.accountType, opening_balance: toPaise(form.opening), inactive: inactive ? 1 : 0 }, 'upsert')
      onSaved(account ? (inactive !== !!account.inactive ? `${form.bankName} ${inactive ? 'deactivated' : 'reactivated'}.` : `${form.bankName} updated.`) : `${form.bankName} added.`)
    } catch (caught) { setError(failure(caught)); setBusy(false) }
  }
  const err = (key: keyof typeof errors) => attempted ? errors[key] || undefined : undefined
  return <FormDialog title={account ? 'Edit bank account' : 'Add bank account'} kicker="BANKING" icon={<Landmark size={18}/>} busy={busy} error={error} submitLabel={account ? 'Save changes' : 'Add account'} onClose={onClose} onSubmit={() => void save()}
    footerNote={account ? <button type="button" className="text-button" disabled={busy} onClick={() => void save(!account.inactive)}>{account.inactive ? 'Reactivate account' : 'Deactivate account'}</button> : undefined}>
    <div className="fd-grid">
      <Field label="Bank name" error={err('bankName')}><input value={form.bankName} onChange={event => set('bankName', event.target.value)} placeholder="e.g. HDFC Bank" autoFocus /></Field>
      <Field label="Account holder" optional><input value={form.accountName} onChange={event => set('accountName', event.target.value)} placeholder="Name on the account" /></Field>
      <Field label="Account number" optional error={err('accountNumber')}><input value={form.accountNumber} inputMode="numeric" onChange={event => set('accountNumber', event.target.value.replace(/\D/g, '').slice(0, 18))} /></Field>
      <Field label="IFSC" optional error={err('ifsc')}><input value={form.ifsc} onChange={event => set('ifsc', event.target.value.toUpperCase().slice(0, 11))} placeholder="HDFC0001234" /></Field>
      <Field label="Account type"><select value={form.accountType} onChange={event => set('accountType', event.target.value)}>{['Current', 'Savings', 'Overdraft', 'Cash Credit'].map(type => <option key={type}>{type}</option>)}</select></Field>
      <Field label="Opening balance (₹)" optional hint="Balance on the day you start using Billket"><input value={form.opening} inputMode="decimal" onChange={event => set('opening', event.target.value.replace(/[^\d.]/g, ''))} placeholder="0.00" /></Field>
    </div>
  </FormDialog>
}

/** The app's upsertCheque record: a cheque received from a customer or given to a supplier. */
export function ChequeForm({ businessId, accounts, customers, suppliers, onClose, onSaved }: { businessId: string; accounts: BankAccount[]; customers: Party[]; suppliers: Party[]; onClose: () => void; onSaved: (message: string) => void }) {
  const [form, setForm] = useState({ type: 'inward', partyId: '', partyName: '', number: '', bankName: '', amount: '', date: indiaToday(), accountId: accounts.find(item => !item.inactive)?.id ?? '', notes: '' })
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [attempted, setAttempted] = useState(false)
  const set = (key: keyof typeof form, value: string) => setForm(current => ({ ...current, [key]: value }))
  const parties = form.type === 'inward' ? customers : suppliers
  const party = parties.find(item => item.id === form.partyId)
  const errors = {
    party: !party && !form.partyName.trim() ? `Choose the ${form.type === 'inward' ? 'customer' : 'supplier'}` : '',
    number: !/^\d{6}$/.test(form.number.trim()) ? 'Cheque number is 6 digits' : '',
    amount: toPaise(form.amount) <= 0 ? 'Enter the amount' : '',
  }
  const save = async () => {
    setAttempted(true)
    if (Object.values(errors).some(Boolean)) return
    setBusy(true); setError('')
    const account = accounts.find(item => item.id === form.accountId)
    try {
      await pushRecord(businessId, 'cheque', newUid(), {
        cheque_number: form.number.trim(), bank_name: form.bankName.trim() || null, bank_account_uid: account ? refUid(businessId, account) : null,
        party_type: form.type === 'inward' ? 'customer' : 'supplier', party_uid: party ? refUid(businessId, party) : null, party_name: party?.name ?? form.partyName.trim(),
        amount: toPaise(form.amount), date: form.date, type: form.type, status: 'Pending', notes: form.notes.trim() || null,
      }, 'upsert')
      onSaved(`Cheque ${form.number.trim()} recorded as pending.`)
    } catch (caught) { setError(failure(caught)); setBusy(false) }
  }
  const err = (key: keyof typeof errors) => attempted ? errors[key] || undefined : undefined
  return <FormDialog title="Record cheque" kicker="CHEQUE REGISTER" icon={<Banknote size={18}/>} busy={busy} error={error} submitLabel="Record cheque" onClose={onClose} onSubmit={() => void save()}>
    <div className="bk-seg" role="radiogroup" aria-label="Cheque direction">{[['inward', 'Received from customer'], ['outward', 'Given to supplier']].map(([value, label]) => <button type="button" role="radio" aria-checked={form.type === value} key={value} className={form.type === value ? 'active' : ''} onClick={() => setForm(current => ({ ...current, type: value, partyId: '', partyName: '' }))}>{label}</button>)}</div>
    <div className="fd-grid">
      <Field label={form.type === 'inward' ? 'Customer' : 'Supplier'} error={err('party')} full><select value={form.partyId} onChange={event => set('partyId', event.target.value)}><option value="">Choose…</option>{parties.filter(item => !item.inactive).map(item => <option key={item.id} value={item.id}>{item.name}</option>)}<option value="__other">Someone else…</option></select></Field>
      {form.partyId === '__other' && <Field label="Name" full><input value={form.partyName} onChange={event => set('partyName', event.target.value)} /></Field>}
      <Field label="Cheque number" error={err('number')}><input value={form.number} inputMode="numeric" onChange={event => set('number', event.target.value.replace(/\D/g, '').slice(0, 6))} placeholder="6 digits" /></Field>
      <Field label="Amount (₹)" error={err('amount')}><input value={form.amount} inputMode="decimal" onChange={event => set('amount', event.target.value.replace(/[^\d.]/g, ''))} placeholder="0.00" /></Field>
      <Field label="Cheque date"><input type="date" value={form.date} onChange={event => set('date', event.target.value)} /></Field>
      <Field label="Drawn on bank" optional><input value={form.bankName} onChange={event => set('bankName', event.target.value)} placeholder="Bank printed on the cheque" /></Field>
      <Field label={form.type === 'inward' ? 'Deposit into' : 'Paid from'} optional full><select value={form.accountId} onChange={event => set('accountId', event.target.value)}><option value="">Bank (not chosen)</option>{accounts.filter(item => !item.inactive).map(item => <option key={item.id} value={item.id}>{item.bankName}{item.accountNumber ? ` · ${item.accountNumber.slice(-4)}` : ''}</option>)}</select></Field>
      <Field label="Notes" optional full><input value={form.notes} onChange={event => set('notes', event.target.value)} /></Field>
    </div>
  </FormDialog>
}

/** The app's updateChequeStatus: clearing or bouncing posts the same ledger entries on every phone. */
export function ChequeStatusForm({ businessId, cheque, action, accounts, onClose, onSaved }: { businessId: string; cheque: Cheque; action: 'clear' | 'bounce'; accounts: BankAccount[]; onClose: () => void; onSaved: (message: string) => void }) {
  const [date, setDate] = useState(indiaToday())
  const [reason, setReason] = useState('Insufficient funds')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const next = action === 'clear' ? 'Cleared' : 'Bounced'
  const save = async () => {
    setBusy(true); setError('')
    const effect = chequeLedgerEffect(cheque.status, next)
    const account = accounts.find(item => item.id === cheque.bankAccountId)
    try {
      await pushRecord(businessId, 'cheque', refUid(businessId, cheque), {
        cheque_number: cheque.chequeNumber, amount: cheque.amount, type: cheque.type, party_type: cheque.partyType, party_name: cheque.partyName, date: cheque.date.slice(0, 10),
        ...(account ? { bank_account_uid: refUid(businessId, account) } : {}), status: next,
        ...(action === 'clear' ? { clearing_date: date } : { bounce_reason: reason.trim() || 'Insufficient funds' }), ...(effect ? { _ledger: effect } : {}),
      }, 'upsert')
      onSaved(`Cheque ${cheque.chequeNumber} marked ${next.toLowerCase()}.`)
    } catch (caught) { setError(failure(caught)); setBusy(false) }
  }
  return <FormDialog title={action === 'clear' ? 'Mark cheque cleared' : 'Mark cheque bounced'} kicker={`CHEQUE ${cheque.chequeNumber}`} icon={action === 'clear' ? <CheckCircle2 size={18}/> : <XCircle size={18}/>} busy={busy} error={error} danger={action === 'bounce'} submitLabel={action === 'clear' ? 'Mark cleared' : 'Mark bounced'} onClose={onClose} onSubmit={() => void save()}>
    <p className="bk-dialog-text">{cheque.partyName || 'Party'} · ₹{(cheque.amount / 100).toLocaleString('en-IN', { minimumFractionDigits: 2 })}. {action === 'clear' ? (['inward', 'in'].includes(cheque.type.toLowerCase()) ? 'The money is added to the bank and the customer’s balance goes down.' : 'The money leaves the bank and the supplier’s balance goes down.') : cheque.status.toLowerCase() === 'cleared' ? 'The clearing is reversed: the bank and the party balance go back.' : 'The cheque never cleared, so balances do not change.'}</p>
    {action === 'clear' ? <Field label="Cleared on"><input type="date" value={date} max={indiaToday()} onChange={event => setDate(event.target.value)} /></Field>
      : <Field label="Reason"><select value={reason} onChange={event => setReason(event.target.value)}>{['Insufficient funds', 'Signature mismatch', 'Payment stopped by drawer', 'Account closed', 'Cheque expired', 'Other'].map(item => <option key={item}>{item}</option>)}</select></Field>}
  </FormDialog>
}

/** The app's recordTransfer / recordBankTransfer, sent as a txn_transfer record. */
export function TransferForm({ businessId, accounts, cash, onClose, onSaved }: { businessId: string; accounts: BankAccount[]; cash: number; onClose: () => void; onSaved: (message: string) => void }) {
  const active = accounts.filter(item => !item.inactive)
  const [form, setForm] = useState({ from: 'cash', to: active[0] ? `bank:${active[0].id}` : '', amount: '', date: indiaToday(), note: '' })
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [attempted, setAttempted] = useState(false)
  const set = (key: keyof typeof form, value: string) => setForm(current => ({ ...current, [key]: value }))
  const options = [{ value: 'cash', label: `Cash in hand` }, ...active.map(item => ({ value: `bank:${item.id}`, label: `${item.bankName}${item.accountNumber ? ` · ${item.accountNumber.slice(-4)}` : ''}` }))]
  const errors = { to: !form.to || form.to === form.from ? 'Choose a different account to move money to' : '', amount: toPaise(form.amount) <= 0 ? 'Enter the amount' : '' }
  const save = async () => {
    setAttempted(true)
    if (Object.values(errors).some(Boolean)) return
    setBusy(true); setError('')
    const bank = (ref: string) => { const account = active.find(item => `bank:${item.id}` === ref); return account ? refUid(businessId, account) : null }
    const ref = (value: string) => value === 'cash' ? 'cash' : `bank:${bank(value)}`
    const uid = newUid()
    try {
      await pushRecord(businessId, 'txn_transfer', uid, { kind: form.from !== 'cash' && form.to !== 'cash' ? 'bank' : 'generic', from_account: ref(form.from), to_account: ref(form.to), from_bank_uid: bank(form.from), to_bank_uid: bank(form.to), amount: toPaise(form.amount), date: form.date, note: form.note.trim() || null }, 'create')
      onSaved(`₹${form.amount} moved from ${options.find(item => item.value === form.from)?.label} to ${options.find(item => item.value === form.to)?.label}.`)
    } catch (caught) { setError(failure(caught)); setBusy(false) }
  }
  const err = (key: keyof typeof errors) => attempted ? errors[key] || undefined : undefined
  return <FormDialog title="Move money" kicker="CASH & BANK TRANSFER" icon={<ArrowLeftRight size={18}/>} busy={busy} error={error} submitLabel="Record transfer" onClose={onClose} onSubmit={() => void save()}
    footerNote={form.from === 'cash' && toPaise(form.amount) > cash ? 'This is more than the cash in hand.' : undefined}>
    <div className="fd-grid">
      <Field label="From"><select value={form.from} onChange={event => set('from', event.target.value)}>{options.map(item => <option key={item.value} value={item.value}>{item.label}</option>)}</select></Field>
      <Field label="To" error={err('to')}><select value={form.to} onChange={event => set('to', event.target.value)}><option value="">Choose…</option>{options.map(item => <option key={item.value} value={item.value}>{item.label}</option>)}</select></Field>
      <Field label="Amount (₹)" error={err('amount')}><input value={form.amount} inputMode="decimal" onChange={event => set('amount', event.target.value.replace(/[^\d.]/g, ''))} placeholder="0.00" autoFocus /></Field>
      <Field label="Date"><input type="date" value={form.date} max={indiaToday()} onChange={event => set('date', event.target.value)} /></Field>
      <Field label="Note" optional full><input value={form.note} onChange={event => set('note', event.target.value)} placeholder="e.g. Cash deposited at branch" /></Field>
    </div>
  </FormDialog>
}
