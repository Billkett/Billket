import type { Invoice, Payment } from './model.js'
import { resolveInvoiceStatus } from './billing.js'

export type InvoiceBalance = { paid: number; outstanding: number; status: string }

/**
 * What is still owed on each bill. The server keeps an invoice's amount paid as it was when the bill was
 * created; later receipts are stored as payment rows that name the bill. Adding those receipts back gives
 * the same balance the app shows (the app updates the invoice row itself when it records the receipt).
 */
export function invoiceBalances(invoices: Invoice[], payments: Payment[]) {
  const received = new Map<string, number>()
  for (const payment of payments) {
    if ((payment.type ?? 'in') !== 'in' || payment.reference === 'initial_sale') continue
    // Already counted in the bill's paid amount (the server adds a receipt to the bills it settles, as the app does).
    if (payment.invoicesApplied) continue
    const key = payment.invoiceId ? `id:${payment.invoiceId}` : payment.invoiceNumber ? `no:${payment.invoiceNumber.trim().toLowerCase()}` : null
    if (key) received.set(key, (received.get(key) ?? 0) + payment.amount)
  }
  const balances = new Map<string, InvoiceBalance>()
  for (const invoice of invoices) {
    const cancelled = invoice.status?.toLowerCase() === 'cancelled'
    const extra = (received.get(`id:${invoice.id}`) ?? 0) + (received.get(`no:${invoice.number.trim().toLowerCase()}`) ?? 0)
    const paid = Math.min(invoice.total, (invoice.amountPaid ?? 0) + extra)
    const outstanding = cancelled ? 0 : Math.max(0, invoice.total - paid)
    balances.set(invoice.id, { paid, outstanding, status: cancelled ? 'Cancelled' : resolveInvoiceStatus(invoice.total, paid) })
  }
  return balances
}

/** Split an amount across bills in the order given, as the app's recordPayment does. */
export function allocate(amount: number, bills: { id: string; outstanding: number }[]) {
  let remaining = amount
  const result: { id: string; amount: number }[] = []
  for (const bill of bills) {
    if (remaining <= 0) break
    const share = Math.min(bill.outstanding, remaining)
    if (share <= 0) continue
    remaining -= share
    result.push({ id: bill.id, amount: share })
  }
  return { allocations: result, advance: remaining }
}
