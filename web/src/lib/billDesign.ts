/** Bill design, as the app's InvoiceCustomizationSettings (synced as 'txn_invoice_settings'). */
import { str, type LogRecord } from './syncLog'

export const BILL_THEMES: { id: string; name: string; description: string; look: 'grid' | 'band' | 'minimal' | 'compact' }[] = [
  { id: 'tally', name: 'Tally Standard', description: 'Crisp grid with party boxes and HSN summary', look: 'grid' },
  { id: 'classic_grid', name: 'Classic GST Grid', description: 'Traditional boxed grid with outer border', look: 'grid' },
  { id: 'billbook_stylish', name: 'Billbook Modern', description: 'Branded header banner and highlighted totals', look: 'band' },
  { id: 'modern_minimal', name: 'Modern Minimalist', description: 'Borderless, airy, with a brand stripe', look: 'minimal' },
  { id: 'gst_tax_pro', name: 'GST Enterprise Pro', description: 'CGST & SGST shown on every line', look: 'grid' },
  { id: 'a5_landscape', name: 'A5 Landscape Billbook', description: 'Half-page billbook layout', look: 'grid' },
  { id: 'compact_pos', name: 'Compact Retail POS', description: 'Narrow slip for counter billing', look: 'compact' },
]
export const BILL_COLORS: [string, string][] = [['Navy Blue', '#1E3A8A'], ['Royal Indigo', '#4338CA'], ['Emerald Green', '#065F46'], ['Teal Ocean', '#0F766E'], ['Wine Crimson', '#831843'], ['Ruby Maroon', '#991B1B'], ['Sunset Amber', '#D97706'], ['Charcoal Slate', '#1E293B'], ['Deep Violet', '#6B21A8']]

export const BILL_FLAGS = ['show_hsn_column', 'show_unit_column', 'show_discount_column', 'show_tax_column', 'show_hsn_summary_table', 'show_bank_details', 'show_upi_qr', 'show_signature_box', 'show_ship_to', 'show_po_details', 'show_vehicle_details', 'show_pan', 'show_phone', 'show_email', 'show_address', 'show_gstin', 'show_terms', 'show_declaration'] as const
export type BillFlag = typeof BILL_FLAGS[number]
export type BillDesign = Record<BillFlag, boolean> & { theme_style: string; primary_color_hex: string; logo_placement: string; signature_placement: string; bank_qr_placement: string; declaration_text: string; custom_title_override: string; business_name_override: string }

export const DEFAULT_DECLARATION = 'We declare that this invoice shows the actual price of the goods/services described and that all particulars are true and correct.'
const OFF_BY_DEFAULT = new Set<BillFlag>(['show_po_details', 'show_vehicle_details'])
export const DEFAULT_DESIGN: BillDesign = {
  ...(Object.fromEntries(BILL_FLAGS.map(flag => [flag, !OFF_BY_DEFAULT.has(flag)])) as Record<BillFlag, boolean>),
  theme_style: 'classic_grid', primary_color_hex: '#1E3A8A', logo_placement: 'left', signature_placement: 'right', bank_qr_placement: 'left',
  declaration_text: DEFAULT_DECLARATION, custom_title_override: '', business_name_override: '',
}
// Older app versions used these names.
const THEME_ALIASES: Record<string, string> = { modern_band: 'billbook_stylish', minimal_clean: 'modern_minimal', retail_pos: 'compact_pos' }

export function designFromLog(records: LogRecord[] | undefined): BillDesign {
  const data = (records ?? []).filter(record => record.entity === 'txn_invoice_settings').reduce<Record<string, unknown>>((all, record) => ({ ...all, ...record.data }), {})
  const design: BillDesign = { ...DEFAULT_DESIGN }
  for (const flag of BILL_FLAGS) if (data[flag] != null && data[flag] !== '') design[flag] = data[flag] === 1 || data[flag] === true || data[flag] === '1'
  for (const key of ['primary_color_hex', 'logo_placement', 'signature_placement', 'bank_qr_placement', 'declaration_text', 'custom_title_override', 'business_name_override'] as const) if (str(data[key])) design[key] = str(data[key])
  const theme = str(data.theme_style)
  if (theme) design.theme_style = THEME_ALIASES[theme] ?? theme
  return design
}

/** The business record's bill fields (terms, signature label, UPI) as last synced. */
export function billProfile(records: LogRecord[] | undefined) {
  const data = (records ?? []).filter(record => record.entity === 'business' || record.entity === 'businesses').reduce<Record<string, unknown>>((all, record) => ({ ...all, ...record.data }), {})
  return { terms: str(data.terms_sales), signature: str(data.signature_text) || 'Authorised Signatory', upi: str(data.upi_id), phone: str(data.invoice_phone), email: str(data.invoice_email), pan: str(data.pan) }
}

export const lookOf = (theme: string) => BILL_THEMES.find(item => item.id === theme)?.look ?? 'grid'

const LOGO_KEY = (businessId: string) => `billket.logo.${businessId}`
/** Pictures stay on the device that added them, as in the app (phones do not share logo files). */
export const readLogo = (businessId: string) => { try { return localStorage.getItem(LOGO_KEY(businessId)) } catch { return null } }
export const writeLogo = (businessId: string, dataUrl: string | null) => { try { if (dataUrl) localStorage.setItem(LOGO_KEY(businessId), dataUrl); else localStorage.removeItem(LOGO_KEY(businessId)) } catch { /* storage full or blocked */ } }

/** The record the app's saveInvoiceSettings sends. Every column the phone keeps NOT NULL gets a value. */
export function designPayload(design: BillDesign): Record<string, unknown> {
  const payload: Record<string, unknown> = { updated_at: new Date().toISOString() }
  for (const flag of BILL_FLAGS) payload[flag] = design[flag] ? 1 : 0
  payload.theme_style = design.theme_style || DEFAULT_DESIGN.theme_style
  payload.primary_color_hex = design.primary_color_hex || DEFAULT_DESIGN.primary_color_hex
  for (const key of ['logo_placement', 'signature_placement', 'bank_qr_placement'] as const) payload[key] = design[key] || DEFAULT_DESIGN[key]
  payload.declaration_text = design.declaration_text.trim() || DEFAULT_DECLARATION
  payload.custom_title_override = design.custom_title_override.trim() || null
  payload.business_name_override = design.business_name_override.trim() || null
  return payload
}
