import type { Business, Invoice, InvoiceItem, Party } from '../../lib/api'
import { lookOf, type BillDesign, type billProfile } from '../../lib/billDesign'
import { STATE_CODES } from '../../lib/billing'
import { rupeesInWords } from '../../lib/amountWords'
import type { SheetColumn, SheetDoc } from './PrintSheet'

// The printed tax invoice: used by the invoice screen and the live preview in Settings → Bill design.
const currency = new Intl.NumberFormat('en-IN', { style: 'currency', currency: 'INR', maximumFractionDigits: 2 })
const money = (paise = 0) => currency.format(paise / 100)
const date = (value?: string | null) => value ? new Intl.DateTimeFormat('en-IN', { day: '2-digit', month: 'short', year: 'numeric' }).format(new Date(value)) : '—'

export type InvoiceSheetInput = {
  invoice: Invoice; business: Business; party?: Party; design: BillDesign; profile: ReturnType<typeof billProfile>; logo: string | null
  lines: InvoiceItem[]
}

const half = (paise: number) => Math.floor(paise / 2)
const placeName = (value?: string | null) => {
  if (!value) return null
  const code = value.trim().padStart(2, '0')
  return STATE_CODES[code] ? `${STATE_CODES[code]} (${code})` : value
}

/** The printed tax invoice, laid out from the app's bill design settings. */
export function invoiceSheet({ invoice, business, party, design, profile, logo, lines }: InvoiceSheetInput): SheetDoc {
  const cancelled = invoice.status?.toLowerCase() === 'cancelled'
  const balance = Math.max(0, invoice.total - (invoice.amountPaid ?? 0))
  const tax = invoice.tax ?? (invoice.cgst ?? 0) + (invoice.sgst ?? 0) + (invoice.igst ?? 0)
  const showDiscount = design.show_discount_column && lines.some(item => item.discount > 0)
  const perLineSplit = design.theme_style === 'gst_tax_pro' && (invoice.igst ?? 0) === 0
  const hsnRows = Object.values(lines.filter(item => item.hsn?.trim()).reduce<Record<string, { hsn: string; rate: number; taxable: number; tax: number }>>((all, item) => { const key = `${item.hsn!.trim()}|${item.gstRate}`; const row = all[key] ??= { hsn: item.hsn!.trim(), rate: item.gstRate, taxable: 0, tax: 0 }; row.taxable += item.taxable ?? item.quantity * item.price - item.discount; row.tax += item.tax ?? 0; return all }, {}))
  const sellerName = design.business_name_override || business.name
  const igst = (invoice.igst ?? 0) > 0
  const look = lookOf(design.theme_style)
  const columns: SheetColumn[] = [
    { key: 'n', label: '#', width: '26px' },
    { key: 'item', label: 'Item' },
    ...(design.show_hsn_column ? [{ key: 'hsn', label: 'HSN/SAC' }] : []),
    { key: 'qty', label: 'Qty', align: 'right' as const },
    { key: 'rate', label: 'Rate', align: 'right' as const },
    ...(showDiscount ? [{ key: 'disc', label: 'Disc.', align: 'right' as const }] : []),
    ...(design.show_tax_column ? (perLineSplit ? [{ key: 'cgst', label: 'CGST', align: 'right' as const }, { key: 'sgst', label: 'SGST', align: 'right' as const }] : [{ key: 'gst', label: 'GST', align: 'right' as const }]) : []),
    { key: 'amount', label: 'Amount', align: 'right' },
  ]
  // An 80 mm counter slip has room for three columns: details go under the item name.
  const slipColumns: SheetColumn[] = [{ key: 'item', label: 'Item' }, { key: 'qty', label: 'Qty', align: 'right' }, { key: 'amount', label: 'Amount', align: 'right' }]
  const rows = lines.map((item, index) => {
    const taxable = item.taxable ?? item.quantity * item.price - item.discount
    const lineTax = item.tax ?? 0
    return { key: item.id ?? `${item.name}-${index}`, cells: {
      n: index + 1,
      item: look === 'compact'
        ? <><b>{item.name}</b><em>{money(item.price)}{item.discount ? ` − ${money(item.discount)}` : ''} · GST {item.gstRate}%</em></>
        : <><b>{item.name}</b>{!design.show_hsn_column && item.hsn?.trim() && <em>HSN {item.hsn.trim()}</em>}</>,
      hsn: item.hsn?.trim() || '—',
      qty: `${item.quantity}${design.show_unit_column && item.unit ? ` ${item.unit}` : ''}`,
      rate: money(item.price),
      disc: item.discount ? money(item.discount) : '—',
      cgst: <>{money(half(lineTax))}<em>{item.gstRate / 2}%</em></>,
      sgst: <>{money(lineTax - half(lineTax))}<em>{item.gstRate / 2}%</em></>,
      gst: <>{item.gstRate}%<em>{money(lineTax)}</em></>,
      amount: <b>{money(taxable + lineTax)}</b>,
    } }
  })
  const totals: SheetDoc['totals'] = [
    ...(invoice.discount > 0 ? [{ label: 'Subtotal', value: money(invoice.subtotal) }, { label: 'Discount', value: `− ${money(invoice.discount)}` }] : []),
    { label: 'Taxable value', value: money(invoice.taxable ?? invoice.subtotal - invoice.discount) },
    ...(igst ? [{ label: 'IGST', value: money(invoice.igst) }] : (invoice.cgst ?? 0) > 0 ? [{ label: 'CGST', value: money(invoice.cgst) }, { label: 'SGST', value: money(invoice.sgst) }] : tax > 0 ? [{ label: 'Tax', value: money(tax) }] : []),
    ...((invoice.cess ?? 0) > 0 ? [{ label: 'Cess', value: money(invoice.cess) }] : []),
    ...((invoice.roundOff ?? 0) !== 0 ? [{ label: 'Round off', value: `${(invoice.roundOff ?? 0) > 0 ? '+' : '−'} ${money(Math.abs(invoice.roundOff ?? 0))}`, tone: 'muted' as const }] : []),
  ]
  const hsnTotal = hsnRows.reduce((sum, row) => ({ taxable: sum.taxable + row.taxable, tax: sum.tax + row.tax }), { taxable: 0, tax: 0 })
  const partyPlace = [party?.city, party?.state, party?.pin].filter(Boolean).join(', ')
  const shipTo = design.show_ship_to && party?.shippingAddress && party.shippingAddress !== (party.billingAddress || party.address) ? party.shippingAddress : null
  const ewbActive = invoice.ewbNo && invoice.ewbStatus !== 'CNL'
  return {
    fileName: `${invoice.number} ${invoice.customerName || ''}`.trim(),
    title: design.custom_title_override || (business.gstin ? 'TAX INVOICE' : 'BILL OF SUPPLY'),
    copyLabel: look === 'compact' ? undefined : 'Original for recipient',
    number: invoice.number,
    accent: design.primary_color_hex,
    look,
    page: design.theme_style === 'a5_landscape' ? 'a5' : look === 'compact' ? 'pos' : 'a4',
    stamp: cancelled ? 'CANCELLED' : null,
    seller: {
      name: sellerName, logo, logoAt: design.logo_placement,
      lines: [
        design.show_address && [business.address, business.city, business.state, business.pinCode].filter(Boolean).join(', '),
        [design.show_phone && (profile.phone || business.phone) && `Phone ${profile.phone || business.phone}`, design.show_email && (profile.email || business.email)].filter(Boolean).join(' · '),
        [design.show_gstin && business.gstin && `GSTIN ${business.gstin}`, design.show_pan && (business.pan || profile.pan) && `PAN ${business.pan || profile.pan}`].filter(Boolean).join(' · '),
      ],
    },
    parties: [
      { label: 'Bill to', name: invoice.customerName || 'Walk-in Customer', lines: [party?.billingAddress || party?.address, partyPlace, party?.phone && `Phone ${party.phone}`, party?.gstin && `GSTIN ${party.gstin}`] },
      ...(shipTo ? [{ label: 'Ship to', name: invoice.customerName || 'Customer', lines: [shipTo] }] : []),
    ],
    meta: [
      ['Invoice date', date(invoice.date)],
      ...(invoice.dueDate ? [['Due date', date(invoice.dueDate)] as [string, string]] : []),
      ...(placeName(invoice.placeOfSupply) ? [['Place of supply', placeName(invoice.placeOfSupply)!] as [string, string]] : []),
      ...(invoice.paymentMode ? [['Payment', invoice.paymentMode] as [string, string]] : []),
      ...(ewbActive ? [['E-way bill', invoice.ewbNo!] as [string, string]] : []),
      ...(design.show_vehicle_details && invoice.vehicleNumber ? [['Vehicle', invoice.vehicleNumber] as [string, string]] : []),
    ],
    columns: look === 'compact' ? slipColumns : columns, rows,
    emptyText: 'No line items are stored on this invoice.',
    totals,
    grand: { label: 'Total', value: money(invoice.total) },
    after: [
      { label: 'Received', value: money(invoice.amountPaid), tone: 'good' },
      { label: 'Balance due', value: money(cancelled ? 0 : balance), tone: 'due' },
    ],
    words: rupeesInWords(invoice.total),
    pay: (design.show_bank_details || design.show_upi_qr) && profile.upi ? {
      upi: profile.upi,
      qr: design.show_upi_qr && balance > 0 && !cancelled ? `upi://pay?pa=${encodeURIComponent(profile.upi)}&pn=${encodeURIComponent(sellerName)}&am=${(balance / 100).toFixed(2)}&cu=INR&tn=${encodeURIComponent(invoice.number)}` : null,
    } : null,
    notes: invoice.notes,
    terms: design.show_terms ? profile.terms : null,
    declaration: design.show_declaration ? design.declaration_text : null,
    hsn: design.show_hsn_summary_table && hsnRows.length ? {
      head: ['HSN/SAC', 'Taxable value', 'Rate', ...(igst ? ['IGST'] : ['CGST', 'SGST']), 'Total tax'],
      rows: hsnRows.map(row => [row.hsn, money(row.taxable), `${row.rate}%`, ...(igst ? [money(row.tax)] : [money(half(row.tax)), money(row.tax - half(row.tax))]), money(row.tax)]),
      foot: ['Total', money(hsnTotal.taxable), '', ...(igst ? [money(hsnTotal.tax)] : [money(half(hsnTotal.tax)), money(hsnTotal.tax - half(hsnTotal.tax))]), money(hsnTotal.tax)],
    } : null,
    signature: design.show_signature_box ? { business: sellerName, label: profile.signature, at: design.signature_placement } : null,
    einvoice: invoice.irn && invoice.einvoiceStatus !== 'CNL' ? { irn: invoice.irn, ackNo: invoice.ackNo, ackDate: invoice.ackDate, qr: invoice.signedQrCode } : null,
    footer: 'Thank you for your business.',
  }
}
