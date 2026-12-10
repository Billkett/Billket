// Billket Docs search: a small ranked search over the build-time index
// (src/docs/generated/search-index.json). No server, no third-party service.

export type IndexSection = { heading: string; id: string; text: string }
export type IndexEntry = { route: string; title: string; description: string; category: string; keywords: string[]; sections: IndexSection[] }
export type SearchResult = { route: string; title: string; category: string; heading: string; anchor: string; snippet: string; score: number }

/** Words people use for the same thing. Each group is searched together. */
const SYNONYMS: string[][] = [
  ['bill', 'bills', 'invoice', 'invoices', 'receipt', 'sale', 'sales'],
  ['item', 'items', 'product', 'products', 'goods'],
  ['stock', 'inventory', 'quantity'],
  ['party', 'parties', 'customer', 'customers', 'supplier', 'suppliers', 'vendor', 'vendors'],
  ['payment', 'payments', 'money', 'paid', 'collect', 'receive'],
  ['staff', 'employee', 'employees', 'worker', 'cashier', 'team', 'user', 'users'],
  ['plan', 'plans', 'subscription', 'upgrade', 'price', 'pricing', 'renew'],
  ['otp', 'code', 'sms', 'verification'],
  ['login', 'signin', 'sign', 'logout'],
  ['delete', 'remove', 'erase'],
  ['cancel', 'void', 'cancelled'],
  ['print', 'printer', 'pdf', 'thermal'],
  ['share', 'whatsapp', 'send'],
  ['return', 'returns', 'credit note', 'refund'],
  ['quotation', 'quotations', 'estimate', 'estimates', 'quote'],
  ['challan', 'challans', 'delivery'],
  ['gst', 'tax', 'gstin', 'gstr'],
  ['internet', 'offline', 'network', 'connection', 'connect', 'wifi'],
  ['expense', 'expenses', 'spending'],
  ['bank', 'cash', 'cheque', 'upi'],
  ['backup', 'restore', 'export', 'download'],
  ['phone', 'device', 'devices', 'mobile'],
  ['business', 'company', 'shop', 'store'],
  ['profit', 'loss', 'p&l', 'earnings'],
  ['barcode', 'scanner', 'scan'],
]

const tokenize = (s: string) => s.toLowerCase().replace(/[^a-z0-9\p{Script=Devanagari}&\s-]/gu, ' ').split(/[\s-]+/).filter(t => t.length > 1 || /\d/.test(t))

function expand(token: string): string[] {
  const out = new Set([token])
  for (const group of SYNONYMS) if (group.includes(token)) for (const w of group) out.add(w)
  // Simple plurals: "invoices" also finds "invoice".
  if (token.endsWith('s') && token.length > 3) out.add(token.slice(0, -1))
  return [...out]
}

function count(text: string, word: string, prefix: boolean) {
  const re = new RegExp(`\\b${word.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}${prefix ? '' : '\\b'}`, 'gi')
  return (text.match(re) ?? []).length
}

function snippetOf(text: string, words: string[]) {
  const lower = text.toLowerCase()
  let at = -1
  for (const w of words) { const i = lower.search(new RegExp(`\\b${w.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}`)); if (i >= 0 && (at < 0 || i < at)) at = i }
  if (at < 0) return text.slice(0, 140) + (text.length > 140 ? '…' : '')
  const start = Math.max(0, at - 50)
  return (start > 0 ? '…' : '') + text.slice(start, start + 160).trim() + (start + 160 < text.length ? '…' : '')
}

/**
 * Ranks articles and their sections for a query. Every typed word (or one of its
 * synonyms) must appear somewhere in the article; the last word may be unfinished.
 */
export function searchDocs(index: IndexEntry[], query: string, limit = 12): SearchResult[] {
  const tokens = tokenize(query)
  if (!tokens.length) return []
  const groups = tokens.map((t, i) => ({ words: expand(t), prefix: i === tokens.length - 1 && t.length >= 2 }))
  const results: SearchResult[] = []
  for (const entry of index) {
    const all = `${entry.title} ${entry.description} ${entry.keywords.join(' ')} ${entry.sections.map(s => `${s.heading} ${s.text}`).join(' ')}`
    if (!groups.every(g => g.words.some(w => count(all, w, g.prefix) > 0))) continue
    let best: SearchResult | null = null
    for (const section of entry.sections) {
      let score = 0
      for (const g of groups) {
        const exact = g.words[0]
        for (const w of g.words) {
          const weight = w === exact ? 1 : 0.6
          score += weight * (
            12 * count(entry.title, w, g.prefix) +
            6 * count(entry.keywords.join(' '), w, g.prefix) +
            7 * count(section.heading, w, g.prefix) +
            3 * count(entry.description, w, g.prefix) +
            Math.min(6, count(section.text, w, g.prefix)))
        }
      }
      if (query.trim().length > 3 && entry.title.toLowerCase().includes(query.trim().toLowerCase())) score += 25
      if (!best || score > best.score) {
        best = { route: entry.route, title: entry.title, category: entry.category, heading: section.heading, anchor: section.id, snippet: snippetOf(section.text || entry.description, groups.flatMap(g => g.words)), score }
      }
    }
    if (best && best.score > 0) results.push(best)
  }
  return results.sort((a, b) => b.score - a.score || a.title.localeCompare(b.title)).slice(0, limit)
}

/** Splits text so the matched words can be shown highlighted. */
export function highlight(text: string, query: string): { text: string; hit: boolean }[] {
  const words = tokenize(query).flatMap(expand).filter(w => w.length > 1)
  if (!words.length) return [{ text, hit: false }]
  const alternatives = words.map(w => w.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).sort((a, b) => b.length - a.length).join('|')
  const isHit = new RegExp(`^(?:${alternatives})$`, 'i')
  return text.split(new RegExp(`(${alternatives})`, 'gi')).filter(Boolean).map(part => ({ text: part, hit: isHit.test(part) }))
}
