// After `vite build`: give each public legal page its own HTML file with the
// right title, description and canonical link, so /privacy, /terms and
// /account-deletion load directly on any static host (no rewrite rules needed)
// and are described correctly before any script runs.
import fs from 'node:fs'
import path from 'node:path'

const root = path.resolve(import.meta.dirname, '..')
const dist = path.join(root, 'dist')
const config = fs.readFileSync(path.join(root, 'src/features/legal/legalConfig.ts'), 'utf8')
const approved = /export const LEGAL_APPROVED = true/.test(config)
const site = (process.env.VITE_PUBLIC_SITE_URL || 'https://billket.com').replace(/\/$/, '')

const pages = [
  { route: 'privacy', title: 'Privacy Policy', description: 'How Billket collects, uses, shares, keeps and deletes personal data, and how to use your privacy rights.' },
  { route: 'terms', title: 'Terms of Service', description: 'The agreement between Billket and the businesses that use it: accounts, plans and payments, acceptable use, data and liability.' },
  { route: 'account-deletion', title: 'Delete your Billket account', description: 'How to delete your Billket account and business data from the app or this website, what is deleted, and what Billket must keep.' },
]

const escape = (s) => s.replace(/&/g, '&amp;').replace(/"/g, '&quot;').replace(/</g, '&lt;')
const template = fs.readFileSync(path.join(dist, 'index.html'), 'utf8')
for (const page of pages) {
  const head = [
    `<title>${escape(page.title)} — Billket</title>`,
    `<meta name="description" content="${escape(page.description)}" />`,
    `<link rel="canonical" href="${site}/${page.route}" />`,
    `<meta name="robots" content="${approved ? 'index, follow' : 'noindex, follow'}" />`,
    `<meta property="og:title" content="${escape(page.title)} — Billket" />`,
    `<meta property="og:description" content="${escape(page.description)}" />`,
    `<meta property="og:url" content="${site}/${page.route}" />`,
  ].join('\n    ')
  const html = template
    .replace(/<title>[^<]*<\/title>/, '')
    .replace(/<meta name="description"[^>]*>/, head)
  if (!html.includes(`${site}/${page.route}`)) throw new Error(`could not write head for /${page.route}`)
  fs.mkdirSync(path.join(dist, page.route), { recursive: true })
  fs.writeFileSync(path.join(dist, page.route, 'index.html'), html)
  fs.writeFileSync(path.join(dist, `${page.route}.html`), html)
}
console.log(`legal pages written (${approved ? 'published' : 'draft, noindex'}): ${pages.map(p => '/' + p.route).join(', ')}`)
