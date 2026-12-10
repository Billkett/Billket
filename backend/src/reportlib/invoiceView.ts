/** Sales list search, sort and totals (shared by the server and the web app). */
import type { Invoice } from './model.js'

export function filterInvoices(records: Invoice[], search: string, status: string) {
  const needle = search.trim().toLowerCase()
  return records.filter(invoice => {
    const matchesText = `${invoice.number} ${invoice.customerName}`.toLowerCase().includes(needle)
    const matchesStatus = status === 'all' || invoice.status?.toLowerCase() === status
    return matchesText && matchesStatus
  }).map(invoice => ({ invoice, time: new Date(invoice.date).getTime() })).sort((a, b) => b.time - a.time).map(entry => entry.invoice)
}

export function summarizeInvoices(records: Invoice[]) {
  return records.reduce((summary, invoice) => ({
    count: summary.count + 1,
    totalValue: summary.totalValue + (invoice.total || 0),
    outstanding: summary.outstanding + Math.max(0, (invoice.total || 0) - (invoice.amountPaid || 0)),
  }), { count: 0, totalValue: 0, outstanding: 0 })
}
