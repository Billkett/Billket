import { describe, expect, it } from 'vitest'
import { autoMapColumns, buildImportChanges, csvGstRate, csvPaise, parseCsvText } from './csvImport'
import type { Party, Product } from './api'

describe('csv import', () => {
  it('reads Excel CSV with BOM, quotes, semicolons and blank rows', () => {
    expect(parseCsvText('\ufeffName;Price\r\n"Pen; blue";"1,250.50"\r\n\r\n')).toEqual([['Name', 'Price'], ['Pen; blue', '1,250.50']])
    expect(parseCsvText('a,b\n"say ""hi""",2')).toEqual([['a', 'b'], ['say "hi"', '2']])
  })

  it('parses money and GST like the app', () => {
    expect(csvPaise('₹1,250.50')).toBe(125050)
    expect(csvPaise('Rs. 99')).toBe(9900)
    expect(csvPaise('abc')).toBe(0)
    expect(csvGstRate('18 %')).toBe(18)
  })

  it('maps headers with the app’s aliases', () => {
    expect(autoMapColumns(['Item Name', 'Selling Price', 'Cost', 'Qty', 'HSN Code', 'GST %', 'UOM'], 'products')).toEqual({ name: 0, sale_price: 1, purchase_price: 2, stock: 3, hsn: 4, gst_rate: 5, unit: 6 })
  })

  it('updates existing names instead of duplicating, and sends opening stock as a stock change', () => {
    let n = 0
    const existing = { products: [{ id: 'p1', syncUid: 'pu1', name: 'Pen', gstRate: 18, salePrice: 1000, stock: 5, lowStockThreshold: 0 } as Product], customers: [] as Party[], suppliers: [] as Party[] }
    const rows = [['Pen', '12', '', '99'], ['Book', '50', '', '10'], ['', '1', '', ''], ['book', '55', '', '3']]
    const { changes, skipped } = buildImportChanges('biz', 'products', rows, { name: 0, sale_price: 1, purchase_price: 2, stock: 3 }, existing, () => `new-${++n}`)
    expect(skipped).toBe(1)
    expect(changes).toHaveLength(3)
    expect(changes[0].entityId).toBe('pu1')
    expect(changes[0].payload).not.toHaveProperty('stock')
    expect(changes[1].payload).toMatchObject({ name: 'Book', salePrice: 5000, stock: 10, _stockDelta: 10 })
    expect(changes[2].entityId).toBe('new-1')
  })

  it('sets opening balances on the matching party type', () => {
    const existing = { products: [], customers: [{ id: 'c1', name: 'Meera', openingBalance: 0 } as Party], suppliers: [] as Party[] }
    const { changes } = buildImportChanges('biz', 'openingBalances', [['Meera', 'Customer', '1500'], ['Sharma', 'Supplier', '200']], { name: 0, type: 1, amount: 2 }, existing, () => 'new')
    expect(changes[0]).toMatchObject({ entity: 'customer', entityId: 'c1', payload: { openingBalance: 150000 } })
    expect(changes[1]).toMatchObject({ entity: 'supplier', payload: { name: 'Sharma', openingBalance: 20000 } })
  })
})
