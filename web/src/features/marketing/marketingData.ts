export const PLAY_STORE_URL = 'https://play.google.com/store/apps/details?id=com.billket.app'

export type MarketingPlan = { tier: string; name: string; price: number; badge?: string; web: boolean; features: string[] }

/**
 * Mirrors the public plan catalogue in backend/src/services/subscriptionService.ts
 * (SUBSCRIPTION_PLANS). Billing is annual. Update both together when plans change.
 */
export const PLANS: MarketingPlan[] = [
  { tier: 'free', name: 'Free', price: 0, web: false, features: ['10 sales invoices & 10 purchases a year', '50 customers & 50 suppliers', '100 items with basic stock', 'GST & non-GST billing', '20 WhatsApp invoices a month'] },
  { tier: 'starter', name: 'Starter', price: 799, web: false, features: ['Unlimited sales & purchases', 'Returns, estimates & quotations', '500 customers & suppliers, 1,000 items', 'Basic P&L, Excel export & cloud backups', '500 WhatsApp invoices a month'] },
  { tier: 'silver', name: 'Silver', price: 1699, badge: 'Most popular', web: false, features: ['Sales & purchase orders, delivery challans', 'Barcode scanning & low-stock alerts', 'E-invoice IRN & 10 e-way bills a month', 'Bank hub & Tally XML export', 'Multi-device sync (phones), 2 companies & 2 users'] },
  { tier: 'gold', name: 'Gold', price: 2999, badge: 'Best value', web: true, features: ['Billket web app on any computer', '10,000 customers & 25,000 items', 'Unlimited e-way bills & restores', 'Full accounting, balance sheet & party P&L', '5 companies & 5 staff with advanced roles', 'Priority support'] },
  { tier: 'business_pro', name: 'Business Pro', price: 4999, web: true, features: ['Everything in Gold, unlimited', 'Up to 10 business companies', 'Unlimited staff access', 'Dedicated relationship manager'] },
]

export type DemoLine = { id: string; name: string; qty: string; rate: string; gst: number }
export type DemoTotals = { taxable: number; cgst: number; sgst: number; igst: number; total: number }

/** Illustrative GST maths for the landing-page demo, in integer paise. Not used for real invoices. */
export function computeDemoInvoice(lines: DemoLine[], interState: boolean): DemoTotals {
  let taxable = 0
  let tax = 0
  let cgst = 0
  for (const line of lines) {
    const qty = Math.max(0, Number(line.qty) || 0)
    const ratePaise = Math.max(0, Math.round((Number(line.rate) || 0) * 100))
    const lineTaxable = Math.round(qty * ratePaise)
    const lineTax = Math.round((lineTaxable * line.gst) / 100)
    taxable += lineTaxable
    tax += lineTax
    cgst += Math.floor(lineTax / 2)
  }
  return interState
    ? { taxable, cgst: 0, sgst: 0, igst: tax, total: taxable + tax }
    : { taxable, cgst, sgst: tax - cgst, igst: 0, total: taxable + tax }
}
