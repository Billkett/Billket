/**
 * Reports, computed from the shared records the way the app's report queries read them
 * (app/lib/data/repositories.dart: periodTotals, profitAndLossReport, getGstTaxSummary, getHsnSummary,
 * balanceSheet, salesSummaryReport). Phones read a local ledger; the web derives the same figures
 * from bills, payments, expenses, purchases and notes. All money is integer paise.
 */
import type { Expense, Invoice, Party, Payment, Product } from './model.js'
import type { Doc } from './documents.js'
import type { PurchaseBill } from './purchases.js'
import { invoiceBalances } from './ledger.js'
import { refUid } from './ids.js'

export type Range = { from: string; to: string }
export type Preset = 'today' | 'week' | 'month' | 'last_month' | 'quarter' | 'fy' | 'year' | 'custom'

const iso = (date: Date) => date.toISOString().slice(0, 10)
const day = (value: string) => value.slice(0, 10)
const inRange = (value: string, range: Range) => { const d = day(value); return d >= range.from && d <= range.to }
const live = (invoice: Invoice) => invoice.status?.toLowerCase() !== 'cancelled'

/** Calendar ranges in India time. The financial year starts on 1 April. */
export function presetRange(preset: Exclude<Preset, 'custom'>, now = new Date()): Range {
  const ist = new Date(now.getTime() + 330 * 60_000)
  const y = ist.getUTCFullYear(), m = ist.getUTCMonth(), d = ist.getUTCDate()
  const today = iso(new Date(Date.UTC(y, m, d)))
  switch (preset) {
    case 'today': return { from: today, to: today }
    case 'week': { const offset = (ist.getUTCDay() + 6) % 7; return { from: iso(new Date(Date.UTC(y, m, d - offset))), to: today } }
    case 'month': return { from: iso(new Date(Date.UTC(y, m, 1))), to: today }
    case 'last_month': return { from: iso(new Date(Date.UTC(y, m - 1, 1))), to: iso(new Date(Date.UTC(y, m, 0))) }
    case 'quarter': { const q = Math.floor(m / 3) * 3; return { from: iso(new Date(Date.UTC(y, q, 1))), to: today } }
    case 'fy': { const start = m >= 3 ? y : y - 1; return { from: `${start}-04-01`, to: today } }
    case 'year': return { from: `${y}-01-01`, to: today }
  }
}

export const productCost = (product?: Product) => product ? (product.costAverage && product.costAverage > 0 ? product.costAverage : product.purchasePrice ?? 0) : 0

/** Cost of goods sold: quantity × the product's average cost (the app posts the same to its cogs account). */
export function costOfSales(invoices: Invoice[], products: Product[]) {
  const byId = new Map(products.map(product => [product.id, product]))
  const byName = new Map(products.map(product => [product.name.trim().toLowerCase(), product]))
  let cogs = 0
  for (const invoice of invoices) for (const item of invoice.items ?? []) {
    // The phone sends each line's cost at the time of sale; use it, as the phone does. Older bills
    // (sent before 1.0.24) have none: fall back to the item's current cost.
    if (typeof item.cost === 'number' && Number.isFinite(item.cost)) { cogs += item.cost; continue }
    const product = (item.productId ? byId.get(item.productId) : undefined) ?? byName.get(item.name.trim().toLowerCase())
    cogs += Math.round(productCost(product) * item.quantity)
  }
  return cogs
}

export type ProfitAndLoss = { grossSales: number; salesReturn: number; netSales: number; cogs: number; grossProfit: number; expenses: [string, number][]; totalExpenses: number; netProfit: number; taxCollected: number; purchases: number; collected: number }

export function profitAndLoss(input: { invoices: Invoice[]; expenses: Expense[]; payments: Payment[]; products: Product[]; creditNotes: Doc[]; range: Range }): ProfitAndLoss {
  const invoices = input.invoices.filter(invoice => live(invoice) && inRange(invoice.date, input.range))
  const grossSales = invoices.reduce((sum, invoice) => sum + ((invoice.taxable ?? 0) > 0 ? invoice.taxable! : invoice.total), 0)
  const taxCollected = invoices.reduce((sum, invoice) => sum + (invoice.cgst ?? 0) + (invoice.sgst ?? 0) + (invoice.igst ?? 0), 0)
  const salesReturn = input.creditNotes.filter(note => inRange(note.date, input.range)).reduce((sum, note) => sum + (note.taxable || note.subtotal), 0)
  const netSales = grossSales - salesReturn
  const cogs = costOfSales(invoices, input.products)
  const grossProfit = netSales - cogs
  const byCategory = new Map<string, number>()
  let purchases = 0
  for (const expense of input.expenses) {
    if (!inRange(expense.date, input.range)) continue
    if (expense.category === 'Purchase') { purchases += expense.amount; continue }
    byCategory.set(expense.category || 'Other', (byCategory.get(expense.category || 'Other') ?? 0) + expense.amount)
  }
  const expenses = [...byCategory.entries()].sort((a, b) => b[1] - a[1])
  const totalExpenses = expenses.reduce((sum, [, amount]) => sum + amount, 0)
  const collected = input.payments.filter(payment => payment.type === 'in' && inRange(payment.date, input.range)).reduce((sum, payment) => sum + payment.amount, 0)
  return { grossSales, salesReturn, netSales, cogs, grossProfit, expenses, totalExpenses, netProfit: grossProfit - totalExpenses, taxCollected, purchases, collected }
}

export type SalesSummaryRow = { date: string; count: number; taxable: number; tax: number; total: number; received: number }
export function salesSummary(invoices: Invoice[], payments: Payment[], range: Range) {
  const balances = invoiceBalances(invoices, payments)
  const days = new Map<string, SalesSummaryRow>()
  const items = new Map<string, { name: string; quantity: number; revenue: number }>()
  for (const invoice of invoices) {
    if (!live(invoice) || !inRange(invoice.date, range)) continue
    const key = day(invoice.date)
    const row = days.get(key) ?? { date: key, count: 0, taxable: 0, tax: 0, total: 0, received: 0 }
    row.count += 1; row.taxable += invoice.taxable ?? invoice.subtotal; row.tax += (invoice.cgst ?? 0) + (invoice.sgst ?? 0) + (invoice.igst ?? 0); row.total += invoice.total; row.received += balances.get(invoice.id)?.paid ?? 0
    days.set(key, row)
    for (const item of invoice.items ?? []) {
      const entry = items.get(item.name) ?? { name: item.name, quantity: 0, revenue: 0 }
      entry.quantity += item.quantity; entry.revenue += item.taxable ?? Math.round(item.price * item.quantity) - item.discount
      items.set(item.name, entry)
    }
  }
  return { days: [...days.values()].sort((a, b) => b.date.localeCompare(a.date)), items: [...items.values()].sort((a, b) => b.quantity - a.quantity) }
}

export type GstSummary = { outputTaxable: number; outputCgst: number; outputSgst: number; outputIgst: number; outputTax: number; inputTaxable: number; inputTax: number; inputCgst: number; inputSgst: number; netCgst: number; netSgst: number; netIgst: number; netPayable: number; invoices: number; b2b: number; b2c: number; creditNoteTax: number }

/** GSTR-3B style summary: output tax on sales, input credit on purchases (split equally, as the app does). */
export function gstSummary(input: { invoices: Invoice[]; customers: Party[]; purchases: PurchaseBill[]; creditNotes: Doc[]; range: Range }): GstSummary {
  const gstinOf = new Map(input.customers.map(customer => [customer.id, customer.gstin ?? '']))
  let outputTaxable = 0, outputCgst = 0, outputSgst = 0, outputIgst = 0, b2b = 0, count = 0
  for (const invoice of input.invoices) {
    if (!live(invoice) || !inRange(invoice.date, input.range)) continue
    count += 1; outputTaxable += invoice.taxable ?? 0; outputCgst += invoice.cgst ?? 0; outputSgst += invoice.sgst ?? 0; outputIgst += invoice.igst ?? 0
    if ((invoice.customerId && (gstinOf.get(invoice.customerId) ?? '').trim().length >= 15)) b2b += 1
  }
  let inputTaxable = 0, inputTax = 0
  for (const bill of input.purchases) {
    if (!inRange(bill.date, input.range)) continue
    for (const line of bill.lines) { const value = Math.round(line.price * line.quantity); inputTaxable += value; inputTax += Math.round((line.price * line.quantity * line.gstRate) / 100) }
    if (!bill.lines.length) inputTaxable += bill.total
  }
  const creditNoteTax = input.creditNotes.filter(note => inRange(note.date, input.range)).reduce((sum, note) => sum + note.tax, 0)
  const inputCgst = Math.floor(inputTax / 2), inputSgst = Math.floor(inputTax / 2)
  const netCgst = Math.max(0, outputCgst - inputCgst), netSgst = Math.max(0, outputSgst - inputSgst), netIgst = Math.max(0, outputIgst)
  return { outputTaxable, outputCgst, outputSgst, outputIgst, outputTax: outputCgst + outputSgst + outputIgst, inputTaxable, inputTax: inputCgst + inputSgst, inputCgst, inputSgst, netCgst, netSgst, netIgst, netPayable: netCgst + netSgst + netIgst, invoices: count, b2b, b2c: count - b2b, creditNoteTax }
}

export type HsnRow = { hsn: string; description: string; unit: string; quantity: number; taxable: number; rate: number; cgst: number; sgst: number; igst: number; total: number }
/** HSN-wise summary of outward supplies (table 12 of GSTR-1). */
export function hsnSummary(invoices: Invoice[], range: Range): HsnRow[] {
  const rows = new Map<string, HsnRow>()
  for (const invoice of invoices) {
    if (!live(invoice) || !inRange(invoice.date, range)) continue
    const inter = (invoice.igst ?? 0) > 0
    for (const item of invoice.items ?? []) {
      const hsn = item.hsn?.trim() || 'Not set'
      const key = `${hsn}|${item.gstRate}`
      const row = rows.get(key) ?? { hsn, description: item.name, unit: item.unit ?? 'pc', quantity: 0, taxable: 0, rate: item.gstRate, cgst: 0, sgst: 0, igst: 0, total: 0 }
      const taxable = item.taxable ?? Math.round(item.price * item.quantity) - item.discount
      const tax = item.tax ?? Math.round((taxable * item.gstRate) / 100)
      row.quantity += item.quantity; row.taxable += taxable; row.total += taxable + tax
      if (inter) row.igst += tax; else { const half = Math.round(tax / 2); row.cgst += half; row.sgst += tax - half }
      rows.set(key, row)
    }
  }
  return [...rows.values()].sort((a, b) => a.hsn.localeCompare(b.hsn) || a.rate - b.rate)
}

export type Gstr1Row = { number: string; date: string; party: string; gstin: string; placeOfSupply: string; taxable: number; rate: string; cgst: number; sgst: number; igst: number; total: number }
export function gstr1(invoices: Invoice[], customers: Party[], range: Range) {
  const byId = new Map(customers.map(customer => [customer.id, customer]))
  const b2b: Gstr1Row[] = [], b2c: Gstr1Row[] = []
  for (const invoice of invoices) {
    if (!live(invoice) || !inRange(invoice.date, range)) continue
    const customer = invoice.customerId ? byId.get(invoice.customerId) : undefined
    const gstin = (customer?.gstin ?? '').trim()
    const rates = [...new Set((invoice.items ?? []).map(item => item.gstRate))].sort((a, b) => a - b).map(rate => `${rate}%`).join(', ') || '—'
    const row: Gstr1Row = { number: invoice.number, date: day(invoice.date), party: invoice.customerName || 'Walk-in', gstin, placeOfSupply: customer?.state ?? '', taxable: invoice.taxable ?? 0, rate: rates, cgst: invoice.cgst ?? 0, sgst: invoice.sgst ?? 0, igst: invoice.igst ?? 0, total: invoice.total }
    ;(gstin.length >= 15 ? b2b : b2c).push(row)
  }
  const byDate = (a: Gstr1Row, b: Gstr1Row) => a.date.localeCompare(b.date) || a.number.localeCompare(b.number, undefined, { numeric: true })
  return { b2b: b2b.sort(byDate), b2c: b2c.sort(byDate) }
}

export type DayBookEntry = { date: string; kind: string; reference: string; party: string; moneyIn: number; moneyOut: number; amount: number }
/** Every transaction in the period, newest first (the app's Daybook). */
export function dayBook(input: { invoices: Invoice[]; payments: Payment[]; expenses: Expense[]; purchases: PurchaseBill[]; docs: Doc[]; range: Range }): DayBookEntry[] {
  const out: DayBookEntry[] = []
  for (const invoice of input.invoices) if (inRange(invoice.date, input.range)) out.push({ date: day(invoice.date), kind: live(invoice) ? 'Sale' : 'Sale (cancelled)', reference: invoice.number, party: invoice.customerName || 'Walk-in', moneyIn: 0, moneyOut: 0, amount: invoice.total })
  for (const payment of input.payments) {
    if (!inRange(payment.date, input.range) || payment.type === 'expense') continue
    const incoming = payment.type !== 'out'
    out.push({ date: day(payment.date), kind: incoming ? 'Payment in' : 'Payment out', reference: payment.invoiceNumber ?? payment.mode, party: payment.partyName ?? '—', moneyIn: incoming ? payment.amount : 0, moneyOut: incoming ? 0 : payment.amount, amount: payment.amount })
  }
  for (const expense of input.expenses) if (expense.category !== 'Purchase' && inRange(expense.date, input.range)) out.push({ date: day(expense.date), kind: 'Expense', reference: expense.category, party: expense.vendor ?? '—', moneyIn: 0, moneyOut: expense.amount, amount: expense.amount })
  for (const bill of input.purchases) if (inRange(bill.date, input.range)) out.push({ date: bill.date, kind: 'Purchase', reference: bill.number, party: bill.supplierName, moneyIn: 0, moneyOut: 0, amount: bill.total })
  const label: Record<string, string> = { quotation: 'Estimate', sales_order: 'Sales order', challan: 'Delivery challan', purchase_order: 'Purchase order', credit_note: 'Credit note', debit_note: 'Debit note' }
  for (const doc of input.docs) if (inRange(doc.date, input.range)) out.push({ date: doc.date, kind: label[doc.kind], reference: doc.number, party: doc.partyName, moneyIn: 0, moneyOut: 0, amount: doc.total })
  return out.sort((a, b) => b.date.localeCompare(a.date))
}

export type StatementLine = { date: string; particulars: string; reference: string; debit: number; credit: number; balance: number }
/**
 * Party ledger. For a customer, bills are debits and receipts / credit notes credits (balance = they owe you);
 * for a supplier, purchases are credits and payments / debit notes debits (balance = you owe them).
 */
export function partyStatement(input: { party: Party; type: 'customer' | 'supplier'; invoices: Invoice[]; payments: Payment[]; purchases: PurchaseBill[]; notes: Doc[]; partyUid: string; range?: Range }) {
  const { party, type } = input
  const name = party.name.trim().toLowerCase()
  const lines: Omit<StatementLine, 'balance'>[] = []
  if (type === 'customer') {
    for (const invoice of input.invoices) if (live(invoice) && (invoice.customerId === party.id || (!invoice.customerId && invoice.customerName?.trim().toLowerCase() === name))) lines.push({ date: day(invoice.date), particulars: 'Sale', reference: invoice.number, debit: invoice.total, credit: 0 })
    for (const payment of input.payments) if (payment.type === 'in' && (payment.partyId === party.id || payment.partyId === input.partyUid || payment.partyName?.trim().toLowerCase() === name)) lines.push({ date: day(payment.date), particulars: payment.reference === 'initial_sale' ? 'Received with bill' : `Payment received (${payment.mode})`, reference: payment.invoiceNumber ?? '', debit: 0, credit: payment.amount })
    for (const note of input.notes) if (note.kind === 'credit_note' && (note.partyUid === input.partyUid || note.partyName.trim().toLowerCase() === name)) lines.push({ date: note.date, particulars: 'Credit note', reference: note.number, debit: 0, credit: note.total })
  } else {
    for (const bill of input.purchases) if (bill.supplierName.trim().toLowerCase() === name) lines.push({ date: bill.date, particulars: 'Purchase', reference: bill.number, debit: 0, credit: bill.total })
    for (const payment of input.payments) if (payment.type === 'out' && (payment.partyId === party.id || payment.partyId === input.partyUid || payment.partyName?.trim().toLowerCase() === name)) lines.push({ date: day(payment.date), particulars: payment.reference === 'initial_purchase' ? 'Paid with bill' : `Payment made (${payment.mode})`, reference: payment.invoiceNumber ?? '', debit: payment.amount, credit: 0 })
    for (const note of input.notes) if (note.kind === 'debit_note' && (note.partyUid === input.partyUid || note.partyName.trim().toLowerCase() === name)) lines.push({ date: note.date, particulars: 'Debit note', reference: note.number, debit: note.total, credit: 0 })
  }
  lines.sort((a, b) => a.date.localeCompare(b.date))
  const sign = type === 'customer' ? 1 : -1
  let balance = sign * (party.openingBalance ?? 0)
  let opening = balance
  const out: StatementLine[] = []
  for (const line of lines) {
    if (input.range && line.date < input.range.from) { balance += line.debit - line.credit; opening = balance; continue }
    if (input.range && line.date > input.range.to) continue
    balance += line.debit - line.credit
    out.push({ ...line, balance })
  }
  // Balance shown the way the app shows it: positive = receivable from a customer / payable to a supplier.
  const shown = (value: number) => sign * value
  return { opening: shown(opening), lines: out.map(line => ({ ...line, balance: shown(line.balance) })), closing: shown(balance), totalDebit: out.reduce((s, l) => s + l.debit, 0), totalCredit: out.reduce((s, l) => s + l.credit, 0) }
}

export type StockRow = { name: string; sku: string; unit: string; stock: number; cost: number; value: number; saleValue: number; status: 'out' | 'low' | 'ok' }
export function stockSummary(products: Product[]) {
  const rows = products.filter(product => !product.inactive).map((product): StockRow => {
    const cost = productCost(product)
    const stock = product.stock
    return { name: product.name, sku: product.sku ?? product.itemCode ?? '', unit: product.unit ?? 'pc', stock, cost, value: Math.round(Math.max(stock, 0) * cost), saleValue: Math.round(Math.max(stock, 0) * product.salePrice), status: stock <= 0 ? 'out' : stock <= (product.lowStockThreshold ?? 0) ? 'low' : 'ok' }
  }).sort((a, b) => a.name.localeCompare(b.name))
  return { rows, value: rows.reduce((s, r) => s + r.value, 0), saleValue: rows.reduce((s, r) => s + r.saleValue, 0), low: rows.filter(r => r.status === 'low').length, out: rows.filter(r => r.status === 'out').length }
}

/** Money movement: opening balance, money in, money out and closing for cash and bank (the app's cash flow). */
export function cashFlow(input: { payments: Payment[]; expenses: Expense[]; range: Range }) {
  const isCash = (mode: string) => mode === 'Cash'
  const totals = { openingCash: 0, openingBank: 0, inCash: 0, inBank: 0, outCash: 0, outBank: 0 }
  const months = new Map<string, { month: string; moneyIn: number; moneyOut: number }>()
  const add = (date: string, mode: string, amount: number, incoming: boolean) => {
    if (mode === 'Credit') return
    const d = day(date)
    if (d < input.range.from) { if (isCash(mode)) totals.openingCash += incoming ? amount : -amount; else totals.openingBank += incoming ? amount : -amount; return }
    if (d > input.range.to) return
    if (incoming) { if (isCash(mode)) totals.inCash += amount; else totals.inBank += amount } else { if (isCash(mode)) totals.outCash += amount; else totals.outBank += amount }
    const key = d.slice(0, 7)
    const month = months.get(key) ?? { month: key, moneyIn: 0, moneyOut: 0 }
    if (incoming) month.moneyIn += amount; else month.moneyOut += amount
    months.set(key, month)
  }
  // Expense payments are stored with the expense; skip their mirror rows in payments.
  for (const payment of input.payments) if (payment.type !== 'expense') add(payment.date, payment.mode, payment.amount, payment.type !== 'out')
  for (const expense of input.expenses) if (expense.category !== 'Purchase') add(expense.date, expense.mode, expense.amount, false)
  const moneyIn = totals.inCash + totals.inBank, moneyOut = totals.outCash + totals.outBank
  const opening = totals.openingCash + totals.openingBank
  return { ...totals, opening, moneyIn, moneyOut, closing: opening + moneyIn - moneyOut, closingCash: totals.openingCash + totals.inCash - totals.outCash, closingBank: totals.openingBank + totals.inBank - totals.outBank, months: [...months.values()].sort((a, b) => a.month.localeCompare(b.month)) }
}

/** Assets, liabilities and net worth today (the app's balanceSheet). */
export function balanceSheet(input: { invoices: Invoice[]; payments: Payment[]; expenses: Expense[]; purchases: PurchaseBill[]; products: Product[]; customers: Party[]; suppliers: Party[]; notes: Doc[] }) {
  const flow = cashFlow({ payments: input.payments, expenses: input.expenses, range: { from: '0000-01-01', to: '9999-12-31' } })
  const balances = invoiceBalances(input.invoices, input.payments)
  const openingReceivable = input.customers.reduce((s, c) => s + Math.max(0, c.openingBalance ?? 0), 0)
  const receivables = Math.max(0, [...balances.values()].reduce((s, b) => s + b.outstanding, 0) + openingReceivable
    - input.notes.filter(n => n.kind === 'credit_note').reduce((s, n) => s + n.total, 0))
  const stock = stockSummary(input.products).value
  const purchased = input.purchases.reduce((s, b) => s + b.total, 0)
  const paidOut = input.payments.filter(p => p.type === 'out').reduce((s, p) => s + p.amount, 0)
  const payables = Math.max(0, purchased - paidOut + input.suppliers.reduce((s, x) => s + Math.max(0, x.openingBalance ?? 0), 0) - input.notes.filter(n => n.kind === 'debit_note').reduce((s, n) => s + n.total, 0))
  const totalAssets = flow.closingCash + flow.closingBank + receivables + stock
  return { cash: flow.closingCash, bank: flow.closingBank, receivables, stock, totalAssets, payables, totalLiabilities: payables, equity: totalAssets - payables }
}

/**
 * Money taken with a bill or paid with a purchase lives on that record, not as a payment row, when a phone
 * created it. Add one payment per such bill so collections, cash flow and statements include it.
 */
export function withPaymentsAtBilling(invoices: Invoice[], purchases: PurchaseBill[], payments: Payment[]): Payment[] {
  const out = [...payments]
  const has = (reference: string, number: string) => payments.some(payment => payment.reference === reference && payment.invoiceNumber === number)
  for (const invoice of invoices) {
    // Only the money taken with the bill: later receipts are already in the list as their own payments.
    const atBilling = invoice.paidAtBilling ?? invoice.amountPaid ?? 0
    if (!live(invoice) || atBilling <= 0 || has('initial_sale', invoice.number)) continue
    out.push({ id: `bill-${invoice.id}`, type: 'in', reference: 'initial_sale', amount: atBilling, mode: invoice.paymentMode || 'Cash', date: invoice.date, invoiceId: invoice.id, invoiceNumber: invoice.number, partyType: 'customer', partyId: invoice.customerId ?? null, partyName: invoice.customerName })
  }
  for (const bill of purchases) {
    if (bill.paid <= 0 || has('initial_purchase', bill.number)) continue
    out.push({ id: `purchase-${bill.id}`, type: 'out', reference: 'initial_purchase', amount: bill.paid, mode: bill.mode === 'Credit' ? 'Cash' : bill.mode, date: bill.date, invoiceNumber: bill.number, partyType: 'supplier', partyName: bill.supplierName })
  }
  return out
}

/**
 * How much of each bill's paid amount was taken when the bill was made. The server raises a bill's paid amount
 * when a receipt settles it (as the app does), so the receipts it applied are taken back out here, split by the
 * receipt's allocations (or, without them, the bill it names).
 */
export function withPaidAtBilling(businessId: string, invoices: Invoice[], payments: Payment[], paymentLog: { uid: string; data: Record<string, unknown> }[]): Invoice[] {
  const byUid = new Map<string, Invoice>()
  const byNumber = new Map<string, Invoice>()
  for (const invoice of invoices) { byUid.set(refUid(businessId, invoice), invoice); byUid.set(invoice.id, invoice); byNumber.set(invoice.number.trim().toLowerCase(), invoice) }
  const logByUid = new Map(paymentLog.map(record => [record.uid, record.data]))
  const applied = new Map<string, number>()
  const add = (invoice: Invoice | undefined, amount: number) => { if (invoice && amount > 0) applied.set(invoice.id, (applied.get(invoice.id) ?? 0) + amount) }
  for (const payment of payments) {
    if (!payment.invoicesApplied || (payment.type ?? 'in') !== 'in') continue
    const data = logByUid.get(refUid(businessId, payment))
    const allocations = Array.isArray(data?.allocations) ? data.allocations as Record<string, unknown>[] : []
    if (allocations.length) {
      for (const part of allocations) {
        if (!part || typeof part !== 'object') continue
        const uid = String(part.invoice_uid ?? part.invoiceUid ?? part.invoice_id ?? part.invoiceId ?? '')
        const number = String(part.invoice_number ?? part.invoiceNumber ?? '').trim().toLowerCase()
        add((uid && byUid.get(uid)) || (number ? byNumber.get(number) : undefined), Math.round(Number(part.amount) || 0))
      }
    } else if (payment.invoiceId) {
      add(byUid.get(payment.invoiceId), payment.amount)
    }
  }
  return invoices.map(invoice => applied.has(invoice.id) ? { ...invoice, paidAtBilling: Math.max(0, (invoice.amountPaid ?? 0) - applied.get(invoice.id)!) } : invoice)
}

/** Comma-separated values with a header row, quoted for spreadsheets. */
export function toCsv(header: string[], rows: (string | number)[][]) {
  const cell = (value: string | number) => { const text = String(value); return /[",\n]/.test(text) ? `"${text.replaceAll('"', '""')}"` : text }
  return [header, ...rows].map(row => row.map(cell).join(',')).join('\r\n')
}

export type Gstr2bRow = { id: string; number: string; date: string; supplier: string; gstin: string; phone: string; value: number; taxable: number; igst: number; cgst: number; sgst: number; eligible: boolean; matched: boolean }
/**
 * GSTR-2B check, as the app does it (Repository.getGstr2bData): a purchase from a supplier with a valid GSTIN
 * is matched and its GST is eligible credit; otherwise it is missing in 2B. IGST when the supplier is in another state.
 */
export function gstr2b(purchases: PurchaseBill[], suppliers: Party[], businessState: string | null | undefined, range: Range): Gstr2bRow[] {
  const byName = new Map(suppliers.map(supplier => [supplier.name.trim().toLowerCase(), supplier]))
  const home = (businessState ?? '').trim().toLowerCase()
  return purchases.filter(bill => bill.date >= range.from && bill.date <= range.to).sort((a, b) => b.date.localeCompare(a.date)).map(bill => {
    const supplier = byName.get(bill.supplierName.trim().toLowerCase())
    const gstin = supplier?.gstin?.trim() ?? ''
    const state = supplier?.state?.trim().toLowerCase() ?? ''
    let taxable = 0, tax = 0
    for (const line of bill.lines) { const base = Math.round(line.price * line.quantity); taxable += base; tax += Math.round(base * line.gstRate / 100) }
    if (!taxable) taxable = bill.total
    const inter = !!state && !!home && state !== home
    const matched = gstin.length >= 15
    return { id: bill.id, number: bill.number, date: bill.date, supplier: bill.supplierName || 'Supplier', gstin, phone: supplier?.phone ?? '', value: bill.total, taxable, igst: inter ? tax : 0, cgst: inter ? 0 : Math.floor(tax / 2), sgst: inter ? 0 : Math.floor(tax / 2), eligible: matched && tax > 0, matched }
  })
}

export type BillProfitRow = { id: string; number: string; date: string; customer: string; sale: number; cost: number; profit: number }
/** Profit on each bill in the period: value before tax minus the items' average purchase cost. Newest first. */
export function billWiseProfit(invoices: Invoice[], products: Product[], range: Range): BillProfitRow[] {
  return invoices.filter(invoice => live(invoice) && inRange(invoice.date, range)).sort((a, b) => b.date.localeCompare(a.date)).map(invoice => {
    const sale = (invoice.taxable ?? 0) > 0 ? invoice.taxable! : invoice.total
    const cost = costOfSales([invoice], products)
    return { id: invoice.id, number: invoice.number, date: invoice.date, customer: invoice.customerName || 'Walk-in', sale, cost, profit: sale - cost }
  })
}
