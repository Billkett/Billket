/** CSV import, ported from app/lib/utils/csv_import.dart and features/more/import_screen.dart. */
import type { Party, Product, SyncChange } from './api'
import { refUid } from './sync'

export type ImportEntity = 'products' | 'customers' | 'suppliers' | 'openingBalances'
export const IMPORT_ENTITIES: { id: ImportEntity; label: string; hint: string; template: string }[] = [
  { id: 'products', label: 'Products', hint: 'Catalogue with prices, stock & HSN codes', template: 'Item Name,Sale Price,Purchase Price,Stock,HSN,GST %,Unit\nA4 Paper Ream,320,250,40,4802,18,ream\n' },
  { id: 'customers', label: 'Customers', hint: 'Client directory with phone & GSTIN', template: 'Customer Name,Phone,GSTIN,Address,State,Opening Balance,Credit Limit\nMeera Enterprises,9876543210,29ABCDE1234F1Z5,MG Road Bengaluru,Karnataka,0,10000\n' },
  { id: 'suppliers', label: 'Suppliers', hint: 'Vendor directory with contact info', template: 'Supplier Name,Phone,GSTIN,Address,State,Opening Balance\nSharma Traders,9812345678,,Mysuru,Karnataka,0\n' },
  { id: 'openingBalances', label: 'Opening balances', hint: 'Starting balance for each party', template: 'Party Name,Party Type,Amount\nMeera Enterprises,Customer,1500\n' },
]

/** Excel / Sheets CSV: BOM, any line ending, comma / semicolon / tab, quoted fields. Empty rows removed. */
export function parseCsvText(raw: string): string[][] {
  let text = raw.startsWith('﻿') ? raw.slice(1) : raw
  text = text.replace(/\r\n/g, '\n').replace(/\r/g, '\n')
  const first = text.split('\n').find(line => line.trim()) ?? ''
  const count = (d: string) => first.split(d).length - 1
  const delimiter = count('\t') > count(',') && count('\t') >= count(';') ? '\t' : count(';') > count(',') ? ';' : ','
  const rows: string[][] = []
  let row: string[] = [], field = '', quoted = false
  for (let i = 0; i < text.length; i++) {
    const c = text[i]
    if (quoted) {
      if (c === '"' && text[i + 1] === '"') { field += '"'; i++ } else if (c === '"') quoted = false; else field += c
    } else if (c === '"' && field === '') quoted = true
    else if (c === delimiter) { row.push(field); field = '' }
    else if (c === '\n') { row.push(field); rows.push(row); row = []; field = '' }
    else field += c
  }
  if (field || row.length) { row.push(field); rows.push(row) }
  return rows.map(r => r.map(cell => cell.trim())).filter(r => r.some(cell => cell))
}

export const csvPaise = (value: string) => Math.round((Number(value.replace(/[₹\s,]|Rs\.?|INR/gi, '')) || 0) * 100)
export const csvGstRate = (value: string) => Math.round(Number(value.replace('%', '').trim()) || 0)
export const csvQuantity = (value: string) => Number(value.replace(/,/g, '').trim()) || 0

const ALIASES: Record<ImportEntity, Record<string, string[]>> = {
  products: { name: ['product name', 'item name', 'name', 'item', 'title', 'description'], sale_price: ['sale price', 'selling price', 'price', 'rate', 'mrp', 'sale'], purchase_price: ['purchase price', 'cost price', 'cost', 'purchase', 'buy price'], stock: ['stock', 'quantity', 'qty', 'opening stock', 'units'], hsn: ['hsn', 'hsn code', 'sac'], gst_rate: ['gst', 'gst rate', 'tax', 'tax rate', 'gst %'], unit: ['unit', 'uom', 'uqc'] },
  customers: { name: ['customer name', 'name', 'party name', 'client'], phone: ['phone', 'mobile', 'contact', 'telephone', 'mobile number'], gstin: ['gstin', 'gst no', 'gst number', 'tax id'], address: ['address', 'billing address', 'street', 'city'], state: ['state', 'state name', 'place'], opening_balance: ['opening balance', 'balance', 'due'], credit_limit: ['credit limit', 'limit'] },
  suppliers: { name: ['supplier name', 'name', 'vendor name', 'party name', 'vendor'], phone: ['phone', 'mobile', 'contact', 'mobile number'], gstin: ['gstin', 'gst no', 'gst number'], address: ['address', 'city', 'location'], state: ['state'], opening_balance: ['opening balance', 'balance'] },
  openingBalances: { name: ['party name', 'name', 'party'], type: ['party type', 'type', 'entity'], amount: ['amount', 'balance', 'opening balance'] },
}

/** Same matching as the app: first alias that equals or appears in a header wins. */
export function autoMapColumns(headers: string[], entity: ImportEntity): Record<string, number> {
  const lower = headers.map(header => header.toLowerCase())
  const map: Record<string, number> = {}
  for (const [field, aliases] of Object.entries(ALIASES[entity])) {
    outer: for (const alias of aliases) for (let i = 0; i < lower.length; i++) if (lower[i] === alias || lower[i].includes(alias)) { map[field] = i; break outer }
  }
  return map
}
export const fieldsOf = (entity: ImportEntity) => Object.keys(ALIASES[entity])

type Existing = { products: Product[]; customers: Party[]; suppliers: Party[] }
const norm = (value?: string | null) => (value ?? '').trim().toLowerCase()

/**
 * One sync change per row, in the app's format. Rows whose name (or phone) matches an existing record update
 * it instead of adding a second copy; a new product's opening stock goes in as a stock change.
 */
export function buildImportChanges(businessId: string, entity: ImportEntity, rows: string[][], mapping: Record<string, number>, existing: Existing, makeUid: () => string): { changes: SyncChange[]; skipped: number } {
  const get = (row: string[], key: string) => { const index = mapping[key]; return index === undefined || index >= row.length ? '' : row[index].trim() }
  const changes: SyncChange[] = []
  let skipped = 0
  const products = new Map(existing.products.map(product => [norm(product.name), refUid(businessId, product)]))
  const parties = { customer: [...existing.customers], supplier: [...existing.suppliers] }
  const stamp = new Date().toISOString()
  const push = (entityName: string, uid: string, payload: Record<string, unknown>) => changes.push({ businessId, entity: entityName, entityId: uid, op: 'upsert', payload: { uid, ...payload, originDevice: 'web', updatedAt: stamp }, idempotencyKey: `web#import#${entityName}#${uid}#${stamp}` })
  const findParty = (type: 'customer' | 'supplier', name: string, phone = '') => parties[type].find(party => norm(party.name) === norm(name) || (!!phone && !!party.phone && party.phone.trim() === phone))
  const remember = (type: 'customer' | 'supplier', uid: string, name: string, phone: string) => parties[type].push({ id: uid, syncUid: uid, name, phone } as Party)

  for (const row of rows) {
    const name = get(row, 'name')
    if (!name) { skipped++; continue }
    if (entity === 'products') {
      const salePrice = csvPaise(get(row, 'sale_price')), purchasePrice = csvPaise(get(row, 'purchase_price'))
      const hsn = get(row, 'hsn'), unit = get(row, 'unit'), gstText = get(row, 'gst_rate')
      const known = products.get(norm(name))
      if (known) {
        // Importing the same sheet again updates prices; stock is left alone (it follows bills).
        push('product', known, { name, ...(salePrice > 0 ? { salePrice } : {}), ...(purchasePrice > 0 ? { purchasePrice } : {}), ...(hsn ? { hsn } : {}), ...(gstText ? { gstRate: csvGstRate(gstText) } : {}), ...(unit ? { unit } : {}) })
      } else {
        const uid = makeUid()
        const stock = Math.trunc(csvQuantity(get(row, 'stock')))
        push('product', uid, { name, salePrice, purchasePrice, stock, _stockDelta: stock, hsn: hsn || null, gstRate: csvGstRate(gstText), unit: unit || 'pc' })
        products.set(norm(name), uid)
      }
    } else if (entity === 'customers' || entity === 'suppliers') {
      const type = entity === 'customers' ? 'customer' : 'supplier'
      const phone = get(row, 'phone'), gstin = get(row, 'gstin'), address = get(row, 'address'), state = get(row, 'state')
      const opening = csvPaise(get(row, 'opening_balance')), limit = type === 'customer' ? csvPaise(get(row, 'credit_limit')) : 0
      const addressKey = type === 'customer' ? 'billingAddress' : 'address'
      const match = findParty(type, name, phone)
      if (match) {
        push(type, refUid(businessId, match), { name: match.name, ...(phone ? { phone } : {}), ...(gstin ? { gstin: gstin.toUpperCase() } : {}), ...(address ? { [addressKey]: address } : {}), ...(state ? { state } : {}), ...(opening ? { openingBalance: opening } : {}), ...(limit ? { creditLimit: limit } : {}) })
      } else {
        const uid = makeUid()
        push(type, uid, { name, phone: phone || null, gstin: gstin ? gstin.toUpperCase() : null, [addressKey]: address || null, state: state || null, openingBalance: opening, ...(type === 'customer' ? { creditLimit: limit } : {}) })
        remember(type, uid, name, phone)
      }
    } else {
      const typeText = get(row, 'type').toLowerCase()
      const type = typeText.includes('supp') ? 'supplier' : 'customer'
      const amount = csvPaise(get(row, 'amount'))
      const match = findParty(type, name)
      if (match) push(type, refUid(businessId, match), { name: match.name, openingBalance: amount })
      else { const uid = makeUid(); push(type, uid, { name, openingBalance: amount }); remember(type, uid, name, '') }
    }
  }
  return { changes, skipped }
}
