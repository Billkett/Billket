import { useEffect, useMemo, useRef, useState } from 'react'
import { useNavigate } from 'react-router-dom'
import { CornerDownLeft, FileText, Search, X } from 'lucide-react'
import { CATEGORIES } from './config.js'
import { highlight, searchDocs, type IndexEntry } from './search'
import { loadSearchIndex } from './docsData'

const SUGGESTIONS = ['Make a GST bill', 'Cancel a bill', 'Add staff', 'Low stock', 'GSTR-1', 'OTP not received']

export function SearchDialog({ initialQuery, onClose }: { initialQuery: string; onClose: () => void }) {
  const [query, setQuery] = useState(initialQuery)
  const [index, setIndex] = useState<IndexEntry[] | null>(null)
  const [failed, setFailed] = useState(false)
  const [active, setActive] = useState(0)
  const input = useRef<HTMLInputElement>(null)
  const list = useRef<HTMLUListElement>(null)
  const navigate = useNavigate()

  useEffect(() => {
    input.current?.focus()
    loadSearchIndex().then(setIndex, () => setFailed(true))
    document.body.style.overflow = 'hidden'
    return () => { document.body.style.overflow = '' }
  }, [])

  const results = useMemo(() => (index && query.trim() ? searchDocs(index, query) : []), [index, query])
  useEffect(() => { list.current?.querySelector('[aria-selected="true"]')?.scrollIntoView({ block: 'nearest' }) }, [active])

  const go = (i: number) => {
    const r = results[i]
    if (!r) return
    onClose()
    navigate(r.anchor ? `${r.route}#${r.anchor}` : r.route)
  }
  const onKeyDown = (event: React.KeyboardEvent) => {
    if (event.key === 'Escape') { event.preventDefault(); onClose() }
    else if (event.key === 'ArrowDown') { event.preventDefault(); setActive(a => Math.min(a + 1, results.length - 1)) }
    else if (event.key === 'ArrowUp') { event.preventDefault(); setActive(a => Math.max(a - 1, 0)) }
    else if (event.key === 'Enter') { event.preventDefault(); go(active) }
    else if (event.key === 'Tab') event.preventDefault() // focus stays in the search box; arrows move through results
  }
  const categoryTitle = (id: string) => CATEGORIES.find(c => c.id === id)?.title ?? 'Billket Docs'
  const status = failed ? 'Search could not load. Check your connection and try again.'
    : !index ? 'Loading search…'
    : !query.trim() ? ''
    : results.length ? `${results.length} result${results.length === 1 ? '' : 's'}` : `No results for “${query.trim()}”`

  return <div className="docs-search-backdrop" onMouseDown={event => { if (event.target === event.currentTarget) onClose() }}>
    <div className="docs-search" role="dialog" aria-modal="true" aria-label="Search Billket Docs" onKeyDown={onKeyDown}>
      <div className="docs-search-bar">
        <Search size={18} aria-hidden="true" />
        <input ref={input} type="search" role="combobox" aria-expanded={results.length > 0} aria-controls="docs-search-results" aria-autocomplete="list"
          aria-activedescendant={results.length ? `docs-result-${active}` : undefined} aria-label="Search the docs" placeholder="Search Billket Docs"
          value={query} onChange={event => { setQuery(event.target.value); setActive(0) }} autoComplete="off" spellCheck={false} />
        <button type="button" className="docs-icon-button" onClick={onClose} aria-label="Close search"><X size={18} /></button>
      </div>
      <p className="docs-visually-hidden" role="status" aria-live="polite">{status}</p>
      {results.length > 0 ? <ul id="docs-search-results" ref={list} role="listbox" aria-label="Search results" className="docs-search-results">
        {results.map((r, i) => <li key={r.route} id={`docs-result-${i}`} role="option" aria-selected={i === active} onMouseMove={() => setActive(i)} onClick={() => go(i)}>
          <FileText size={16} aria-hidden="true" />
          <div>
            <span className="docs-result-path">{categoryTitle(r.category)}{r.heading ? ` › ${r.heading}` : ''}</span>
            <strong>{highlight(r.title, query).map((p, k) => p.hit ? <mark key={k}>{p.text}</mark> : <span key={k}>{p.text}</span>)}</strong>
            <span className="docs-result-snippet">{highlight(r.snippet, query).map((p, k) => p.hit ? <mark key={k}>{p.text}</mark> : <span key={k}>{p.text}</span>)}</span>
          </div>
          {i === active && <CornerDownLeft size={14} aria-hidden="true" className="docs-result-enter" />}
        </li>)}
      </ul> : <div className="docs-search-empty">
        {failed ? <p>{status}</p>
          : query.trim() && index ? <><p>No results for “{query.trim()}”.</p><p>Try another word, for example “bill” instead of “receipt”, or browse the topics on the docs home.</p></>
          : <><p className="docs-search-hint">Popular searches</p><div className="docs-search-chips">{SUGGESTIONS.map(s => <button type="button" key={s} onClick={() => { setQuery(s); setActive(0) }}>{s}</button>)}</div></>}
      </div>}
      <div className="docs-search-foot" aria-hidden="true"><span><kbd>↑</kbd><kbd>↓</kbd> move</span><span><kbd>Enter</kbd> open</span><span><kbd>Esc</kbd> close</span></div>
    </div>
  </div>
}
