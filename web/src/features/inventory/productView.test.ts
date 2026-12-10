import { describe, expect, it } from 'vitest'
import type { Product } from '../../lib/api'
import { filterProducts, toPaise } from './productView'

const products:Product[]=[
  {id:'1',name:'Rice',sku:'R-1',category:'Grocery',gstRate:5,salePrice:12000,stock:2,lowStockThreshold:5},
  {id:'2',name:'Tea',sku:'T-1',category:'Grocery',gstRate:5,salePrice:25000,stock:0,lowStockThreshold:4},
  {id:'3',name:'Steel bottle',sku:'B-1',category:'Kitchen',gstRate:18,salePrice:70000,stock:10,lowStockThreshold:3},
]

describe('inventory view helpers',()=>{
  it('filters catalogue by search and stock state',()=>{
    expect(filterProducts(products,'grocery','all').map(p=>p.id)).toEqual(['1','2'])
    expect(filterProducts(products,'','low').map(p=>p.id)).toEqual(['1'])
    expect(filterProducts(products,'','out').map(p=>p.id)).toEqual(['2'])
    expect(filterProducts(products,'b-1','all').map(p=>p.id)).toEqual(['3'])
  })
  it('converts rupee amounts into integer paise',()=>{
    expect(toPaise('125.50')).toBe(12550)
    expect(toPaise('0.01')).toBe(1)
    expect(toPaise('')).toBe(0)
  })
})
