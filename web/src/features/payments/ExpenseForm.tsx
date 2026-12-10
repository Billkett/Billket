import { useRef, useState } from 'react'
import { ReceiptText } from 'lucide-react'
import { ApiError } from '../../lib/api'
import { PAYMENT_MODES, rupeesToPaise } from '../../lib/billing'
import { indiaToday, newUid, pushRecord } from '../../lib/sync'
import { Field, FormDialog } from '../../components/FormDialog'

/** Categories offered by the app (app/lib/core/models.dart → expenseCategories). */
const EXPENSE_CATEGORIES = ['Rent', 'Staff Salary', 'Maintenance', 'Salary', 'Repairs', 'Electricity', 'Internet', 'Transport', 'Marketing', 'Packaging', 'Office', 'Bank charges', 'Other', 'Custom']
const currency = new Intl.NumberFormat('en-IN', { style: 'currency', currency: 'INR', maximumFractionDigits: 2 })

/** Same record the app's recordExpense queues; each phone replays it and posts the ledger entries itself. */
export function ExpenseForm({ businessId, onClose, onSaved }: { businessId: string; onClose: () => void; onSaved: (message: string) => void }) {
  const [category, setCategory] = useState('Rent')
  const [custom, setCustom] = useState('')
  const [amount, setAmount] = useState('')
  const [mode, setMode] = useState('Cash')
  const [date, setDate] = useState(indiaToday())
  const [vendor, setVendor] = useState('')
  const [description, setDescription] = useState('')
  const [saving, setSaving] = useState(false)
  const [attempted, setAttempted] = useState(false)
  const [error, setError] = useState('')
  const uid = useRef(newUid())

  const paise = rupeesToPaise(amount)
  const amountError = !paise || paise <= 0 ? 'Enter a valid amount' : ''
  const customError = category === 'Custom' && !custom.trim() ? 'Enter a custom category name' : ''

  const save = async () => {
    setAttempted(true)
    if (amountError || customError || !paise) return
    setSaving(true)
    setError('')
    const finalCategory = category === 'Custom' ? custom.trim() : category
    try {
      await pushRecord(businessId, 'expense', uid.current, {
        id: uid.current, category: finalCategory, amount: paise, mode, date,
        description: description.trim() || null, vendor: vendor.trim() || null,
      })
      onSaved(`Expense saved: ${currency.format(paise / 100)} for ${finalCategory}.`)
    } catch (caught) {
      setError(caught instanceof ApiError ? caught.message : 'The expense could not be saved. Check your connection and try again — retrying will not record it twice.')
      setSaving(false)
    }
  }

  return <FormDialog title="Add expense" kicker="Expense" icon={<ReceiptText size={14}/>} busy={saving} error={error} onClose={onClose} onSubmit={() => void save()}
    submitLabel={paise ? `Save · ${currency.format(paise / 100)}` : 'Save expense'} footerNote="Your phones add this expense on their next sync.">
    <Field label="Category" full={category !== 'Custom'}><select value={category} onChange={event => setCategory(event.target.value)}>{EXPENSE_CATEGORIES.map(item => <option key={item}>{item}</option>)}</select></Field>
    {category === 'Custom' && <Field label="Category name" error={attempted ? customError : undefined}><input value={custom} onChange={event => setCustom(event.target.value)} placeholder="e.g. Stationery" autoFocus /></Field>}
    <Field label="Amount" error={attempted ? amountError : undefined}><div className="fd-amount"><i>₹</i><input inputMode="decimal" value={amount} placeholder="0" onChange={event => setAmount(event.target.value)} /></div></Field>
    <Field label="Paid by"><select value={mode} onChange={event => setMode(event.target.value)}>{PAYMENT_MODES.map(item => <option key={item}>{item}</option>)}</select></Field>
    <Field label="Date"><input type="date" value={date} onChange={event => setDate(event.target.value)} /></Field>
    <Field label="Paid to" optional><input value={vendor} onChange={event => setVendor(event.target.value)} placeholder="Vendor or person" /></Field>
    <Field label="Description" optional full><textarea rows={2} value={description} onChange={event => setDescription(event.target.value)} placeholder="What was this for?" /></Field>
  </FormDialog>
}
