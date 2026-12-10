/** Tally Prime XML import file, ported from app/lib/features/reports/tally_export_service.dart. */
import type { Expense, Invoice, Party, Payment } from './model.js'
import type { PurchaseBill } from './purchases.js'

export type TallyFilter = { from?: string; to?: string; sales: boolean; purchases: boolean; receipts: boolean; payments: boolean; masters: boolean }
export type TallySummary = { sales: number; purchases: number; receipts: number; payments: number; ledgers: number; vouchers: number; xml: string }

export const xmlEscape = (input: string) => input.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&apos;')
export const tallyDate = (iso: string) => iso.split('T')[0].replace(/-/g, '').trim().slice(0, 8)
export const tallyRupees = (paise: number) => (Math.abs(paise) / 100).toFixed(2)
const inRange = (date: string, filter: TallyFilter) => { const d = date.slice(0, 10); return (!filter.from || d >= filter.from) && (!filter.to || d <= filter.to) }
const cashOrBank = (mode?: string | null) => mode === 'Bank' ? 'Bank Account' : 'Cash'

export function buildTallyXml(input: { companyName: string; customers: Party[]; suppliers: Party[]; invoices: Invoice[]; purchases: PurchaseBill[]; expenses: Expense[]; payments: Payment[]; filter: TallyFilter }): TallySummary {
  const { filter } = input
  const out: string[] = []
  const w = (line: string) => out.push(line)
  const entry = (ledger: string, positive: boolean, amount: string, bill?: string) => {
    w('            <ALLLEDGERENTRIES.LIST>')
    w(`              <LEDGERNAME>${xmlEscape(ledger)}</LEDGERNAME>`)
    w(`              <ISDEEMEDPOSITIVE>${positive ? 'Yes' : 'No'}</ISDEEMEDPOSITIVE>`)
    w(`              <AMOUNT>${amount}</AMOUNT>`)
    if (bill) { w('              <BILLALLOCATIONS.LIST>'); w(`                <NAME>${xmlEscape(bill)}</NAME>`); w('                <BILLTYPE>New Ref</BILLTYPE>'); w(`                <AMOUNT>${amount}</AMOUNT>`); w('              </BILLALLOCATIONS.LIST>') }
    w('            </ALLLEDGERENTRIES.LIST>')
  }
  const ledger = (name: string, parent: string, party?: Party) => {
    w('        <TALLYMESSAGE xmlns:UDF="TallyUDF">')
    w(`          <LEDGER NAME="${xmlEscape(name)}" ACTION="Create">`)
    w(`            <NAME>${xmlEscape(name)}</NAME>`)
    w(`            <PARENT>${xmlEscape(parent)}</PARENT>`)
    w(`            <ISBILLWISEON>${party ? 'Yes' : 'No'}</ISBILLWISEON>`)
    w('            <AFFECTSSTOCK>No</AFFECTSSTOCK>')
    if (party) {
      w('            <COUNTRYNAME>India</COUNTRYNAME>')
      if (party.state) w(`            <LEDSTATENAME>${xmlEscape(party.state)}</LEDSTATENAME>`)
      if (party.gstin) w(`            <PARTYGSTIN>${xmlEscape(party.gstin)}</PARTYGSTIN>`)
    }
    w('          </LEDGER>')
    w('        </TALLYMESSAGE>')
  }
  const voucher = (type: string, date: string, number: string, party: string, narration: string, body: () => void, invoiceView = false) => {
    w('        <TALLYMESSAGE xmlns:UDF="TallyUDF">')
    w(`          <VOUCHER VCHTYPE="${type}" ACTION="Create"${invoiceView ? ' OBJVIEW="Invoice Voucher View"' : ''}>`)
    w(`            <DATE>${tallyDate(date)}</DATE>`)
    w(`            <VOUCHERTYPENAME>${type}</VOUCHERTYPENAME>`)
    w(`            <VOUCHERNUMBER>${xmlEscape(number)}</VOUCHERNUMBER>`)
    if (type === 'Sales' || type === 'Purchase') w(`            <REFERENCE>${xmlEscape(number)}</REFERENCE>`)
    w(`            <PARTYLEDGERNAME>${xmlEscape(party)}</PARTYLEDGERNAME>`)
    if (invoiceView) { w('            <PERSISTEDVIEW>Invoice Voucher View</PERSISTEDVIEW>'); w('            <ISINVOICE>Yes</ISINVOICE>') }
    w(`            <NARRATION>${narration}</NARRATION>`)
    body()
    w('          </VOUCHER>')
    w('        </TALLYMESSAGE>')
  }

  // Cancelled bills are left out: Tally would book them as sales.
  const invoices = filter.sales ? input.invoices.filter(invoice => invoice.status?.toLowerCase() !== 'cancelled' && inRange(invoice.date, filter)) : []
  const purchases = filter.purchases ? input.purchases.filter(bill => inRange(bill.date, filter)) : []
  const expenses = filter.payments ? input.expenses.filter(expense => expense.category !== 'Purchase' && inRange(expense.date, filter)) : []
  const moneyRows = input.payments.filter(payment => payment.type?.toLowerCase() !== 'expense' && inRange(payment.date, filter))
  const receipts = filter.receipts ? moneyRows.filter(payment => payment.type === 'in' || payment.partyType === 'customer') : []
  const paymentsOut = filter.payments ? moneyRows.filter(payment => !(payment.type === 'in' || payment.partyType === 'customer')) : []

  w('<?xml version="1.0" encoding="UTF-8"?>')
  w('<ENVELOPE>'); w('  <HEADER>'); w('    <TALLYREQUEST>Import Data</TALLYREQUEST>'); w('  </HEADER>')
  w('  <BODY>'); w('    <IMPORTDATA>'); w('      <REQUESTDESC>'); w('        <REPORTNAME>All Masters</REPORTNAME>'); w('        <STATICVARIABLES>')
  w(`          <SVCURRENTCOMPANY>${xmlEscape(input.companyName)}</SVCURRENTCOMPANY>`)
  w('        </STATICVARIABLES>'); w('      </REQUESTDESC>'); w('      <REQUESTDATA>')

  let ledgers = 0
  if (filter.masters) {
    for (const [name, parent] of [['Sales Account', 'Sales Accounts'], ['Purchase Account', 'Purchase Accounts'], ['CGST', 'Duties & Taxes'], ['SGST', 'Duties & Taxes'], ['IGST', 'Duties & Taxes'], ['Round Off', 'Indirect Expenses'], ['Cash', 'Cash-in-Hand'], ['Bank Account', 'Bank Accounts']]) { ledger(name, parent); ledgers++ }
    for (const party of input.customers.filter(item => !item.inactive)) { ledger(party.name, 'Sundry Debtors', party); ledgers++ }
    for (const party of input.suppliers.filter(item => !item.inactive)) { ledger(party.name, 'Sundry Creditors', party); ledgers++ }
  }

  for (const invoice of invoices) {
    const party = invoice.customerName?.trim() || 'Cash Customer'
    voucher('Sales', invoice.date, invoice.number, party, `Tax Invoice ${xmlEscape(invoice.number)}`, () => {
      entry(party, true, `-${tallyRupees(invoice.total)}`, invoice.number)
      entry('Sales Account', false, tallyRupees(invoice.taxable ?? invoice.subtotal))
      if ((invoice.cgst ?? 0) > 0) entry('CGST', false, tallyRupees(invoice.cgst!))
      if ((invoice.sgst ?? 0) > 0) entry('SGST', false, tallyRupees(invoice.sgst!))
      if ((invoice.igst ?? 0) > 0) entry('IGST', false, tallyRupees(invoice.igst!))
      const roundOff = invoice.roundOff ?? 0
      if (roundOff !== 0) entry('Round Off', roundOff < 0, `${roundOff < 0 ? '-' : ''}${tallyRupees(roundOff)}`)
      for (const line of invoice.items ?? []) {
        const qty = line.quantity > 0 ? line.quantity : 1
        const unit = line.unit || 'pcs'
        w('            <ALLINVENTORYENTRIES.LIST>')
        w(`              <STOCKITEMNAME>${xmlEscape(line.name || 'Item')}</STOCKITEMNAME>`)
        w('              <ISDEEMEDPOSITIVE>No</ISDEEMEDPOSITIVE>')
        w(`              <RATE>${tallyRupees(line.price)}/${unit}</RATE>`)
        w(`              <ACTUALQTY>${qty} ${unit}</ACTUALQTY>`)
        w(`              <BILLEDQTY>${qty} ${unit}</BILLEDQTY>`)
        w(`              <AMOUNT>${tallyRupees(Math.round(line.price * qty))}</AMOUNT>`)
        w('            </ALLINVENTORYENTRIES.LIST>')
      }
    }, true)
  }
  for (const bill of purchases) {
    const supplier = bill.supplierName?.trim() || 'Supplier'
    voucher('Purchase', bill.date, bill.number, supplier, `Purchase Bill ${xmlEscape(bill.number)} - ${xmlEscape(bill.notes ?? '')}`, () => {
      entry(supplier, false, tallyRupees(bill.total), bill.number)
      entry('Purchase Account', true, `-${tallyRupees(bill.total)}`)
    })
  }
  for (const receipt of receipts) {
    const party = receipt.partyName?.trim() || 'Customer'
    voucher('Receipt', receipt.date, receipt.reference && !['receipt', 'initial_sale'].includes(receipt.reference) ? receipt.reference : `RCPT-${receipt.invoiceNumber || receipt.id.slice(-6)}`, party, `Payment received from ${xmlEscape(party)} - ${xmlEscape(receipt.notes ?? '')}`, () => {
      entry(cashOrBank(receipt.mode), true, `-${tallyRupees(receipt.amount)}`)
      entry(party, false, tallyRupees(receipt.amount))
    })
  }
  for (const payment of paymentsOut) {
    const party = payment.partyName?.trim() || 'Supplier'
    voucher('Payment', payment.date, payment.reference && !['receipt', 'initial_purchase'].includes(payment.reference) ? payment.reference : `PAY-${payment.invoiceNumber || payment.id.slice(-6)}`, party, `Payment made to ${xmlEscape(party)} - ${xmlEscape(payment.notes ?? '')}`, () => {
      entry(party, true, `-${tallyRupees(payment.amount)}`)
      entry(cashOrBank(payment.mode), false, tallyRupees(payment.amount))
    })
  }
  for (const expense of expenses) {
    const account = expense.category || 'General Expenses'
    voucher('Payment', expense.date, `EXP-${expense.id.slice(-6)}`, account, `Expense: ${xmlEscape(expense.description || account)}`, () => {
      entry(account, true, `-${tallyRupees(expense.amount)}`)
      entry(cashOrBank(expense.mode), false, tallyRupees(expense.amount))
    })
  }
  w('      </REQUESTDATA>'); w('    </IMPORTDATA>'); w('  </BODY>'); w('</ENVELOPE>')
  return { sales: invoices.length, purchases: purchases.length, receipts: receipts.length, payments: paymentsOut.length + expenses.length, ledgers, vouchers: invoices.length + purchases.length + receipts.length + paymentsOut.length + expenses.length, xml: out.join('\n') + '\n' }
}
