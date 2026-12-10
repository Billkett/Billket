import { useState, type ReactNode } from 'react'
import { keepPreviousData, useQuery } from '@tanstack/react-query'
import { BarChart3, BookOpen, Boxes, CalendarDays, Download, FileSpreadsheet, Landmark, Printer, ReceiptIndianRupee, Scale, TrendingUp, Users, Wallet } from 'lucide-react'
import { api, businessQueryKey, type Business } from '../../lib/api'
import { presetRange, toCsv, type BillProfitRow, type DayBookEntry, type GstSummary, type Gstr1Row, type Gstr2bRow, type HsnRow, type Preset, type ProfitAndLoss, type Range, type balanceSheet, type cashFlow, type partyStatement, type salesSummary, type stockSummary } from '../../lib/reports'
import type { TallyFilter, TallySummary } from '../../lib/tally'
import { Sk, SkeletonTable } from '../../components/Skeleton'
import './ReportsPage.css'

const currency = new Intl.NumberFormat('en-IN', { style: 'currency', currency: 'INR', maximumFractionDigits: 2 })
const money = (paise = 0) => currency.format(paise / 100)
const shortDate = (value: string) => { const d = new Date(value); return Number.isNaN(d.getTime()) ? value : d.toLocaleDateString('en-IN', { day: '2-digit', month: 'short', year: 'numeric' }) }
const rupees = (paise: number) => (paise / 100).toFixed(2)

type ReportId = 'gstr2b' | 'tally' | 'pl' | 'sales' | 'billprofit' | 'daybook' | 'party' | 'stock' | 'balance' | 'cashflow' | 'gstr1' | 'gstr3b' | 'hsn'
const REPORTS: { id: ReportId; label: string; group: string; icon: typeof BarChart3; dated: boolean }[] = [
  { id: 'pl', label: 'Profit & loss', group: 'Business', icon: TrendingUp, dated: true },
  { id: 'balance', label: 'Balance sheet', group: 'Business', icon: Scale, dated: false },
  { id: 'cashflow', label: 'Cash flow', group: 'Business', icon: Wallet, dated: true },
  { id: 'sales', label: 'Sales summary', group: 'Transactions', icon: ReceiptIndianRupee, dated: true },
  { id: 'billprofit', label: 'Bill-wise profit', group: 'Transactions', icon: BarChart3, dated: true },
  { id: 'daybook', label: 'Day book', group: 'Transactions', icon: BookOpen, dated: true },
  { id: 'party', label: 'Party statement', group: 'Parties & items', icon: Users, dated: true },
  { id: 'stock', label: 'Stock summary', group: 'Parties & items', icon: Boxes, dated: false },
  { id: 'gstr1', label: 'GSTR-1', group: 'GST', icon: FileSpreadsheet, dated: true },
  { id: 'gstr3b', label: 'GSTR-3B summary', group: 'GST', icon: Landmark, dated: true },
  { id: 'gstr2b', label: 'GSTR-2B matching', group: 'GST', icon: FileSpreadsheet, dated: true },
  { id: 'hsn', label: 'HSN summary', group: 'GST', icon: FileSpreadsheet, dated: true },
  { id: 'tally', label: 'Tally export', group: 'Export', icon: Download, dated: true },
]
const PRESETS: [Exclude<Preset, 'custom'>, string][] = [['today', 'Today'], ['week', 'This week'], ['month', 'This month'], ['last_month', 'Last month'], ['quarter', 'This quarter'], ['fy', 'This FY']]

function download(name: string, csv: string) {
  const url = URL.createObjectURL(new Blob(['﻿', csv], { type: 'text/csv;charset=utf-8' }))
  const link = Object.assign(document.createElement('a'), { href: url, download: name })
  document.body.append(link); link.click(); link.remove(); URL.revokeObjectURL(url)
}

export function ReportsPage({ business }: { business: Business }) {
  const [report, setReport] = useState<ReportId>('pl')
  const [preset, setPreset] = useState<Preset>('month')
  const [custom, setCustom] = useState<Range>(() => presetRange('month'))
  const range = preset === 'custom' ? custom : presetRange(preset)

  const meta = REPORTS.find(item => item.id === report)!
  const groups = [...new Set(REPORTS.map(item => item.group))]
  return <section className="reports-page">
    <div className="sales-title-row"><div><div className="eyebrow"><span/> FINANCE</div><h1>Reports</h1><p>Profit, GST returns, statements and stock for <b>{business.name}</b>, from the same records as your app.</p></div></div>
    <div className="reports-layout">
      <nav className="reports-menu" aria-label="Reports">{groups.map(group => <div key={group}><p>{group}</p>{REPORTS.filter(item => item.group === group).map(item => <button key={item.id} className={report === item.id ? 'active' : ''} onClick={() => setReport(item.id)}><item.icon size={16}/>{item.label}</button>)}</div>)}</nav>
      <div className="reports-body">
        <header className="reports-head">
          <div><p className="reports-print-brand"><b>{business.name}</b>{business.gstin && <> · GSTIN {business.gstin}</>}</p><h2>{meta.label}</h2><span>{meta.dated ? `${shortDate(range.from)} – ${shortDate(range.to)}` : 'As of today'}</span></div>
          <div className="reports-tools"><button className="secondary-button" onClick={() => { const before = document.title; document.title = `${meta.label} ${business.name}`; window.print(); document.title = before }}><Printer size={15}/> Print / PDF</button></div>
        </header>
        {meta.dated && <div className="reports-range" role="group" aria-label="Period"><CalendarDays size={15}/>{PRESETS.map(([value, label]) => <button key={value} className={preset === value ? 'active' : ''} onClick={() => setPreset(value)}>{label}</button>)}<button className={preset === 'custom' ? 'active' : ''} onClick={() => { setCustom(range); setPreset('custom') }}>Custom</button>
          {preset === 'custom' && <span className="reports-custom"><input type="date" value={custom.from} max={custom.to} onChange={event => setCustom(current => ({ ...current, from: event.target.value }))} aria-label="From" /> – <input type="date" value={custom.to} min={custom.from} onChange={event => setCustom(current => ({ ...current, to: event.target.value }))} aria-label="To" /></span>}</div>}
        <Report key={report} id={report} range={range} business={business} />
      </div>
    </div>
  </section>
}

type Party = { id: string; name: string }
type PartyReport = { parties: Party[]; party: Party | null; statement: ReturnType<typeof partyStatement> | null }

function Loading() {
  return <div className="reports-card"><div className="reports-kpis">{[0, 1, 2, 3].map(index => <div key={index} className="reports-kpi"><Sk w={90} h={13} /><Sk w={130} h={26} r={7} /></div>)}</div><SkeletonTable label="Loading report" rows={6} columns={4} /></div>
}

function Kpi({ label, value, tone }: { label: string; value: string; tone?: 'good' | 'bad' | 'brand' }) {
  return <div className={`reports-kpi ${tone ?? ''}`}><span>{label}</span><b>{value}</b></div>
}

function Table({ title, header, rows, csvName, align, empty = 'Nothing recorded in this period.', foot }: { title?: string; header: string[]; rows: (string | number)[][]; csvName: string; align?: ('l' | 'r')[]; empty?: string; foot?: (string | number)[] }) {
  const display = (value: string | number) => typeof value === 'number' ? money(value) : value
  return <div className="reports-card">
    <div className="reports-card-head"><h3>{title ?? `${rows.length} row${rows.length === 1 ? '' : 's'}`}</h3><button className="text-button" disabled={!rows.length} onClick={() => download(csvName, toCsv(header, rows.map(row => row.map(value => typeof value === 'number' ? rupees(value) : value))))}><Download size={14}/> Export CSV</button></div>
    {rows.length === 0 ? <p className="reports-empty">{empty}</p> : <div className="reports-table-wrap"><table className="reports-table"><thead><tr>{header.map((cell, index) => <th key={cell} className={align?.[index] === 'r' ? 'num' : ''}>{cell}</th>)}</tr></thead>
      <tbody>{rows.map((row, index) => <tr key={index}>{row.map((cell, column) => <td key={column} className={align?.[column] === 'r' ? 'num' : ''}>{display(cell)}</td>)}</tr>)}</tbody>
      {foot && <tfoot><tr>{foot.map((cell, column) => <td key={column} className={align?.[column] === 'r' ? 'num' : ''}>{display(cell)}</td>)}</tr></tfoot>}</table></div>}
  </div>
}

function Lines({ rows }: { rows: [string, number, ('total' | 'sub' | 'neg')?][] }) {
  return <div className="reports-card reports-lines">{rows.map(([label, value, style], index) => <div key={index} className={style ?? ''}><span>{label}</span><b>{style === 'neg' && value > 0 ? `− ${money(value)}` : money(value)}</b></div>)}</div>
}

function Report({ id, range, business }: { id: ReportId; range: Range; business: Business }): ReactNode {
  const [partyType, setPartyType] = useState<'customer' | 'supplier'>('customer')
  const [partyId, setPartyId] = useState('')
  const [gstTab, setGstTab] = useState<'b2b' | 'b2c'>('b2b')
  const [twoBTab, setTwoBTab] = useState<'all' | 'matched' | 'missing'>('all')
  const [tally, setTally] = useState<Omit<TallyFilter, 'from' | 'to'>>({ masters: true, sales: true, purchases: true, receipts: true, payments: true })
  const stamp = `${range.from}_to_${range.to}`
  const dated = REPORTS.find(item => item.id === id)!.dated
  const params = new URLSearchParams(dated ? { from: range.from, to: range.to } : {})
  if (id === 'party') { params.set('partyType', partyType); if (partyId) params.set('partyId', partyId) }
  if (id === 'tally') for (const [name, on] of Object.entries(tally)) params.set(name, on ? '1' : '0')
  const query = useQuery({ queryKey: [...businessQueryKey(business.id, 'report'), id, params.toString()], queryFn: () => api.report(id, params), staleTime: 30_000, placeholderData: keepPreviousData })
  if (query.isError && !query.data) return <div className="reports-card reports-empty">This report could not be loaded. Check your connection and try again. <button className="text-button" onClick={() => void query.refetch()}>Retry</button></div>
  if (!query.data) return <Loading />
  const result: unknown = query.data
  switch (id) {
    case 'pl': {
      const pl = result as ProfitAndLoss
      return <>
        <div className="reports-kpis"><Kpi label="Net sales" value={money(pl.netSales)} tone="brand" /><Kpi label="Gross profit" value={money(pl.grossProfit)} tone={pl.grossProfit >= 0 ? 'good' : 'bad'} /><Kpi label="Expenses" value={money(pl.totalExpenses)} /><Kpi label="Net profit" value={money(pl.netProfit)} tone={pl.netProfit >= 0 ? 'good' : 'bad'} /></div>
        <Lines rows={[['Sales (before tax)', pl.grossSales], ['Sales returns', pl.salesReturn, 'neg'], ['Net sales', pl.netSales, 'sub'], ['Cost of goods sold', pl.cogs, 'neg'], ['Gross profit', pl.grossProfit, 'sub'], ...pl.expenses.map(([name, amount]) => [name, amount, 'neg'] as [string, number, 'neg']), ['Total expenses', pl.totalExpenses, 'neg'], ['Net profit', pl.netProfit, 'total']]} />
        <div className="reports-kpis small"><Kpi label="Purchases" value={money(pl.purchases)} /><Kpi label="GST collected" value={money(pl.taxCollected)} /><Kpi label="Money collected" value={money(pl.collected)} /></div>
        <p className="reports-note">Cost of goods uses each product’s average purchase cost, as the app does.</p>
      </>
    }
    case 'balance': {
      const sheet = result as ReturnType<typeof balanceSheet>
      return <>
        <div className="reports-kpis"><Kpi label="Total assets" value={money(sheet.totalAssets)} tone="brand" /><Kpi label="Liabilities" value={money(sheet.totalLiabilities)} /><Kpi label="Net worth" value={money(sheet.equity)} tone={sheet.equity >= 0 ? 'good' : 'bad'} /></div>
        <div className="reports-two"><Lines rows={[['Cash in hand', sheet.cash], ['Bank & UPI', sheet.bank], ['Receivables', sheet.receivables], ['Stock value', sheet.stock], ['Total assets', sheet.totalAssets, 'total']]} /><Lines rows={[['Payable to suppliers', sheet.payables], ['Total liabilities', sheet.totalLiabilities, 'sub'], ['Net worth (assets − liabilities)', sheet.equity, 'total']]} /></div>
      </>
    }
    case 'cashflow': {
      const flow = result as ReturnType<typeof cashFlow>
      return <>
        <div className="reports-kpis"><Kpi label="Opening balance" value={money(flow.opening)} /><Kpi label="Money in" value={money(flow.moneyIn)} tone="good" /><Kpi label="Money out" value={money(flow.moneyOut)} tone="bad" /><Kpi label="Closing balance" value={money(flow.closing)} tone="brand" /></div>
        <div className="reports-two"><Lines rows={[['Opening cash', flow.openingCash], ['Cash received', flow.inCash], ['Cash paid', flow.outCash, 'neg'], ['Closing cash', flow.closingCash, 'total']]} /><Lines rows={[['Opening bank', flow.openingBank], ['Bank & UPI received', flow.inBank], ['Bank & UPI paid', flow.outBank, 'neg'], ['Closing bank', flow.closingBank, 'total']]} /></div>
        <Table title="By month" header={['Month', 'Money in', 'Money out', 'Net']} align={['l', 'r', 'r', 'r']} rows={flow.months.map(month => [month.month, month.moneyIn, month.moneyOut, month.moneyIn - month.moneyOut])} csvName={`cash-flow_${stamp}.csv`} />
      </>
    }
    case 'sales': {
      const summary = result as ReturnType<typeof salesSummary>
      const totals = summary.days.reduce((t, d) => ({ count: t.count + d.count, taxable: t.taxable + d.taxable, tax: t.tax + d.tax, total: t.total + d.total, received: t.received + d.received }), { count: 0, taxable: 0, tax: 0, total: 0, received: 0 })
      return <>
        <div className="reports-kpis"><Kpi label="Invoices" value={totals.count.toLocaleString('en-IN')} /><Kpi label="Sales" value={money(totals.total)} tone="brand" /><Kpi label="GST" value={money(totals.tax)} /><Kpi label="Received" value={money(totals.received)} tone="good" /></div>
        <Table title="Day-wise sales" header={['Date', 'Invoices', 'Taxable', 'GST', 'Total', 'Received']} align={['l', 'r', 'r', 'r', 'r', 'r']} rows={summary.days.map(d => [shortDate(d.date), String(d.count), d.taxable, d.tax, d.total, d.received])} foot={['Total', String(totals.count), totals.taxable, totals.tax, totals.total, totals.received]} csvName={`sales-summary_${stamp}.csv`} />
        <Table title="Items sold" header={['Item', 'Quantity', 'Revenue (before tax)']} align={['l', 'r', 'r']} rows={summary.items.map(item => [item.name, String(item.quantity), item.revenue])} csvName={`items-sold_${stamp}.csv`} />
      </>
    }
    case 'billprofit': {
      const rows = (result as { rows: BillProfitRow[] }).rows.map(row => [row.number, shortDate(row.date), row.customer, row.sale, row.cost, row.profit, row.sale ? `${((row.profit / row.sale) * 100).toFixed(1)}%` : '—'] as (string | number)[])
      const sale = rows.reduce((s, r) => s + (r[3] as number), 0), cost = rows.reduce((s, r) => s + (r[4] as number), 0)
      return <>
        <div className="reports-kpis"><Kpi label="Sales (before tax)" value={money(sale)} tone="brand" /><Kpi label="Cost" value={money(cost)} /><Kpi label="Profit" value={money(sale - cost)} tone={sale - cost >= 0 ? 'good' : 'bad'} /></div>
        <Table header={['Invoice', 'Date', 'Customer', 'Sale value', 'Cost', 'Profit', 'Margin']} align={['l', 'l', 'l', 'r', 'r', 'r', 'r']} rows={rows} foot={['Total', '', '', sale, cost, sale - cost, sale ? `${(((sale - cost) / sale) * 100).toFixed(1)}%` : '—']} csvName={`bill-wise-profit_${stamp}.csv`} />
      </>
    }
    case 'daybook': {
      const entries = (result as { entries: DayBookEntry[] }).entries
      const moneyIn = entries.reduce((s, e) => s + e.moneyIn, 0), moneyOut = entries.reduce((s, e) => s + e.moneyOut, 0)
      return <>
        <div className="reports-kpis"><Kpi label="Entries" value={entries.length.toLocaleString('en-IN')} /><Kpi label="Money in" value={money(moneyIn)} tone="good" /><Kpi label="Money out" value={money(moneyOut)} tone="bad" /><Kpi label="Net" value={money(moneyIn - moneyOut)} tone="brand" /></div>
        <Table header={['Date', 'Type', 'Reference', 'Party', 'Amount', 'Money in', 'Money out']} align={['l', 'l', 'l', 'l', 'r', 'r', 'r']} rows={entries.map(e => [shortDate(e.date), e.kind, e.reference, e.party, e.amount, e.moneyIn, e.moneyOut])} csvName={`day-book_${stamp}.csv`} />
      </>
    }
    case 'party': {
      const { parties: list, party, statement } = result as PartyReport
      return <>
        <div className="reports-party"><div className="reports-seg">{(['customer', 'supplier'] as const).map(type => <button key={type} className={partyType === type ? 'active' : ''} onClick={() => { setPartyType(type); setPartyId('') }}>{type === 'customer' ? 'Customers' : 'Suppliers'}</button>)}</div>
          <select value={party?.id ?? ''} onChange={event => setPartyId(event.target.value)} aria-label="Party">{list.map(item => <option key={item.id} value={item.id}>{item.name}</option>)}</select></div>
        {!statement ? <div className="reports-card reports-empty">No {partyType}s yet.</div> : <>
          <div className="reports-kpis"><Kpi label="Opening balance" value={money(statement.opening)} /><Kpi label={partyType === 'customer' ? 'Billed' : 'Paid / returned'} value={money(statement.totalDebit)} /><Kpi label={partyType === 'customer' ? 'Received / returned' : 'Purchased'} value={money(statement.totalCredit)} /><Kpi label={statement.closing >= 0 ? (partyType === 'customer' ? 'To receive' : 'To pay') : 'Advance'} value={money(Math.abs(statement.closing))} tone="brand" /></div>
          <Table title={`${party!.name} — statement`} header={['Date', 'Particulars', 'Reference', 'Debit', 'Credit', 'Balance']} align={['l', 'l', 'l', 'r', 'r', 'r']} rows={statement.lines.map(line => [shortDate(line.date), line.particulars, line.reference, line.debit, line.credit, line.balance])} foot={['Closing', '', '', statement.totalDebit, statement.totalCredit, statement.closing]} csvName={`statement_${party!.name.replace(/\W+/g, '-')}_${stamp}.csv`} />
        </>}
      </>
    }
    case 'stock': {
      const stock = result as ReturnType<typeof stockSummary>
      return <>
        <div className="reports-kpis"><Kpi label="Stock value (cost)" value={money(stock.value)} tone="brand" /><Kpi label="Stock value (sale price)" value={money(stock.saleValue)} /><Kpi label="Low stock" value={String(stock.low)} tone={stock.low ? 'bad' : undefined} /><Kpi label="Out of stock" value={String(stock.out)} tone={stock.out ? 'bad' : undefined} /></div>
        <Table header={['Item', 'SKU', 'Stock', 'Avg cost', 'Value at cost', 'Value at sale price']} align={['l', 'l', 'r', 'r', 'r', 'r']} rows={stock.rows.map(row => [row.name, row.sku, `${row.stock} ${row.unit}`, row.cost, row.value, row.saleValue])} foot={['Total', '', '', '', stock.value, stock.saleValue]} csvName="stock-summary.csv" empty="No products yet." />
        <p className="reports-note">Stock shows the quantity last synced from your phones.</p>
      </>
    }
    case 'gstr1': {
      const g = result as { b2b: Gstr1Row[]; b2c: Gstr1Row[] }
      const rows = gstTab === 'b2b' ? g.b2b : g.b2c
      const sum = (key: 'taxable' | 'cgst' | 'sgst' | 'igst' | 'total') => rows.reduce((s, r) => s + r[key], 0)
      return <>
        <div className="reports-kpis"><Kpi label="B2B invoices" value={String(g.b2b.length)} /><Kpi label="B2C invoices" value={String(g.b2c.length)} /><Kpi label="Taxable value" value={money([...g.b2b, ...g.b2c].reduce((s, r) => s + r.taxable, 0))} tone="brand" /><Kpi label="Tax" value={money([...g.b2b, ...g.b2c].reduce((s, r) => s + r.cgst + r.sgst + r.igst, 0))} /></div>
        <div className="reports-seg">{(['b2b', 'b2c'] as const).map(tab => <button key={tab} className={gstTab === tab ? 'active' : ''} onClick={() => setGstTab(tab)}>{tab === 'b2b' ? 'B2B (with GSTIN)' : 'B2C'}</button>)}</div>
        <Table header={['Invoice', 'Date', 'Party', 'GSTIN', 'Place of supply', 'Rate', 'Taxable', 'CGST', 'SGST', 'IGST', 'Total']} align={['l', 'l', 'l', 'l', 'l', 'l', 'r', 'r', 'r', 'r', 'r']} rows={rows.map(r => [r.number, shortDate(r.date), r.party, r.gstin || '—', r.placeOfSupply || business.state || '—', r.rate, r.taxable, r.cgst, r.sgst, r.igst, r.total])} foot={['Total', '', '', '', '', '', sum('taxable'), sum('cgst'), sum('sgst'), sum('igst'), sum('total')]} csvName={`gstr1-${gstTab}_${stamp}.csv`} />
      </>
    }
    case 'gstr3b': {
      const g = result as GstSummary
      return <>
        <div className="reports-kpis"><Kpi label="Output tax" value={money(g.outputTax)} /><Kpi label="Input tax credit" value={money(g.inputTax)} tone="good" /><Kpi label="Net GST payable" value={money(g.netPayable)} tone="brand" /></div>
        <Table title="3.1 Outward supplies and 4. Eligible ITC" header={['Section', 'Taxable value', 'CGST', 'SGST', 'IGST']} align={['l', 'r', 'r', 'r', 'r']} rows={[['Outward taxable supplies', g.outputTaxable, g.outputCgst, g.outputSgst, g.outputIgst], ['Input tax credit (purchases)', g.inputTaxable, g.inputCgst, g.inputSgst, 0], ['Net tax payable', 0, g.netCgst, g.netSgst, g.netIgst]]} csvName={`gstr3b_${stamp}.csv`} />
        <p className="reports-note">{g.invoices} invoices ({g.b2b} B2B, {g.b2c} B2C). Credit notes in this period carry {money(g.creditNoteTax)} of GST. Input credit is split equally between CGST and SGST, as in the app — check against GSTR-2B before filing.</p>
      </>
    }
    case 'tally': {
      const tallyOut = result as TallySummary
      const options: [keyof typeof tally, string, string][] = [['masters', 'Ledgers', 'Sales, purchase, GST, cash and bank ledgers, plus every customer and supplier'], ['sales', 'Sales invoices', 'With GST split, round-off and items'], ['purchases', 'Purchase bills', 'Booked against the purchase account'], ['receipts', 'Receipts', 'Money received from customers'], ['payments', 'Payments & expenses', 'Money paid to suppliers and shop expenses']]
      return <>
        <div className="reports-kpis"><Kpi label="Vouchers" value={String(tallyOut.vouchers)} tone="brand" /><Kpi label="Sales" value={String(tallyOut.sales)} /><Kpi label="Purchases" value={String(tallyOut.purchases)} /><Kpi label="Receipts / payments" value={`${tallyOut.receipts} / ${tallyOut.payments}`} /></div>
        <div className="reports-card reports-tally">
          <div className="reports-card-head"><h3>Include</h3></div>
          {options.map(([key, label, hint]) => <label key={key} className="set-toggle"><span><b>{label}</b><em>{hint}</em></span><input type="checkbox" role="switch" checked={tally[key]} onChange={event => setTally(current => ({ ...current, [key]: event.target.checked }))} /></label>)}
          <div className="reports-tally-foot"><span>{tallyOut.ledgers} ledgers · {tallyOut.vouchers} vouchers</span><button className="primary-button" disabled={!tallyOut.vouchers && !tallyOut.ledgers} onClick={() => { const url = URL.createObjectURL(new Blob([tallyOut.xml], { type: 'application/xml' })); const link = Object.assign(document.createElement('a'), { href: url, download: `tally_${business.name.replace(/[^a-zA-Z0-9_-]/g, '_')}_${range.from}_to_${range.to}.xml` }); document.body.append(link); link.click(); link.remove(); URL.revokeObjectURL(url) }}><Download size={16}/> Download Tally XML</button></div>
        </div>
        <p className="reports-note">In Tally Prime: Gateway of Tally → Import → Masters/Transactions, and choose this file. Same format as the app’s Tally export; cancelled invoices are left out.</p>
      </>
    }
    case 'gstr2b': {
      const all = (result as { rows: Gstr2bRow[] }).rows
      const rows = all.filter(row => twoBTab === 'all' || (twoBTab === 'matched') === row.matched)
      const credit = all.filter(row => row.eligible).reduce((s, r) => s + r.igst + r.cgst + r.sgst, 0)
      const contact = (row: typeof all[number]) => {
        const text = `Dear ${row.supplier},

Regarding Invoice #${row.number} dated ${row.date} for ${money(row.value)}:
This invoice status in our GSTR-2B is "${row.matched ? 'Matched' : 'Missing in 2B'}".
Kindly verify and file/rectify this invoice on the GST Portal so that we can claim eligible Input Tax Credit (ITC).

Thank you.`
        const digits = row.phone.replace(/\D/g, '')
        window.open(`https://wa.me/${digits.length === 10 ? `91${digits}` : digits}?text=${encodeURIComponent(text)}`, '_blank', 'noopener')
      }
      return <>
        <div className="reports-kpis"><Kpi label="Purchase bills" value={String(all.length)} /><Kpi label="Matched" value={String(all.filter(row => row.matched).length)} tone="good" /><Kpi label="Missing in 2B" value={String(all.filter(row => !row.matched).length)} tone={all.some(row => !row.matched) ? 'bad' : undefined} /><Kpi label="Eligible ITC" value={money(credit)} tone="brand" /></div>
        <div className="reports-seg">{(['all', 'matched', 'missing'] as const).map(tab => <button key={tab} className={twoBTab === tab ? 'active' : ''} onClick={() => setTwoBTab(tab)}>{tab === 'all' ? 'All' : tab === 'matched' ? 'Matched' : 'Missing in 2B'}</button>)}</div>
        <Table header={['Bill', 'Date', 'Supplier', 'GSTIN', 'Status', 'Taxable', 'IGST', 'CGST', 'SGST', 'Value']} align={['l', 'l', 'l', 'l', 'l', 'r', 'r', 'r', 'r', 'r']} rows={rows.map(r => [r.number, shortDate(r.date), r.supplier, r.gstin || '—', r.matched ? (r.eligible ? 'Matched · ITC eligible' : 'Matched') : 'Missing in 2B', r.taxable, r.igst, r.cgst, r.sgst, r.value])} csvName={`gstr2b_${stamp}.csv`} empty="No purchase bills in this period." />
        {rows.some(row => !row.matched && row.phone) && <div className="reports-card reports-contact"><div className="reports-card-head"><h3>Ask suppliers to file</h3></div>{rows.filter(row => !row.matched && row.phone).map(row => <div key={row.id}><span><b>{row.supplier}</b> · {row.number} · {money(row.value)}</span><button className="secondary-button" onClick={() => contact(row)}>Message on WhatsApp</button></div>)}</div>}
        <p className="reports-note">As in the app, a bill counts as matched when its supplier has a GSTIN on record. Compare with the GSTR-2B statement on the GST portal before claiming credit.</p>
      </>
    }
    case 'hsn': {
      const rows = (result as { rows: HsnRow[] }).rows
      const sum = (key: 'taxable' | 'cgst' | 'sgst' | 'igst' | 'total') => rows.reduce((s, r) => s + r[key], 0)
      return <Table title="HSN-wise summary of outward supplies" header={['HSN', 'Description', 'UQC', 'Quantity', 'Rate', 'Taxable', 'CGST', 'SGST', 'IGST', 'Total']} align={['l', 'l', 'l', 'r', 'r', 'r', 'r', 'r', 'r', 'r']} rows={rows.map(r => [r.hsn, r.description, r.unit.toUpperCase(), String(r.quantity), `${r.rate}%`, r.taxable, r.cgst, r.sgst, r.igst, r.total])} foot={['Total', '', '', '', '', sum('taxable'), sum('cgst'), sum('sgst'), sum('igst'), sum('total')]} csvName={`hsn-summary_${stamp}.csv`} />
    }
  }
}
