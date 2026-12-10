import { useEffect, type ReactNode } from 'react'
import { Link } from 'react-router-dom'
import { canonicalUrl, isLegalPublished, LEGAL_DOCUMENTS, missingOwnerFacts, type LegalDocumentId } from './legalConfig'
import './legal.css'

export type LegalSection = { id: string; title: string; body: ReactNode }

const COPYRIGHT_YEAR = new Date().getFullYear()

function setMeta(selector: string, create: () => HTMLElement, apply: (el: HTMLElement) => void) {
  let el = document.head.querySelector<HTMLElement>(selector)
  if (!el) { el = create(); document.head.appendChild(el) }
  apply(el)
}

/** Title, description, canonical link and indexing rules for a legal page. */
function useLegalMeta(id: LegalDocumentId) {
  useEffect(() => {
    const doc = LEGAL_DOCUMENTS[id]
    const previousTitle = document.title
    document.title = `${doc.title} — Billket`
    setMeta('meta[name="description"]', () => Object.assign(document.createElement('meta'), { name: 'description' }), el => el.setAttribute('content', doc.description))
    setMeta('link[rel="canonical"]', () => Object.assign(document.createElement('link'), { rel: 'canonical' }), el => el.setAttribute('href', canonicalUrl(id)))
    // Drafts must not be indexed as if they were Billket's published policies.
    setMeta('meta[name="robots"]', () => Object.assign(document.createElement('meta'), { name: 'robots' }), el => el.setAttribute('content', isLegalPublished() ? 'index, follow' : 'noindex, follow'))
    return () => { document.title = previousTitle }
  }, [id])
}

export function LegalLinks({ current }: { current?: LegalDocumentId }) {
  return <nav className="legal-related" aria-label="Legal pages">
    {Object.values(LEGAL_DOCUMENTS).map(doc => doc.id === current
      ? <span key={doc.id} aria-current="page">{doc.title}</span>
      : <Link key={doc.id} to={doc.path}>{doc.title}</Link>)}
  </nav>
}

export function DraftNotice() {
  if (isLegalPublished()) return null
  const missing = missingOwnerFacts()
  return <div className="legal-draft" role="note">
    <b>Draft — not yet in force.</b> This text describes how Billket works today, but it has not been approved by Billket's owner or reviewed by a lawyer.
    {missing.length > 0 && <> Still to be supplied: {missing.join(', ')}.</>}
  </div>
}

export function LegalShell({ id, children }: { id: LegalDocumentId; children: ReactNode }) {
  useLegalMeta(id)
  return <div className="legal-page">
    <a className="legal-skip" href="#legal-main">Skip to content</a>
    <header className="legal-header">
      <div className="legal-container legal-header-inner">
        <Link to="/" className="legal-logo"><img src="/billket-logo.png" alt="" /><span>Bill<em>ket</em></span></Link>
        <LegalLinks current={id} />
      </div>
    </header>
    {children}
    <footer className="legal-footer">
      <div className="legal-container legal-footer-inner">
        <span>© {COPYRIGHT_YEAR} Billket</span>
        <LegalLinks current={id} />
        <Link to="/docs">Billket Docs</Link>
      </div>
    </footer>
  </div>
}

/** A long legal document: summary, dates, contents list and numbered sections. */
export function LegalDocument({ id, summary, sections }: { id: LegalDocumentId; summary: ReactNode; sections: LegalSection[] }) {
  const doc = LEGAL_DOCUMENTS[id]
  const toc = <ol>{sections.map((s, i) => <li key={s.id}><a href={`#${s.id}`}>{i + 1}. {s.title}</a></li>)}</ol>
  return <LegalShell id={id}>
    <main id="legal-main" className="legal-container legal-main" tabIndex={-1}>
      <div className="legal-intro">
        <p className="legal-kicker">Legal</p>
        <h1>{doc.title}</h1>
        <div className="legal-summary">{summary}</div>
        <dl className="legal-dates">
          <div><dt>Effective</dt><dd>{doc.effectiveDate ?? 'Not yet in force'}</dd></div>
          <div><dt>Last updated</dt><dd>{doc.lastUpdated}</dd></div>
          <div><dt>Version</dt><dd>{doc.version}</dd></div>
        </dl>
        <DraftNotice />
      </div>
      <div className="legal-layout">
        <aside className="legal-toc" aria-label="On this page">
          <p>On this page</p>
          {toc}
        </aside>
        <details className="legal-toc-mobile">
          <summary>On this page</summary>
          {toc}
        </details>
        <article className="legal-article">
          {sections.map((s, i) => <section key={s.id} id={s.id} aria-labelledby={`${s.id}-h`}>
            <h2 id={`${s.id}-h`}><span className="legal-num">{i + 1}.</span> {s.title}</h2>
            {s.body}
          </section>)}
          <section id="history" aria-labelledby="history-h">
            <h2 id="history-h">Change history</h2>
            <ul>{doc.history.map(h => <li key={h.version}><b>{h.date}</b> ({h.version}): {h.summary}</li>)}</ul>
          </section>
        </article>
      </div>
    </main>
  </LegalShell>
}
