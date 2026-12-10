import { StatusArt } from '../components/StatusArt'
import '../components/StatusScreen.css'
import { useEffect, useMemo, useRef, useState, type ReactNode } from 'react'
import { Link, Navigate, useLocation, useNavigate } from 'react-router-dom'
import { ArrowLeft, ArrowRight, BookOpen, ChevronDown, ChevronRight, ExternalLink, Menu, Search, X } from 'lucide-react'
import plans from './data/plans.json'
import { CATEGORIES, DOCS_BASE, PLATFORMS, REDIRECTS } from './config.js'
import { byRoute, manifest, planLabel, type DocMeta } from './docsData'
import { parseFrontMatter, renderMarkdown, type Heading } from './lib/markdown.js'
import { buildComponents } from './lib/components.js'
import { LEGAL_OWNER_FACTS } from '../features/legal/legalConfig'
import { SearchDialog } from './SearchDialog'
import './docs.css'
import { appLink, websiteLink } from '../lib/sites'

const loaders = import.meta.glob('./content/**/*.md', { query: '?raw', import: 'default' }) as Record<string, () => Promise<string>>
const components = buildComponents(plans, LEGAL_OWNER_FACTS)
const SITE = ((import.meta.env.VITE_PUBLIC_SITE_URL as string | undefined) || 'https://billket.com').replace(/\/$/, '')
const NAV_KEY = 'billket.docs.nav'
const YEAR = new Date().getFullYear()

const formatDate = (iso: string) => new Date(`${iso}T00:00:00`).toLocaleDateString('en-IN', { day: 'numeric', month: 'short', year: 'numeric' })

function setHead(title: string, description: string, route: string, robots = 'index, follow') {
  document.title = title
  const upsert = (selector: string, make: () => HTMLElement, attr: string, value: string) => {
    let el = document.head.querySelector<HTMLElement>(selector)
    if (!el) { el = make(); document.head.appendChild(el) }
    el.setAttribute(attr, value)
  }
  const meta = (name: string, property = false) => () => { const m = document.createElement('meta'); m.setAttribute(property ? 'property' : 'name', name); return m }
  upsert('meta[name="description"]', meta('description'), 'content', description)
  upsert('meta[name="robots"]', meta('robots'), 'content', robots)
  upsert('link[rel="canonical"]', () => Object.assign(document.createElement('link'), { rel: 'canonical' }), 'href', `${SITE}${route}`)
  upsert('meta[property="og:title"]', meta('og:title', true), 'content', title)
  upsert('meta[property="og:description"]', meta('og:description', true), 'content', description)
  upsert('meta[property="og:url"]', meta('og:url', true), 'content', `${SITE}${route}`)
}

/** Opens internal links inside rendered Markdown without a full page reload. */
function useInternalLinks(ref: React.RefObject<HTMLElement | null>) {
  const navigate = useNavigate()
  useEffect(() => {
    const el = ref.current
    if (!el) return
    const onClick = (event: MouseEvent) => {
      const target = event.target as HTMLElement
      const anchor = target.closest('a')
      if (!anchor || event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || anchor.target === '_blank') return
      const href = anchor.getAttribute('href') ?? ''
      if (href.startsWith('#')) return
      if (href.startsWith('/')) { event.preventDefault(); navigate(href) }
    }
    el.addEventListener('click', onClick)
    return () => el.removeEventListener('click', onClick)
  }, [ref, navigate])
}

export default function DocsApp() {
  const location = useLocation()
  const path = location.pathname.replace(/\/+$/, '') || DOCS_BASE
  // The drawer belongs to the page it was opened on, so following a link closes it.
  const [navOpenOn, setNavOpenOn] = useState<string | null>(null)
  const navOpen = navOpenOn === path
  const [searchOpen, setSearchOpen] = useState(false)
  const [searchSeed, setSearchSeed] = useState('')
  const searchButton = useRef<HTMLButtonElement>(null)

  useEffect(() => {
    const onKey = (event: KeyboardEvent) => {
      const typing = /input|textarea|select/i.test((event.target as HTMLElement)?.tagName ?? '')
      if ((event.key.toLowerCase() === 'k' && (event.ctrlKey || event.metaKey)) || (event.key === '/' && !typing)) {
        event.preventDefault(); setSearchSeed(''); setSearchOpen(true)
      }
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [])

  const openSearch = (seed = '') => { setSearchSeed(seed); setSearchOpen(true) }
  const redirect = REDIRECTS[path]
  if (redirect) return <Navigate to={`${redirect}${location.hash}`} replace />
  const doc = byRoute.get(path)
  const isHome = path === DOCS_BASE

  return <div className="docs-root">
    <a className="docs-skip" href="#docs-main">Skip to content</a>
    <header className="docs-header">
      <div className="docs-header-inner">
        <button type="button" className="docs-icon-button docs-menu-button" aria-label="Open documentation menu" aria-expanded={navOpen} aria-controls="docs-drawer" onClick={() => setNavOpenOn(path)}><Menu size={20} /></button>
        <Link to={DOCS_BASE} className="docs-brand" aria-label="Billket Docs home">
          <img src="/billket-logo.png" alt="" width={28} height={28} />
          <span>Bill<em>ket</em></span><span className="docs-brand-tag">Docs</span>
        </Link>
        <button ref={searchButton} type="button" className="docs-search-trigger" onClick={() => openSearch()} aria-label="Search the docs" aria-keyshortcuts="Control+K Meta+K /">
          <Search size={16} aria-hidden="true" /><span>Search the docs</span><kbd>Ctrl K</kbd>
        </button>
        <nav className="docs-header-links" aria-label="Billket">
          <a href={websiteLink('/')}>billket.com</a>
          <a href={appLink('/')} className="docs-open-app">Open Billket <ExternalLink size={14} aria-hidden="true" /></a>
        </nav>
      </div>
    </header>

    <div className={`docs-shell${isHome ? ' docs-shell-home' : ''}`}>
      <aside className="docs-sidebar" aria-label="Documentation">
        <DocsNav current={path} />
      </aside>
      {navOpen && <Drawer onClose={() => setNavOpenOn(null)}><DocsNav current={path} /></Drawer>}
      {isHome ? <DocsHome onSearch={openSearch} /> : doc ? <Article key={doc.route} doc={doc} /> : <NotFound path={path} onSearch={openSearch} />}
    </div>

    <footer className="docs-footer">
      <div className="docs-footer-inner">
        <span>© {YEAR} Billket</span>
        <nav aria-label="Legal">
          <a href="/privacy">Privacy Policy</a><a href="/terms">Terms of Service</a><a href="/account-deletion">Delete your account</a>
        </nav>
      </div>
    </footer>

    {searchOpen && <SearchDialog initialQuery={searchSeed} onClose={() => { setSearchOpen(false); searchButton.current?.focus() }} />}
  </div>
}

function readNavState(): Record<string, boolean> {
  try { return JSON.parse(sessionStorage.getItem(NAV_KEY) ?? '{}') as Record<string, boolean> } catch { return {} }
}

function DocsNav({ current }: { current: string }) {
  // Groups the reader opened or closed stay that way; the current article's group starts open.
  const [choices, setChoices] = useState(readNavState)
  const active = byRoute.get(current)?.category
  const isOpen = (id: string) => choices[id] ?? id === active
  const toggle = (id: string) => setChoices(prev => {
    const next = { ...prev, [id]: !(prev[id] ?? id === active) }
    try { sessionStorage.setItem(NAV_KEY, JSON.stringify(next)) } catch { /* private mode */ }
    return next
  })
  const rootDocs = manifest.filter(d => !d.category)
  return <nav className="docs-nav" aria-label="Documentation sections">
    <Link to={DOCS_BASE} className="docs-nav-home" aria-current={current === DOCS_BASE ? 'page' : undefined}><BookOpen size={16} aria-hidden="true" /> Overview</Link>
    {CATEGORIES.map(category => {
      const docs = manifest.filter(d => d.category === category.id)
      const expanded = isOpen(category.id)
      const listId = `docs-nav-${category.id}`
      return <div className="docs-nav-group" key={category.id}>
        <button type="button" className="docs-nav-toggle" aria-expanded={expanded} aria-controls={listId} onClick={() => toggle(category.id)}>
          {expanded ? <ChevronDown size={15} aria-hidden="true" /> : <ChevronRight size={15} aria-hidden="true" />}{category.title}
        </button>
        <ul id={listId} hidden={!expanded}>
          {docs.map(d => <li key={d.route}><Link to={d.route} aria-current={d.route === current ? 'page' : undefined}>{d.title}</Link></li>)}
        </ul>
      </div>
    })}
    {rootDocs.length > 0 && <div className="docs-nav-group docs-nav-extra">
      {rootDocs.map(d => <Link key={d.route} to={d.route} aria-current={d.route === current ? 'page' : undefined}>{d.title}</Link>)}
    </div>}
  </nav>
}

function Drawer({ onClose, children }: { onClose: () => void; children: ReactNode }) {
  const panel = useRef<HTMLDivElement>(null)
  useEffect(() => {
    const previous = document.activeElement as HTMLElement | null
    panel.current?.querySelector<HTMLElement>('button, a')?.focus()
    const onKey = (event: KeyboardEvent) => {
      if (event.key === 'Escape') onClose()
      if (event.key === 'Tab' && panel.current) {
        const items = [...panel.current.querySelectorAll<HTMLElement>('button:not([hidden]), a[href]')].filter(el => el.offsetParent !== null)
        const first = items[0], last = items[items.length - 1]
        if (event.shiftKey && document.activeElement === first) { event.preventDefault(); last?.focus() }
        else if (!event.shiftKey && document.activeElement === last) { event.preventDefault(); first?.focus() }
      }
    }
    document.addEventListener('keydown', onKey)
    document.body.style.overflow = 'hidden'
    return () => { document.removeEventListener('keydown', onKey); document.body.style.overflow = ''; previous?.focus() }
  }, [onClose])
  return <div className="docs-drawer-backdrop" onClick={event => { if (event.target === event.currentTarget) onClose() }}>
    <div ref={panel} id="docs-drawer" className="docs-drawer" role="dialog" aria-modal="true" aria-label="Documentation menu">
      <div className="docs-drawer-head"><span>Billket Docs</span><button type="button" className="docs-icon-button" onClick={onClose} aria-label="Close menu"><X size={20} /></button></div>
      {children}
    </div>
  </div>
}

function DocsHome({ onSearch }: { onSearch: (seed?: string) => void }) {
  useEffect(() => { setHead('Billket Docs — help for billing, stock and GST', 'Step-by-step guides for Billket: GST bills, payments, stock, customers, suppliers, reports, staff, plans and fixing common problems.', DOCS_BASE) }, [])
  const [query, setQuery] = useState('')
  const ref = useRef<HTMLElement>(null)
  useInternalLinks(ref)
  const pick = (routes: string[]) => routes.map(r => byRoute.get(r)).filter((d): d is DocMeta => !!d)
  const start = pick(['/docs/getting-started/quickstart', '/docs/getting-started/create-account', '/docs/getting-started/business-setup', '/docs/getting-started/how-billket-works'])
  const tasks = pick(['/docs/billing/create-invoice', '/docs/money/record-payments', '/docs/inventory/add-items', '/docs/parties/add-parties', '/docs/purchases/record-purchase', '/docs/billing/print-and-share', '/docs/gst/gst-reports', '/docs/team/staff-and-roles'])
  const help = pick(['/docs/troubleshooting/connection-problems', '/docs/troubleshooting/bill-not-confirmed', '/docs/troubleshooting/otp-not-received', '/docs/plans/plans-and-limits'])
  const latest = byRoute.get('/docs/changelog')
  return <main id="docs-main" ref={ref} className="docs-home" tabIndex={-1}>
    <section className="docs-home-hero" aria-labelledby="docs-home-title">
      <h1 id="docs-home-title">Billket Docs</h1>
      <p>Guides for making bills, keeping stock, GST, reports and running your Billket account.</p>
      <form className="docs-home-search" role="search" onSubmit={event => { event.preventDefault(); onSearch(query) }}>
        <Search size={18} aria-hidden="true" />
        <label className="docs-visually-hidden" htmlFor="docs-home-q">Search the docs</label>
        <input id="docs-home-q" type="search" placeholder="Search, for example “cancel a bill”" value={query} onChange={event => setQuery(event.target.value)} onFocus={() => { if (!query) onSearch('') }} autoComplete="off" />
        <kbd>Ctrl K</kbd>
      </form>
    </section>

    <section aria-labelledby="docs-start">
      <h2 id="docs-start">Get started</h2>
      <div className="docs-card-grid">
        {start.map((d, i) => <Link key={d.route} to={d.route} className="docs-card"><span className="docs-card-step">{i + 1}</span><strong>{d.title}</strong><span>{d.description}</span></Link>)}
      </div>
    </section>

    <section aria-labelledby="docs-tasks" className="docs-home-split">
      <div>
        <h2 id="docs-tasks">Everyday tasks</h2>
        <ul className="docs-link-list">{tasks.map(d => <li key={d.route}><Link to={d.route}>{d.title}</Link><span>{d.description}</span></li>)}</ul>
      </div>
      <div>
        <h2 id="docs-help">Need help?</h2>
        <ul className="docs-link-list">{help.map(d => <li key={d.route}><Link to={d.route}>{d.title}</Link><span>{d.description}</span></li>)}</ul>
        {latest && <div className="docs-latest"><h3>What’s new</h3><p>{latest.description}</p><Link to={latest.route}>Read the release notes <ArrowRight size={14} aria-hidden="true" /></Link></div>}
      </div>
    </section>

    <section aria-labelledby="docs-all">
      <h2 id="docs-all">All topics</h2>
      <div className="docs-topic-grid">
        {CATEGORIES.map(category => {
          const docs = manifest.filter(d => d.category === category.id)
          return <div key={category.id} id={category.id} className="docs-topic">
            <h3><Link to={docs[0]?.route ?? DOCS_BASE}>{category.title}</Link></h3>
            <p>{category.description}</p>
            <ul>{docs.slice(0, 5).map(d => <li key={d.route}><Link to={d.route}>{d.title}</Link></li>)}</ul>
            {docs.length > 5 && <Link className="docs-topic-more" to={docs[5].route}>{docs.length - 5} more in {category.title.toLowerCase()}</Link>}
          </div>
        })}
      </div>
    </section>

    <section className="docs-home-note" aria-labelledby="docs-note">
      <h2 id="docs-note">Billket needs the internet</h2>
      <p>Billket keeps your business records on its servers, so every bill, payment and stock change needs a working internet connection. <Link to="/docs/getting-started/how-billket-works">How Billket works online</Link>.</p>
    </section>
  </main>
}

function Article({ doc }: { doc: DocMeta }) {
  const [state, setState] = useState<{ html: string; headings: Heading[] } | null>(null)
  const [failed, setFailed] = useState(false)
  const error = failed || !loaders[doc.file]
  const [zoom, setZoom] = useState<{ src: string; alt: string } | null>(null)
  const ref = useRef<HTMLElement>(null)
  const location = useLocation()
  useInternalLinks(ref)

  useEffect(() => {
    setHead(`${doc.title} — Billket Docs`, doc.description, doc.route)
    let alive = true
    const load = loaders[doc.file]
    if (!load) return
    load().then(source => {
      if (!alive) return
      const { body } = parseFrontMatter(source)
      setState(renderMarkdown(body, { components }))
    }).catch(() => { if (alive) setFailed(true) })
    return () => { alive = false }
  }, [doc])

  // Jump to #section after the article renders; otherwise start at the top.
  useEffect(() => {
    if (!state) return
    const id = decodeURIComponent(location.hash.slice(1))
    const target = id ? document.getElementById(id) : null
    if (target) target.scrollIntoView()
    else window.scrollTo(0, 0)
  }, [state, location.hash])

  // Copy buttons, tabs and enlargeable screenshots inside the rendered article.
  useEffect(() => {
    const el = ref.current
    if (!el || !state) return
    const onClick = (event: MouseEvent) => {
      const target = event.target as HTMLElement
      const copy = target.closest<HTMLButtonElement>('[data-copy]')
      if (copy) {
        const code = copy.parentElement?.querySelector('code')?.textContent ?? ''
        void navigator.clipboard?.writeText(code).then(() => { copy.textContent = 'Copied'; setTimeout(() => { copy.textContent = 'Copy' }, 1600) })
        return
      }
      const tab = target.closest<HTMLButtonElement>('[role="tab"]')
      if (tab) { selectTab(tab); return }
      const zoomButton = target.closest<HTMLButtonElement>('[data-zoom]')
      if (zoomButton) setZoom({ src: zoomButton.dataset.zoom ?? '', alt: zoomButton.querySelector('img')?.alt ?? '' })
    }
    const onKey = (event: KeyboardEvent) => {
      const tab = (event.target as HTMLElement).closest<HTMLButtonElement>('[role="tab"]')
      if (!tab || !['ArrowLeft', 'ArrowRight', 'Home', 'End'].includes(event.key)) return
      const tabs = [...(tab.parentElement?.querySelectorAll<HTMLButtonElement>('[role="tab"]') ?? [])]
      const i = tabs.indexOf(tab)
      const next = event.key === 'Home' ? 0 : event.key === 'End' ? tabs.length - 1 : (i + (event.key === 'ArrowRight' ? 1 : -1) + tabs.length) % tabs.length
      event.preventDefault(); selectTab(tabs[next]); tabs[next].focus()
    }
    el.addEventListener('click', onClick)
    el.addEventListener('keydown', onKey)
    return () => { el.removeEventListener('click', onClick); el.removeEventListener('keydown', onKey) }
  }, [state])

  const index = manifest.indexOf(doc)
  const prev = index > 0 ? manifest[index - 1] : null
  const next = index < manifest.length - 1 ? manifest[index + 1] : null
  const category = CATEGORIES.find(c => c.id === doc.category)
  const related = doc.related.map(r => byRoute.get(r)).filter((d): d is DocMeta => !!d)
  const toc = state?.headings ?? []

  return <>
    <main id="docs-main" ref={ref} className="docs-main" tabIndex={-1}>
      <nav className="docs-breadcrumbs" aria-label="Breadcrumb">
        <ol>
          <li><Link to={DOCS_BASE}>Docs</Link></li>
          {category && <li><Link to={manifest.find(d => d.category === category.id)?.route ?? DOCS_BASE}>{category.title}</Link></li>}
          <li aria-current="page">{doc.title}</li>
        </ol>
      </nav>
      <article className="docs-article" aria-labelledby="docs-title">
        <header className="docs-article-head">
          <h1 id="docs-title">{doc.title}</h1>
          <p className="docs-lede">{doc.description}</p>
          <dl className="docs-meta">
            <div><dt>Works in</dt><dd>{doc.platforms.map(p => <span key={p} className="docs-badge">{PLATFORMS[p as keyof typeof PLATFORMS] ?? p}</span>)}</dd></div>
            <div><dt>Plans</dt><dd><span className="docs-badge docs-badge-plan">{planLabel(doc.plans)}</span></dd></div>
            <div><dt>Updated</dt><dd><time dateTime={doc.lastUpdated}>{formatDate(doc.lastUpdated)}</time></dd></div>
          </dl>
        </header>
        {toc.length > 2 && <details className="docs-toc-mobile"><summary>On this page</summary><TocList headings={toc} /></details>}
        {error ? <div className="docs-callout docs-callout-warning" role="alert"><p className="docs-callout-title">This page could not be loaded</p><p>Check your connection and <button type="button" className="docs-linkish" onClick={() => window.location.reload()}>reload the page</button>.</p></div>
          : !state ? <div className="docs-loading" aria-busy="true" aria-live="polite">Loading…</div>
          : <div className="docs-prose" dangerouslySetInnerHTML={{ __html: state.html }} />}
        {related.length > 0 && <section className="docs-related" aria-labelledby="docs-related-title">
          <h2 id="docs-related-title">Related articles</h2>
          <ul>{related.map(r => <li key={r.route}><Link to={r.route}>{r.title}</Link><span>{r.description}</span></li>)}</ul>
        </section>}
        <nav className="docs-pager" aria-label="Previous and next article">
          {prev ? <Link to={prev.route} className="docs-pager-prev"><span><ArrowLeft size={14} aria-hidden="true" /> Previous</span><strong>{prev.title}</strong></Link> : <span />}
          {next ? <Link to={next.route} className="docs-pager-next"><span>Next <ArrowRight size={14} aria-hidden="true" /></span><strong>{next.title}</strong></Link> : <span />}
        </nav>
      </article>
    </main>
    <aside className="docs-toc" aria-label="On this page">
      {toc.length > 0 && <><p className="docs-toc-title">On this page</p><TocList headings={toc} spy /></>}
    </aside>
    {zoom && <Lightbox {...zoom} onClose={() => setZoom(null)} />}
  </>
}

function selectTab(tab: HTMLButtonElement) {
  const list = tab.parentElement
  const group = list?.parentElement
  if (!list || !group) return
  for (const t of list.querySelectorAll<HTMLButtonElement>('[role="tab"]')) {
    const selected = t === tab
    t.setAttribute('aria-selected', String(selected))
    t.tabIndex = selected ? 0 : -1
    const panel = group.querySelector<HTMLElement>(`#${t.getAttribute('aria-controls')}`)
    if (panel) panel.hidden = !selected
  }
}

function TocList({ headings, spy = false }: { headings: Heading[]; spy?: boolean }) {
  const [active, setActive] = useState(headings[0]?.id ?? '')
  useEffect(() => {
    if (!spy || typeof IntersectionObserver === 'undefined') return
    const elements = headings.map(h => document.getElementById(h.id)).filter((el): el is HTMLElement => !!el)
    const visible = new Map<string, boolean>()
    const observer = new IntersectionObserver(entries => {
      for (const entry of entries) visible.set(entry.target.id, entry.isIntersecting)
      const first = headings.find(h => visible.get(h.id))
      if (first) setActive(first.id)
    }, { rootMargin: '-72px 0px -65% 0px' })
    elements.forEach(el => observer.observe(el))
    return () => observer.disconnect()
  }, [headings, spy])
  return <ul className="docs-toc-list">
    {headings.map(h => <li key={h.id} className={h.depth === 3 ? 'docs-toc-sub' : undefined}>
      <a href={`#${h.id}`} aria-current={spy && h.id === active ? 'location' : undefined} onClick={() => setActive(h.id)}>{h.text}</a>
    </li>)}
  </ul>
}

function Lightbox({ src, alt, onClose }: { src: string; alt: string; onClose: () => void }) {
  const close = useRef<HTMLButtonElement>(null)
  useEffect(() => {
    const previous = document.activeElement as HTMLElement | null
    close.current?.focus()
    const onKey = (event: KeyboardEvent) => { if (event.key === 'Escape' || event.key === 'Tab') { if (event.key === 'Tab') event.preventDefault(); if (event.key === 'Escape') onClose() } }
    document.addEventListener('keydown', onKey)
    return () => { document.removeEventListener('keydown', onKey); previous?.focus() }
  }, [onClose])
  return <div className="docs-lightbox" role="dialog" aria-modal="true" aria-label={alt || 'Enlarged image'} onClick={onClose}>
    <button ref={close} type="button" className="docs-icon-button docs-lightbox-close" aria-label="Close image" onClick={onClose}><X size={22} /></button>
    <img src={src} alt={alt} onClick={event => event.stopPropagation()} />
  </div>
}

function NotFound({ path, onSearch }: { path: string; onSearch: (seed?: string) => void }) {
  useEffect(() => { setHead('Page not found — Billket Docs', 'This Billket Docs page does not exist.', path, 'noindex, follow') }, [path])
  const guess = path.endsWith('/404.html') ? '' : path.split('/').pop()?.replace(/-/g, ' ') ?? ''
  const suggestions = useMemo(() => {
    const words = guess.split(' ').filter(w => w.length > 2)
    return manifest.filter(d => words.some(w => d.route.includes(w) || d.title.toLowerCase().includes(w))).slice(0, 5)
  }, [guess])
  return <main id="docs-main" className="docs-main docs-notfound" tabIndex={-1}>
    <div className="docs-notfound-art"><StatusArt kind="not-found" /></div>
    <p className="ss-eyebrow">Error 404</p>
    <h1>We couldn’t find that page</h1>
    <p>{path.endsWith('/404.html') ? 'That page' : <>The address <code>{path}</code></>} isn’t part of Billket Docs. It may have moved, or the link may be mistyped.</p>
    {suggestions.length > 0 && <><h2>Did you mean</h2><ul className="docs-link-list">{suggestions.map(d => <li key={d.route}><Link to={d.route}>{d.title}</Link><span>{d.description}</span></li>)}</ul></>}
    <p className="docs-notfound-actions"><button type="button" className="docs-button" onClick={() => onSearch(guess)}><Search size={16} aria-hidden="true" /> Search the docs</button><Link className="docs-button docs-button-quiet" to={DOCS_BASE}>Go to the docs home</Link></p>
  </main>
}
