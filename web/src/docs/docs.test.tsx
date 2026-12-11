// @vitest-environment jsdom
import '@testing-library/jest-dom/vitest'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { execFileSync } from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { MemoryRouter, Route, Routes } from 'react-router-dom'
import DocsApp from './DocsApp'
import { manifest, planLabel } from './docsData'
import { parseFrontMatter, renderMarkdown, sectionsOf, slugify } from './lib/markdown.js'
import { buildComponents } from './lib/components.js'
import { searchDocs, highlight, type IndexEntry } from './search'
import searchIndex from './generated/search-index.json'
import plans from './data/plans.json'

const webRoot = path.resolve(import.meta.dirname, '../..')
const contentDir = path.join(webRoot, 'src/docs/content')
const allMarkdown = () => {
  const out: { file: string; text: string }[] = []
  const walk = (dir: string) => { for (const e of fs.readdirSync(dir, { withFileTypes: true })) { const f = path.join(dir, e.name); if (e.isDirectory()) walk(f); else if (f.endsWith('.md')) out.push({ file: f, text: fs.readFileSync(f, 'utf8') }) } }
  walk(contentDir)
  return out
}

describe('Billket Docs Markdown', () => {
  it('reads front matter values and lists', () => {
    const { data, body } = parseFrontMatter('---\ntitle: Hello\norder: 3\nok: true\nplatforms: [android, web]\n---\n\nBody')
    expect(data).toEqual({ title: 'Hello', order: 3, ok: true, platforms: ['android', 'web'] })
    expect(body.trim()).toBe('Body')
  })

  it('escapes HTML so article text can never inject markup', () => {
    const { html } = renderMarkdown('A <script>alert(1)</script> & **bold** `<b>`')
    expect(html).not.toContain('<script>')
    expect(html).toContain('&lt;script&gt;')
    expect(html).toContain('<strong>bold</strong>')
    expect(html).toContain('<code>&lt;b&gt;</code>')
  })

  it('gives headings stable, unique ids and returns them for the contents list', () => {
    const { html, headings } = renderMarkdown('## Make a bill\n\n### Step one\n\n## Make a bill\n\n## Custom {#my-id}')
    expect(headings.map(h => h.id)).toEqual(['make-a-bill', 'step-one', 'make-a-bill-2', 'my-id'])
    expect(html).toContain('<h2 id="make-a-bill">')
    expect(slugify('GST on your bills (B2B)')).toBe('gst-on-your-bills-b2b')
  })

  it('renders callouts, tables, steps, tabs and keyboard keys', () => {
    const { html } = renderMarkdown('> [!WARNING]\n> Careful\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\n:::steps\n1. One\n2. Two\n:::\n\n:::tabs\n@tab Android app\nApp text\n@tab Web app\nWeb text\n:::\n\nPress [[Ctrl]] + [[K]]')
    expect(html).toContain('docs-callout-warning')
    expect(html).toContain('<th scope="col">A</th>')
    expect(html).toContain('class="docs-steps"')
    expect(html).toContain('role="tablist"')
    expect(html).toMatch(/role="tabpanel"[^>]*hidden/)
    expect(html).toContain('<kbd>Ctrl</kbd>')
  })

  it('opens outside links in a new tab safely, and keeps docs links in the page', () => {
    const { html } = renderMarkdown('[Portal](https://example.gov.in) and [Bills](/docs/billing/create-invoice)')
    expect(html).toContain('href="https://example.gov.in" target="_blank" rel="noopener noreferrer"')
    expect(html).toContain('<a href="/docs/billing/create-invoice">Bills</a>')
  })

  it('refuses unknown components so a typo cannot publish a blank block', () => {
    expect(() => renderMarkdown('{{nope}}')).toThrow(/unknown component/)
  })

  it('splits text into searchable sections with the same ids as the page', () => {
    const sections = sectionsOf('Intro text\n\n## First part\n\nHello [link](/x)\n\n## First part\n\nAgain')
    expect(sections.map(s => s.id)).toEqual(['', 'first-part', 'first-part-2'])
    expect(sections[1].text).toBe('Hello link')
  })
})

describe('Billket Docs plan table', () => {
  it('shows every plan price and limit from the plan data', () => {
    const { 'plan-table': table, 'plan-prices': prices } = buildComponents(plans)
    for (const price of ['₹799', '₹1,699', '₹2,999', '₹4,999']) expect(prices).toContain(price)
    expect(prices).toContain('₹5,899') // Business Pro with 18% GST
    expect(table).toContain('Unlimited')
    expect(table).not.toMatch(/loyalty|windows|offline/i)
  })

  it('never invents a support contact', () => {
    expect(buildComponents(plans)['support-contact']).toContain("haven't been published yet")
    expect(buildComponents(plans, { supportEmail: 'help@example.com' })['support-contact']).toContain('mailto:help@example.com')
  })

  it('labels plan availability in words', () => {
    expect(planLabel(['all'])).toBe('All plans')
    expect(planLabel(['silver', 'gold', 'business_pro'])).toBe('Silver and above')
    expect(planLabel(['gold'])).toBe('Gold')
  })
})

describe('Billket Docs search', () => {
  const index = searchIndex as IndexEntry[]
  it('finds articles by everyday words, not only exact titles', () => {
    expect(searchDocs(index, 'cancel bill')[0].route).toBe('/docs/billing/edit-and-cancel')
    expect(searchDocs(index, 'receipt printer').some(r => r.route === '/docs/billing/print-and-share')).toBe(true)
    expect(searchDocs(index, 'employee').some(r => r.route === '/docs/team/staff-and-roles')).toBe(true)
    expect(searchDocs(index, 'otp')[0].route).toMatch(/otp|sign-in/)
  })

  it('matches unfinished words while typing', () => {
    expect(searchDocs(index, 'gstr').length).toBeGreaterThan(0)
    expect(searchDocs(index, 'quotat')[0].route).toBe('/docs/sales-documents/quotations')
  })

  it('points results at the matching section', () => {
    const result = searchDocs(index, 'reverse charge')[0]
    expect(result.route).toBe('/docs/billing/gst-on-bills')
    expect(result.anchor).toBe('reverse-charge')
  })

  it('returns nothing for nonsense, and highlights matched words', () => {
    expect(searchDocs(index, 'zzqqxx')).toEqual([])
    expect(highlight('Make a bill', 'bill').filter(p => p.hit).map(p => p.text)).toEqual(['bill'])
  })
})

describe('Billket Docs content', () => {
  it('passes the content checks and the generated files are up to date', () => {
    expect(() => execFileSync(process.execPath, ['scripts/docs-build.mjs', '--check'], { cwd: webRoot, stdio: 'pipe' })).not.toThrow()
  })

  it('publishes only files from the docs content folder', () => {
    for (const doc of manifest) expect(doc.file.startsWith('./content/')).toBe(true)
    const routes = (searchIndex as IndexEntry[]).map(e => e.route)
    expect(routes.every(r => r.startsWith('/docs/'))).toBe(true)
    expect(JSON.stringify(searchIndex)).not.toMatch(/DOCUMENTATION_|LEGAL_COMPLIANCE|HANDOVER|runbook/i)
  })

  it('covers every part of Billket with real articles', () => {
    expect(manifest.length).toBeGreaterThanOrEqual(60)
    const categories = new Set(manifest.map(d => d.category))
    for (const c of ['getting-started', 'billing', 'inventory', 'parties', 'purchases', 'money', 'reports', 'gst', 'team', 'plans', 'account', 'troubleshooting']) expect(categories.has(c)).toBe(true)
  })

  it('never claims offline use, loyalty, a Windows app or an iPhone app', () => {
    for (const { file, text } of allMarkdown()) {
      expect(text, file).not.toMatch(/works offline|offline mode|bill offline|loyalty|reward points|windows (app|desktop)|desktop app|available on the app store/i)
    }
  })

  it('states that Billket needs the internet', () => {
    const online = allMarkdown().find(m => m.file.endsWith('how-billket-works.md'))!.text
    expect(online).toMatch(/needs a working internet connection/)
    expect(online).toMatch(/doesn't keep unsaved bills to send later/)
  })

  it('links to the legal pages instead of copying them', () => {
    const text = allMarkdown().map(m => m.text).join('\n')
    for (const link of ['(/privacy)', '(/terms)', '(/account-deletion)']) expect(text).toContain(link)
  })
})

function renderAt(path: string) {
  return render(<MemoryRouter initialEntries={[path]}><Routes><Route path="/docs/*" element={<DocsApp />} /><Route path="/docs" element={<DocsApp />} /></Routes></MemoryRouter>)
}

describe('Billket Docs pages', () => {
  afterEach(cleanup)
  it('shows the docs home with topics and search', async () => {
    renderAt('/docs')
    expect(await screen.findByRole('heading', { level: 1, name: 'Billket Docs' })).toBeInTheDocument()
    expect(screen.getByRole('heading', { name: 'All topics' })).toBeInTheDocument()
    expect(screen.getAllByRole('link', { name: 'Make a sales bill' }).length).toBeGreaterThan(0)
    expect(document.title).toMatch(/Billket Docs/)
  })

  it('opens an article with breadcrumbs, plan, contents and next/previous links', async () => {
    renderAt('/docs/billing/create-invoice')
    expect(await screen.findByRole('heading', { level: 1, name: 'Make a sales bill' })).toBeInTheDocument()
    await waitFor(() => expect(screen.getAllByText('Credit limits').length).toBeGreaterThan(0), { timeout: 5000 })
    expect(screen.getByRole('navigation', { name: 'Breadcrumb' })).toHaveTextContent('Bills and invoices')
    expect(screen.getByText('All plans')).toBeInTheDocument()
    expect(screen.getByRole('navigation', { name: 'Previous and next article' })).toBeInTheDocument()
    expect(document.querySelector('link[rel="canonical"]')?.getAttribute('href')).toBe('https://billket.com/docs/billing/create-invoice')
  })

  it('switches tabs inside an article', async () => {
    renderAt('/docs/billing/create-invoice')
    const webTab = (await screen.findAllByRole('tab', { name: 'Web app' }))[0]
    fireEvent.click(webTab)
    expect(webTab).toHaveAttribute('aria-selected', 'true')
    expect(document.getElementById(webTab.getAttribute('aria-controls')!)).not.toHaveAttribute('hidden')
  })

  it('shows a docs 404 that is not indexed', async () => {
    renderAt('/docs/billing/does-not-exist')
    expect(await screen.findByRole('heading', { name: 'We couldn’t find that page' })).toBeInTheDocument()
    expect(document.querySelector('meta[name="robots"]')?.getAttribute('content')).toBe('noindex, follow')
  })

  it('opens search with Ctrl+K and finds an article', async () => {
    vi.spyOn(window, 'scrollTo').mockImplementation(() => {})
    renderAt('/docs')
    await screen.findByRole('heading', { level: 1, name: 'Billket Docs' })
    act(() => { fireEvent.keyDown(window, { key: 'k', ctrlKey: true }) })
    const box = await screen.findByRole('combobox', { name: 'Search the docs' })
    fireEvent.change(box, { target: { value: 'e-way bill' } })
    const results = await screen.findAllByRole('option')
    expect(results.some(result => result.textContent?.includes('E-way bills'))).toBe(true)
    fireEvent.keyDown(box, { key: 'Escape' })
    await waitFor(() => expect(screen.queryByRole('dialog', { name: 'Search Billket Docs' })).not.toBeInTheDocument())
  })
})
