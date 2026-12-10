import { useRef, useState, type CSSProperties } from 'react'
import { useQueryClient } from '@tanstack/react-query'
import { Check, ImagePlus, Loader2, Palette, Save, Trash2 } from 'lucide-react'
import { ApiError, type Business } from '../../lib/api'
import { BILL_COLORS, BILL_THEMES, designPayload, readLogo, writeLogo, type BillDesign as Design, type BillFlag } from '../../lib/billDesign'
import { pushRecord } from '../../lib/sync'
import { refreshSyncLog } from '../../lib/syncLog'
import { Field } from '../../components/FormDialog'
import { BillPreview } from './BillPreview'

const TOGGLES: [BillFlag, string][] = [
  ['show_hsn_column', 'HSN column'], ['show_unit_column', 'Unit with quantity'], ['show_discount_column', 'Discount column'], ['show_tax_column', 'GST column'],
  ['show_hsn_summary_table', 'HSN summary table'], ['show_upi_qr', 'UPI payment details'], ['show_bank_details', 'Bank details'], ['show_signature_box', 'Signature box'],
  ['show_address', 'Business address'], ['show_phone', 'Phone'], ['show_email', 'Email'], ['show_gstin', 'GSTIN'], ['show_pan', 'PAN'],
  ['show_terms', 'Terms & conditions'], ['show_declaration', 'Declaration'], ['show_ship_to', 'Ship-to address'], ['show_po_details', 'PO number & date'], ['show_vehicle_details', 'Vehicle & transport'],
]

/** Edits the app's bill design record ('txn_invoice_settings'); every phone applies it. */
export function BillDesign({ business, loaded }: { business: Business; loaded: Design }) {
  const client = useQueryClient()
  const [initial, setInitial] = useState(loaded)
  const [design, setDesign] = useState(loaded)
  const [logo, setLogo] = useState(() => readLogo(business.id))
  const [saving, setSaving] = useState(false)
  const card = useRef<HTMLElement>(null)
  const [message, setMessage] = useState('')
  const [error, setError] = useState('')
  const set = <K extends keyof Design>(key: K, value: Design[K]) => { setDesign(current => ({ ...current, [key]: value })); setMessage('') }
  const changed = JSON.stringify(design) !== JSON.stringify(initial)

  const pickLogo = async (file?: File) => {
    if (!file) return
    if (!file.type.startsWith('image/')) { setError('Choose a PNG or JPG image.'); return }
    if (file.size > 400 * 1024) { setError('Use a logo under 400 KB.'); return }
    const reader = new FileReader()
    reader.onload = () => { const url = String(reader.result); writeLogo(business.id, url); setLogo(url); setError('') }
    reader.readAsDataURL(file)
  }
  const save = async () => {
    setSaving(true); setError('')
    const payload = designPayload(design)
    try {
      await pushRecord(business.id, 'txn_invoice_settings', `invoice-settings-${business.id}`, payload, 'upsert')
      setInitial(design); setMessage('Bill design saved. Phones use it for new prints after their next sync.')
      await refreshSyncLog(client, business.id)
    } catch (caught) { setError(caught instanceof ApiError ? caught.message : 'Could not save. Check your connection and try again.') }
    finally { setSaving(false) }
  }

  return <section ref={card} className="set-card bill-design" style={{ '--bill-accent': design.primary_color_hex } as CSSProperties}>
    <BillPreview business={business} design={design} logo={logo} anchor={card} />
    <header><span><Palette size={18}/></span><div><h2>Bill design</h2><p>Theme, colour and what prints on your invoices — the same settings as the app.</p></div></header>
    <div className="bd-themes">{BILL_THEMES.map(theme => <button type="button" key={theme.id} className={`bd-theme look-${theme.look} ${design.theme_style === theme.id ? 'active' : ''}`} onClick={() => set('theme_style', theme.id)} aria-pressed={design.theme_style === theme.id}>
      <span className="bd-preview"><i /><i /><i /><i /></span><b>{theme.name}</b><em>{theme.description}</em>{design.theme_style === theme.id && <span className="bd-check"><Check size={13}/></span>}</button>)}</div>
    <div className="bd-colors" role="radiogroup" aria-label="Brand colour">{BILL_COLORS.map(([name, hex]) => <button type="button" key={hex} role="radio" aria-checked={design.primary_color_hex.toUpperCase() === hex} title={name} className={design.primary_color_hex.toUpperCase() === hex ? 'active' : ''} style={{ background: hex }} onClick={() => set('primary_color_hex', hex)}>{design.primary_color_hex.toUpperCase() === hex && <Check size={14}/>}</button>)}</div>
    <div className="bd-logo">{logo ? <img src={logo} alt="Your logo" /> : <span><ImagePlus size={20}/></span>}<div><b>Logo</b><em>Shown on bills printed from this browser. Each phone keeps its own logo, as in the app.</em></div>
      <label className="secondary-button">{logo ? 'Change' : 'Upload'}<input type="file" accept="image/png,image/jpeg,image/webp" hidden onChange={event => { void pickLogo(event.target.files?.[0]); event.target.value = '' }} /></label>
      {logo && <button type="button" className="icon-button" aria-label="Remove logo" onClick={() => { writeLogo(business.id, null); setLogo(null) }}><Trash2 size={16}/></button>}
      <select value={design.logo_placement} onChange={event => set('logo_placement', event.target.value)} aria-label="Logo position"><option value="left">Left</option><option value="center">Centre</option><option value="right">Right</option><option value="hidden">Hidden</option></select></div>
    <div className="bd-toggles">{TOGGLES.map(([key, label]) => <label key={key}><input type="checkbox" checked={design[key]} onChange={event => set(key, event.target.checked)} />{label}</label>)}</div>
    <div className="fd-grid">
      <Field label="Bill title" optional hint="Default: TAX INVOICE"><input value={design.custom_title_override} onChange={event => set('custom_title_override', event.target.value)} placeholder="TAX INVOICE" /></Field>
      <Field label="Name on bills" optional hint="If different from the business name"><input value={design.business_name_override} onChange={event => set('business_name_override', event.target.value)} placeholder={business.name} /></Field>
      <Field label="Signature position"><select value={design.signature_placement} onChange={event => set('signature_placement', event.target.value)}><option value="right">Right</option><option value="left">Left</option></select></Field>
      <Field label="Declaration" optional full><textarea rows={2} value={design.declaration_text} onChange={event => set('declaration_text', event.target.value)}  /></Field>
    </div>
    <div className="bd-bar">{error ? <p className="fd-error" role="alert">{error}</p> : <span>{message || (changed ? 'Unsaved bill design changes' : 'Bill design is up to date')}</span>}
      <button type="button" className="secondary-button" disabled={!changed || saving} onClick={() => setDesign(initial)}>Discard</button>
      <button type="button" className="primary-button" disabled={!changed || saving} onClick={() => void save()}>{saving ? <><Loader2 size={16} className="spin-icon"/> Saving…</> : <><Save size={16}/> Save bill design</>}</button></div>
  </section>
}
