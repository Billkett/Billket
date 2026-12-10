// Billket Docs build and validation.
//
//   node scripts/docs-build.mjs             validate and write src/docs/generated/*
//   node scripts/docs-build.mjs --check     validate, and fail if src/docs/generated is out of date (CI)
//   node scripts/docs-build.mjs --prerender after `vite build`: write one HTML file per article
//                                           (real content for search engines), docs 404 page, sitemap
//
// Only Markdown inside src/docs/content is published. Nothing else in the repository
// (internal reports, runbooks, READMEs) can reach the docs, its search index or the sitemap.
import fs from 'node:fs'
import path from 'node:path'
import { parseFrontMatter, renderMarkdown, sectionsOf } from '../src/docs/lib/markdown.js'
import { buildComponents } from '../src/docs/lib/components.js'
import { CATEGORIES, DOCS_BASE, EXTERNAL_PAGES, PLAN_IDS, PLATFORMS, REDIRECTS } from '../src/docs/config.js'

const root = path.resolve(import.meta.dirname, '..')
const contentDir = path.join(root, 'src/docs/content')
const generatedDir = path.join(root, 'src/docs/generated')
const publicDir = path.join(root, 'public')
const site = (process.env.VITE_PUBLIC_SITE_URL || 'https://billket.com').replace(/\/$/, '')
const mode = process.argv.includes('--prerender') ? 'prerender' : process.argv.includes('--check') ? 'check' : 'write'

const plans = JSON.parse(fs.readFileSync(path.join(root, 'src/docs/data/plans.json'), 'utf8'))
// Support contact comes from the same owner facts as the legal pages, never from the docs.
const legalConfig = fs.readFileSync(path.join(root, 'src/features/legal/legalConfig.ts'), 'utf8')
const supportEmail = /supportEmail:\s*'([^']+)'/.exec(legalConfig.slice(legalConfig.indexOf('LEGAL_OWNER_FACTS')))?.[1] ?? null
const components = buildComponents(plans, { supportEmail })
const errors = []
const fail = (file, message) => errors.push(`${file}: ${message}`)

// Things that must never be published: internal systems, credentials, and features Billket does not sell.
const CONFIDENTIAL = [/reviewer/i, /\b\d{12}\b/, /\/admin\b/i, /BillketEC2/i, /api[_ ]?secret|client secret|secret key/i, /password\s*[:=]/i, /\b(?:\d{1,3}\.){3}\d{1,3}\b/, /AWS|EC2|RDS|S3 bucket|CloudWatch|Prisma|Fastify|PostgreSQL|SQLite/]
const UNSUPPORTED = [/loyalty/i, /reward points?/i, /windows (?:app|desktop)/i, /desktop app/i, /works offline/i, /offline mode/i, /use billket offline/i, /bill(?:ing)? offline/i, /ios app is|download (?:it )?(?:from|on) the app store/i, /public api|developer api|webhook/i, /100% uptime/i]
const PLACEHOLDER = [/\bTODO\b/, /\bTBD\b/, /lorem ipsum/i, /coming soon/i]

function walk(dir) {
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap(entry => {
    const full = path.join(dir, entry.name)
    return entry.isDirectory() ? walk(full) : entry.name.endsWith('.md') ? [full] : []
  })
}

const categoryIds = new Set(CATEGORIES.map(c => c.id))
const articles = []
for (const file of walk(contentDir).sort()) {
  const rel = path.relative(contentDir, file).split(path.sep).join('/')
  const parts = rel.replace(/\.md$/, '').split('/')
  const [category, slug] = parts.length === 1 ? ['', parts[0]] : parts
  if (parts.length > 2) { fail(rel, 'articles must be content/<category>/<slug>.md or content/<slug>.md'); continue }
  if (category && !categoryIds.has(category)) fail(rel, `unknown category "${category}" (add it to src/docs/config.js)`)
  if (!/^[a-z0-9]+(-[a-z0-9]+)*$/.test(slug)) fail(rel, 'file name must be lower-case words joined by "-"')
  let parsed
  try { parsed = parseFrontMatter(fs.readFileSync(file, 'utf8')) } catch (error) { fail(rel, error.message); continue }
  const { data, body } = parsed
  const str = (key, min, max) => {
    const value = data[key]
    if (typeof value !== 'string' || !value.trim()) return fail(rel, `"${key}" is required`)
    if (value.length < min || value.length > max) fail(rel, `"${key}" must be ${min}–${max} characters (is ${value.length})`)
  }
  str('title', 3, 70)
  str('description', 40, 170)
  if (data.slug !== undefined && data.slug !== slug) fail(rel, `"slug" must match the file name (${slug})`)
  if (typeof data.order !== 'number') fail(rel, '"order" must be a number')
  if (!/^\d{4}-\d{2}-\d{2}$/.test(String(data.lastUpdated ?? '')) || Number.isNaN(Date.parse(data.lastUpdated))) fail(rel, '"lastUpdated" must be a date like 2026-12-10')
  if (!['published', 'draft'].includes(data.status)) fail(rel, '"status" must be published or draft')
  const platforms = data.platforms
  if (!Array.isArray(platforms) || !platforms.length || platforms.some(p => !(p in PLATFORMS))) fail(rel, `"platforms" must list ${Object.keys(PLATFORMS).join(' / ')}`)
  const planList = data.plans ?? ['all']
  if (!Array.isArray(planList) || planList.some(p => p !== 'all' && !PLAN_IDS.includes(p))) fail(rel, `"plans" must be [all] or plan ids: ${PLAN_IDS.join(', ')}`)
  for (const key of Object.keys(data)) if (!['title', 'description', 'slug', 'order', 'lastUpdated', 'status', 'platforms', 'plans', 'related', 'keywords'].includes(key)) fail(rel, `unknown front matter field "${key}"`)

  for (const pattern of CONFIDENTIAL) if (pattern.test(body) || pattern.test(data.title ?? '') || pattern.test(data.description ?? '')) fail(rel, `contains internal or confidential wording (${pattern})`)
  for (const pattern of UNSUPPORTED) if (pattern.test(body) || pattern.test(data.description ?? '')) fail(rel, `claims something Billket does not offer (${pattern})`)
  for (const pattern of PLACEHOLDER) if (pattern.test(body)) fail(rel, `placeholder text (${pattern})`)
  if (body.trim().split(/\s+/).length < 120 && slug !== 'changelog') fail(rel, 'article is too short to be useful (under 120 words)')

  let rendered = { html: '', headings: [] }
  try { rendered = renderMarkdown(body, { components }) } catch (error) { fail(rel, error.message) }
  const route = category ? `${DOCS_BASE}/${category}/${slug}` : `${DOCS_BASE}/${slug}`
  articles.push({ rel, route, category, slug, data, body, html: rendered.html, headings: rendered.headings, platforms: platforms ?? [], plans: planList })
}

// Unique routes, links that resolve, images that exist, related articles that exist.
const byRoute = new Map()
for (const a of articles) {
  if (byRoute.has(a.route)) fail(a.rel, `duplicate address ${a.route}`)
  byRoute.set(a.route, a)
}
for (const [from, to] of Object.entries(REDIRECTS)) {
  if (byRoute.has(from)) fail('config.js', `redirect ${from} hides a live article`)
  if (!byRoute.has(to)) fail('config.js', `redirect ${from} points to missing ${to}`)
}
for (const c of CATEGORIES) if (!articles.some(a => a.category === c.id && a.data.status === 'published')) fail('config.js', `category "${c.id}" has no published articles`)

for (const a of articles) {
  const ids = new Set(a.headings.map(h => h.id))
  for (const [, href] of a.html.matchAll(/href="([^"]+)"/g)) {
    if (href.startsWith('#')) { if (!ids.has(href.slice(1))) fail(a.rel, `link to missing section ${href}`); continue }
    if (/^https:\/\//.test(href)) continue
    if (/^http:\/\//.test(href)) { fail(a.rel, `insecure link ${href}`); continue }
    if (href.startsWith('mailto:') || href.startsWith('tel:')) continue
    const [pathname, hash] = href.split('#')
    if (pathname.startsWith(DOCS_BASE)) {
      const target = byRoute.get(pathname === DOCS_BASE + '/' ? DOCS_BASE : pathname)
      if (pathname === DOCS_BASE) continue
      if (!target) { fail(a.rel, `broken link ${href}`); continue }
      if (target.data.status !== 'published' && a.data.status === 'published') fail(a.rel, `links to a draft ${href}`)
      if (hash && !target.headings.some(h => h.id === hash)) fail(a.rel, `link to missing section ${href}`)
      continue
    }
    if (!EXTERNAL_PAGES.includes(pathname)) fail(a.rel, `link to a page outside the docs that is not allowed: ${href}`)
  }
  for (const [, src] of a.html.matchAll(/<img src="([^"]+)"/g)) {
    if (!src.startsWith('/docs/images/')) { fail(a.rel, `images must be in public/docs/images: ${src}`); continue }
    if (!fs.existsSync(path.join(publicDir, src))) fail(a.rel, `missing image ${src}`)
  }
  for (const [, alt] of a.html.matchAll(/<img src="[^"]+" alt="([^"]*)"/g)) if (!alt.trim()) fail(a.rel, 'every image needs alt text')
  for (const r of a.data.related ?? []) if (!byRoute.has(r)) fail(a.rel, `related article ${r} does not exist`)
  if (a.headings.some(h => h.depth === 3) && !a.headings.some(h => h.depth === 2)) fail(a.rel, 'use ## before ### headings')
}

if (errors.length) {
  console.error(`Billket Docs: ${errors.length} problem(s)\n  ${errors.join('\n  ')}`)
  process.exit(1)
}

const published = articles.filter(a => a.data.status === 'published')
const categoryOrder = (id) => (id ? CATEGORIES.findIndex(c => c.id === id) : 999)
published.sort((x, y) => categoryOrder(x.category) - categoryOrder(y.category) || x.data.order - y.data.order || x.data.title.localeCompare(y.data.title))

const manifest = published.map(a => ({
  route: a.route, file: `./content/${a.rel}`, category: a.category, slug: a.slug, title: a.data.title, description: a.data.description,
  order: a.data.order, lastUpdated: a.data.lastUpdated, platforms: a.platforms, plans: a.plans, related: a.data.related ?? [],
}))
const searchIndex = published.map(a => ({
  route: a.route, title: a.data.title, description: a.data.description, category: a.category, keywords: a.data.keywords ?? [],
  sections: sectionsOf(a.body).map(s => ({ ...s, text: s.text.slice(0, 1600) })),
}))
const outputs = {
  'manifest.json': JSON.stringify(manifest, null, 1) + '\n',
  'search-index.json': JSON.stringify(searchIndex) + '\n',
}

if (mode === 'check') {
  const stale = Object.entries(outputs).filter(([name, text]) => {
    const file = path.join(generatedDir, name)
    return !fs.existsSync(file) || fs.readFileSync(file, 'utf8').replace(/\r\n/g, '\n') !== text
  })
  if (stale.length) { console.error(`Billket Docs: run "npm run docs" — ${stale.map(([n]) => n).join(', ')} out of date`); process.exit(1) }
  console.log(`Billket Docs OK: ${published.length} articles in ${CATEGORIES.length} categories`)
  process.exit(0)
}

fs.mkdirSync(generatedDir, { recursive: true })
for (const [name, text] of Object.entries(outputs)) fs.writeFileSync(path.join(generatedDir, name), text)

if (mode === 'write') {
  console.log(`Billket Docs: ${published.length} articles written to src/docs/generated (${(outputs['search-index.json'].length / 1024).toFixed(0)} KB search index)`)
  process.exit(0)
}

// ---- Pre-render after `vite build` ----
const dist = path.join(root, 'dist')
const template = fs.readFileSync(path.join(dist, 'index.html'), 'utf8')
const esc = (s) => String(s).replace(/&/g, '&amp;').replace(/"/g, '&quot;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
const categoryTitle = (id) => CATEGORIES.find(c => c.id === id)?.title ?? 'Billket Docs'

function page({ route, title, description, body, robots = 'index, follow', jsonLd }) {
  const head = [
    `<title>${esc(title)}</title>`,
    `<meta name="description" content="${esc(description)}" />`,
    `<link rel="canonical" href="${site}${route}" />`,
    `<meta name="robots" content="${robots}" />`,
    `<meta property="og:type" content="article" />`,
    `<meta property="og:site_name" content="Billket Docs" />`,
    `<meta property="og:title" content="${esc(title)}" />`,
    `<meta property="og:description" content="${esc(description)}" />`,
    `<meta property="og:url" content="${site}${route}" />`,
    `<meta name="twitter:card" content="summary" />`,
    jsonLd ? `<script type="application/ld+json">${JSON.stringify(jsonLd).replace(/</g, '\\u003c')}</script>` : '',
  ].filter(Boolean).join('\n    ')
  const html = template
    .replace(/<title>[^<]*<\/title>/, '')
    .replace(/<meta name="description"[^>]*>/, head)
    .replace('<div id="root"></div>', `<div id="root"><div class="docs-static">${body}</div></div>`)
  if (!html.includes(`${site}${route}"`) || !html.includes('docs-static')) throw new Error(`could not pre-render ${route}`)
  return html
}
function write(route, html) {
  const dir = path.join(dist, ...route.split('/').filter(Boolean))
  fs.mkdirSync(dir, { recursive: true })
  fs.writeFileSync(path.join(dir, 'index.html'), html)
  fs.writeFileSync(`${dir}.html`, html)
}
const nav = `<nav aria-label="Documentation">${CATEGORIES.map(c => `<h2>${esc(c.title)}</h2><ul>${published.filter(a => a.category === c.id).map(a => `<li><a href="${a.route}">${esc(a.data.title)}</a></li>`).join('')}</ul>`).join('')}</nav>`

for (const a of published) {
  const crumbs = [{ name: 'Docs', url: `${site}${DOCS_BASE}` }]
  if (a.category) crumbs.push({ name: categoryTitle(a.category), url: `${site}${DOCS_BASE}#${a.category}` })
  crumbs.push({ name: a.data.title, url: `${site}${a.route}` })
  const jsonLd = [
    { '@context': 'https://schema.org', '@type': 'BreadcrumbList', itemListElement: crumbs.map((c, i) => ({ '@type': 'ListItem', position: i + 1, name: c.name, item: c.url })) },
    { '@context': 'https://schema.org', '@type': 'TechArticle', headline: a.data.title, description: a.data.description, dateModified: a.data.lastUpdated, inLanguage: 'en-IN', url: `${site}${a.route}`, publisher: { '@type': 'Organization', name: 'Billket' } },
  ]
  const body = `<main><p><a href="${DOCS_BASE}">Billket Docs</a>${a.category ? ` › ${esc(categoryTitle(a.category))}` : ''}</p><article><h1>${esc(a.data.title)}</h1><p>${esc(a.data.description)}</p>${a.html}</article></main>${nav}`
  write(a.route, page({ route: a.route, title: `${a.data.title} — Billket Docs`, description: a.data.description, body, jsonLd }))
}

const home = `<main><h1>Billket Docs</h1><p>Guides for billing, stock, GST, reports and your Billket account.</p>${nav}</main>`
write(DOCS_BASE, page({ route: DOCS_BASE, title: 'Billket Docs — help for billing, stock and GST', description: 'Step-by-step guides for Billket: GST bills, payments, stock, customers, suppliers, reports, staff, plans and fixing common problems.', body: home }))

// Documentation 404: served with status 404 by hosts that honour public/_redirects.
fs.writeFileSync(path.join(dist, 'docs', '404.html'), page({ route: `${DOCS_BASE}/404`, title: 'Page not found — Billket Docs', description: 'This Billket Docs page does not exist.', robots: 'noindex, follow', body: `<main><h1>Page not found</h1><p><a href="${DOCS_BASE}">Go to Billket Docs</a></p>${nav}</main>` }))

// Moved articles: a small page that sends visitors and search engines to the new address.
for (const [from, to] of Object.entries(REDIRECTS)) {
  const dir = path.join(dist, ...from.split('/').filter(Boolean))
  fs.mkdirSync(dir, { recursive: true })
  const html = `<!doctype html><meta charset="utf-8"><title>Moved</title><link rel="canonical" href="${site}${to}"><meta name="robots" content="noindex"><meta http-equiv="refresh" content="0; url=${to}"><a href="${to}">This page moved</a>`
  fs.writeFileSync(path.join(dir, 'index.html'), html)
}

// Sitemap: the public pages already listed, plus every published article.
const sitemapFile = path.join(publicDir, 'sitemap.xml')
const existing = [...fs.readFileSync(sitemapFile, 'utf8').matchAll(/<loc>([^<]+)<\/loc>/g)].map(m => m[1].replace('https://billket.com', site))
const entries = [...existing.map(loc => `  <url><loc>${loc}</loc></url>`),
  `  <url><loc>${site}${DOCS_BASE}</loc></url>`,
  ...published.map(a => `  <url><loc>${site}${a.route}</loc><lastmod>${a.data.lastUpdated}</lastmod></url>`)]
fs.writeFileSync(path.join(dist, 'sitemap.xml'), `<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n${entries.join('\n')}\n</urlset>\n`)
// llms.txt (llmstxt.org): a plain Markdown map of the public site for AI tools.
// Built from the same published articles as the docs, so it never goes stale.
const llmsLine = (a) => `- [${a.data.title}](${site}${a.route}): ${a.data.description}`
const llms = [
  '# Billket',
  '',
  '> Billket is a GST billing, inventory and payments app for Indian businesses, on Android and on the web. It needs an internet connection: bills, stock and payments are saved on Billket\'s servers so every phone and the web show the same figures.',
  '',
  `- Website: ${site}/`,
  '- Web app (sign-in required): https://app.billket.com/',
  `- Documentation: ${site}${DOCS_BASE}`,
  '',
  ...CATEGORIES.flatMap(c => {
    const list = published.filter(a => a.category === c.id)
    return list.length ? [`## ${c.title}`, '', c.description, '', ...list.map(llmsLine), ''] : []
  }),
  '## Legal',
  '',
  `- [Privacy Policy](${site}/privacy): how Billket collects, uses, keeps and deletes personal data.`,
  `- [Terms of Service](${site}/terms): the terms for using Billket.`,
  `- [Delete your account](${site}/account-deletion): how to delete a Billket account and its data.`,
  '',
]
fs.writeFileSync(path.join(dist, 'llms.txt'), llms.join('\n'))
// robots.txt points at the sitemap on the site's real address (VITE_PUBLIC_SITE_URL).
const robotsFile = path.join(dist, 'robots.txt')
if (fs.existsSync(robotsFile)) fs.writeFileSync(robotsFile, fs.readFileSync(robotsFile, 'utf8').replace(/^Sitemap: .*$/m, `Sitemap: ${site}/sitemap.xml`))
console.log(`Billket Docs pre-rendered: ${published.length} articles, home, 404, sitemap (${entries.length} URLs)`)
