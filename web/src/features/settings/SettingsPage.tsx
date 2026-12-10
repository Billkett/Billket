import { AppLockSettings } from './AppLockSettings'
import { useState, type ReactNode } from 'react'
import { useQueryClient } from '@tanstack/react-query'
import { Building2, CheckCircle2, FileText, Loader2, Receipt, Save, ShieldCheck, UserX, X } from 'lucide-react'
import { ApiError, type Business } from '../../lib/api'
import { STATE_NAMES } from '../../lib/billing'
import { pushRecord } from '../../lib/sync'
import { refreshSyncLog, str, useSyncLog } from '../../lib/syncLog'
import { designFromLog, type BillDesign as BillDesignValues } from '../../lib/billDesign'
import { BillDesign } from './BillDesign'
import { Field } from '../../components/FormDialog'
import { SkeletonList } from '../../components/Skeleton'
import '../../components/FormDialog.css'
import '../sales/SalesPage.css'
import './SettingsPage.css'

/**
 * Business profile, GST and bill settings. Saved as the app's 'business' sync record (the same columns as
 * the phone's businesses table), so the server and every phone take the change. Numbering is left alone.
 */
type Form = Record<'name' | 'owner_name' | 'business_phone' | 'email' | 'website' | 'address' | 'city' | 'state' | 'pin_code' | 'gstin' | 'pan' | 'upi_id' | 'industry' | 'invoice_prefix' | 'quotation_prefix' | 'purchase_prefix' | 'invoice_phone' | 'invoice_email' | 'terms_sales' | 'terms_quotation' | 'terms_purchase' | 'terms_challan' | 'signature_text', string>
  & Record<'tax_registered' | 'composition_scheme' | 'allow_negative_stock' | 'show_payment_qr' | 'show_empty_signature_box', boolean>

const GSTIN = /^\d{2}[A-Z]{5}\d{4}[A-Z][1-9A-Z]Z[0-9A-Z]$/
const PAN = /^[A-Z]{5}\d{4}[A-Z]$/
const flag = (value: unknown, fallback: boolean) => value == null || value === '' ? fallback : value === true || value === 1 || value === '1' || value === 'true'

function initialForm(business: Business, synced: Record<string, unknown>): Form {
  const pick = (key: string, ...fallbacks: unknown[]) => { const value = synced[key]; if (value != null && value !== '') return str(value); for (const f of fallbacks) if (f != null && f !== '') return str(f); return '' }
  return {
    name: pick('name', business.name), owner_name: pick('owner_name', business.ownerName), business_phone: pick('business_phone', business.phone), email: pick('email', business.email),
    website: pick('website', business.website), address: pick('address', business.address), city: pick('city', business.city), state: pick('state', business.state), pin_code: pick('pin_code', business.pinCode),
    gstin: pick('gstin', business.gstin), pan: pick('pan', business.pan), upi_id: pick('upi_id', business.upiId), industry: pick('industry', business.industry),
    invoice_prefix: pick('invoice_prefix', business.invoicePrefix, 'INV'), quotation_prefix: pick('quotation_prefix', 'EST'), purchase_prefix: pick('purchase_prefix', 'PUR'),
    invoice_phone: pick('invoice_phone'), invoice_email: pick('invoice_email'), terms_sales: pick('terms_sales'), terms_quotation: pick('terms_quotation'), terms_purchase: pick('terms_purchase'), terms_challan: pick('terms_challan'), signature_text: pick('signature_text'),
    tax_registered: flag(synced.tax_registered, !!(business.taxRegistered ?? business.gstin)), composition_scheme: flag(synced.composition_scheme, !!business.compositionScheme),
    allow_negative_stock: flag(synced.allow_negative_stock, !!business.allowNegativeStock), show_payment_qr: flag(synced.show_payment_qr, true), show_empty_signature_box: flag(synced.show_empty_signature_box, true),
  }
}

export function SettingsPage({ business, canManageLock = true }: { business: Business; canManageLock?: boolean }) {
  const log = useSyncLog(business.id)
  if (log.isLoading) return <section className="sales-page settings-page"><div className="sales-title-row"><div><div className="eyebrow"><span/> MANAGE</div><h1>Business settings</h1></div></div><SkeletonList label="Loading settings" rows={6} /></section>
  // Last business record any phone (or this browser) saved; it holds the bill settings the server does not keep.
  const synced = (log.data?.records ?? []).filter(record => record.entity === 'business' || record.entity === 'businesses').reduce<Record<string, unknown>>((all, record) => ({ ...all, ...record.data }), {})
  return <SettingsForm business={business} loaded={initialForm(business, synced)} design={designFromLog(log.data?.records)} lock={canManageLock ? <AppLockSettings business={business} records={log.data?.records} /> : null} />
}

function SettingsForm({ business, loaded, design, lock }: { business: Business; loaded: Form; design: BillDesignValues; lock: ReactNode }) {
  const client = useQueryClient()
  // Loaded once; background syncs don't reset what you are typing. After a save, the saved values become the baseline.
  const [initial, setInitial] = useState<Form>(loaded)
  const [form, setForm] = useState<Form>(loaded)
  const [saving, setSaving] = useState(false)
  const [saved, setSaved] = useState('')
  const [error, setError] = useState('')
  const [attempted, setAttempted] = useState(false)
  const set = <K extends keyof Form>(key: K, value: Form[K]) => { setForm(current => ({ ...current, [key]: value })); setSaved('') }
  const changed = (Object.keys(form) as (keyof Form)[]).filter(key => form[key] !== initial[key])
  const gstin = form.gstin.trim().toUpperCase()
  const errors = {
    name: !form.name.trim() ? 'Enter your business name' : '',
    gstin: gstin && !GSTIN.test(gstin) ? 'Enter a valid 15-character GSTIN' : form.tax_registered && !gstin ? 'GST-registered businesses need a GSTIN' : '',
    pan: form.pan.trim() && !PAN.test(form.pan.trim().toUpperCase()) ? 'Enter a valid 10-character PAN' : '',
    pin_code: form.pin_code.trim() && !/^\d{6}$/.test(form.pin_code.trim()) ? 'PIN code is 6 digits' : '',
    business_phone: form.business_phone.trim() && form.business_phone.replace(/\D/g, '').length < 10 ? 'Enter a valid phone number' : '',
    invoice_prefix: !/^[A-Za-z0-9/-]{1,8}$/.test(form.invoice_prefix.trim()) ? 'Use up to 8 letters, numbers, / or -' : '',
    quotation_prefix: !/^[A-Za-z0-9/-]{1,8}$/.test(form.quotation_prefix.trim()) ? 'Use up to 8 letters, numbers, / or -' : '',
    purchase_prefix: !/^[A-Za-z0-9/-]{1,8}$/.test(form.purchase_prefix.trim()) ? 'Use up to 8 letters, numbers, / or -' : '',
  }
  const err = (key: keyof typeof errors) => attempted ? errors[key] || undefined : undefined

  const save = async () => {
    setAttempted(true)
    if (Object.values(errors).some(Boolean) || !changed.length) return
    setSaving(true); setError('')
    const payload: Record<string, unknown> = {}
    for (const key of changed) {
      const value = form[key]
      payload[key] = typeof value === 'boolean' ? (value ? 1 : 0) : ['gstin', 'pan', 'invoice_prefix', 'quotation_prefix', 'purchase_prefix'].includes(key) ? String(value).trim().toUpperCase() : String(value).trim()
    }
    // The server reads these under its own names.
    if ('business_phone' in payload) payload.phone = payload.business_phone
    if ('pin_code' in payload) payload.pin = payload.pin_code
    try {
      await pushRecord(business.id, 'business', `business-${business.id}`, payload, 'update')
      setInitial(form)
      setSaved('Settings saved. Your phones pick them up on their next sync.')
      await Promise.all([client.invalidateQueries({ queryKey: ['businesses'] }), refreshSyncLog(client, business.id)])
    } catch (caught) { setError(caught instanceof ApiError ? caught.message : 'Could not save. Check your connection and try again.') }
    finally { setSaving(false) }
  }

  const text = (key: keyof Form & string, label: string, extra: { optional?: boolean; hint?: string; full?: boolean; upper?: boolean; inputMode?: 'tel' | 'email' | 'numeric' | 'url'; placeholder?: string } = {}) =>
    <Field label={label} optional={extra.optional} hint={extra.hint} full={extra.full} error={key in errors ? err(key as keyof typeof errors) : undefined}>
      <input value={form[key] as string} inputMode={extra.inputMode} placeholder={extra.placeholder} style={extra.upper ? { textTransform: 'uppercase' } : undefined} onChange={event => set(key, event.target.value as never)} />
    </Field>
  const area = (key: keyof Form & string, label: string, placeholder: string) => <Field label={label} optional full><textarea rows={3} value={form[key] as string} placeholder={placeholder} onChange={event => set(key, event.target.value as never)} /></Field>
  const toggle = (key: keyof Form & string, label: string, hint: string) => <label className="set-toggle"><span><b>{label}</b><em>{hint}</em></span><input type="checkbox" role="switch" checked={form[key] as boolean} onChange={event => set(key, event.target.checked as never)} /></label>

  return <section className="sales-page settings-page">
    <div className="sales-title-row"><div><div className="eyebrow"><span/> MANAGE</div><h1>Business settings</h1><p>Your business details, GST registration and what appears on your bills. Changes reach all your phones.</p></div></div>
    {saved && <div className="sales-notice" role="status"><CheckCircle2 size={18}/><span>{saved}</span><button className="icon-button" aria-label="Dismiss" onClick={() => setSaved('')}><X size={16}/></button></div>}
    <form className="set-sections" onSubmit={event => { event.preventDefault(); void save() }} noValidate>
      <section className="set-card"><header><span><Building2 size={18}/></span><div><h2>Business profile</h2><p>Shown at the top of your invoices.</p></div></header>
        <div className="fd-grid">
          {text('name', 'Business name')}{text('owner_name', 'Owner name', { optional: true })}
          {text('business_phone', 'Phone', { optional: true, inputMode: 'tel' })}{text('email', 'Email', { optional: true, inputMode: 'email' })}
          {text('address', 'Address', { optional: true, full: true })}
          {text('city', 'City', { optional: true })}
          <Field label="State" optional><select value={form.state} onChange={event => set('state', event.target.value)}><option value="">Select state</option>{STATE_NAMES.map(state => <option key={state} value={state}>{state}</option>)}</select></Field>
          {text('pin_code', 'PIN code', { optional: true, inputMode: 'numeric' })}{text('website', 'Website', { optional: true, inputMode: 'url' })}
        </div></section>

      <section className="set-card"><header><span><ShieldCheck size={18}/></span><div><h2>GST & tax</h2><p>Decides whether your bills are tax invoices or bills of supply.</p></div></header>
        <div className="set-toggles">{toggle('tax_registered', 'GST registered', 'Charge GST and print your GSTIN on bills')}{form.tax_registered && toggle('composition_scheme', 'Composition scheme', 'Issue bills of supply without charging GST')}</div>
        <div className="fd-grid">{text('gstin', 'GSTIN', { optional: !form.tax_registered, upper: true, placeholder: '22AAAAA0000A1Z5' })}{text('pan', 'PAN', { optional: true, upper: true })}</div></section>

      <section className="set-card"><header><span><Receipt size={18}/></span><div><h2>Bills & numbering</h2><p>Prefixes for new numbers. Numbers already used are never repeated.</p></div></header>
        <div className="fd-grid three">{text('invoice_prefix', 'Invoice prefix', { upper: true })}{text('quotation_prefix', 'Quotation prefix', { upper: true })}{text('purchase_prefix', 'Purchase prefix', { upper: true })}</div>
        <div className="fd-grid">{text('invoice_phone', 'Phone on bills', { optional: true, hint: 'If different from the business phone', inputMode: 'tel' })}{text('invoice_email', 'Email on bills', { optional: true, inputMode: 'email' })}
          {text('upi_id', 'UPI ID for payment QR', { optional: true, placeholder: 'yourshop@upi' })}{text('signature_text', 'Signature label', { optional: true, placeholder: 'Authorised signatory' })}</div>
        <div className="set-toggles">{toggle('show_payment_qr', 'Payment QR on bills', 'Customers scan to pay you by UPI')}{toggle('show_empty_signature_box', 'Signature box', 'Leave space for a signature when there is no signature image')}{toggle('allow_negative_stock', 'Allow selling below zero stock', 'Bills are not blocked when stock runs out')}</div></section>

      <section className="set-card"><header><span><FileText size={18}/></span><div><h2>Terms & conditions</h2><p>Printed at the bottom of each kind of document.</p></div></header>
        <div className="fd-grid">{area('terms_sales', 'Invoices', 'e.g. Goods once sold will not be taken back.')}{area('terms_quotation', 'Quotations', 'e.g. Prices valid for 15 days.')}{area('terms_purchase', 'Purchase orders', 'e.g. Deliver within 7 days.')}{area('terms_challan', 'Delivery challans', 'e.g. Received the goods in good condition.')}</div></section>

      <div className="set-bar">{error ? <p className="fd-error" role="alert">{error}</p> : <span>{changed.length ? `${changed.length} unsaved change${changed.length === 1 ? '' : 's'}` : 'All changes saved'}</span>}
        <button type="button" className="secondary-button" disabled={!changed.length || saving} onClick={() => { setForm(initial); setAttempted(false); setError('') }}>Discard</button>
        <button type="submit" className="primary-button" disabled={!changed.length || saving}>{saving ? <><Loader2 size={16} className="spin-icon"/> Saving…</> : <><Save size={16}/> Save changes</>}</button></div>
    </form>
    <BillDesign business={business} loaded={design} />
    {lock && <div className="set-sections set-lock">{lock}</div>}
    <div className="set-sections">
      <section className="set-card" aria-labelledby="privacy-account-h"><header><span><UserX size={18}/></span><div><h2 id="privacy-account-h">Privacy &amp; account</h2><p>How Billket handles your data, and how to delete your account.</p></div></header>
        <ul className="set-legal-links">
          <li><a href="/privacy" target="_blank" rel="noopener">Privacy Policy</a></li>
          <li><a href="/terms" target="_blank" rel="noopener">Terms of Service</a></li>
          <li><a href="/account-deletion">Delete my account and data</a> <span>(owners only; export your records first)</span></li>
        </ul>
      </section>
    </div>
  </section>
}
