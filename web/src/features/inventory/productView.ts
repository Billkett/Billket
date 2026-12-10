import type { Product } from '../../lib/api'

export function filterProducts(products: Product[], search: string, filter: 'all'|'low'|'out') {
  const needle=search.trim().toLowerCase()
  return products.filter(product=>{
    const queryMatch=`${product.name} ${product.sku??''} ${product.itemCode??''} ${product.category??''} ${product.hsn??''}`.toLowerCase().includes(needle)
    const low=product.stock>0&&product.stock<=product.lowStockThreshold
    const out=product.stock<=0
    return queryMatch&&(filter==='all'||(filter==='low'&&low)||(filter==='out'&&out))
  }).sort((a,b)=>a.name.localeCompare(b.name))
}

export function toPaise(rupees:string){const amount=Number(rupees);return Number.isFinite(amount)?Math.round(amount*100):0}
