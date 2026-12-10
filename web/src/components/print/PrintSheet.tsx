import { Fragment, useEffect, useRef, useState, type CSSProperties, type ReactNode } from 'react'
import { createPortal } from 'react-dom'
import { QRCodeSVG } from 'qrcode.react'
import './PrintSheet.css'

type Line = string | null | undefined | false

export type SheetColumn = { key: string; label: string; align?: 'left' | 'right' | 'center'; width?: string }
export type SheetRow = { key: string; cells: Record<string, ReactNode> }
export type SheetTotal = { label: string; value: string; tone?: 'muted' | 'strong' | 'good' | 'due' }

/** Everything a printed business document shows. Each page fills in what it has. */
export type SheetDoc = {
  /** File name suggested when saving as PDF, e.g. "INV-0013 Aarav Retail". */
  fileName: string
  title: string
  copyLabel?: string
  number: string
  accent?: string
  look?: 'grid' | 'band' | 'minimal' | 'compact'
  page?: 'a4' | 'a5' | 'pos'
  /** Large diagonal word across the page, e.g. CANCELLED. */
  stamp?: string | null
  seller: { name: string; lines: Line[]; logo?: string | null; logoAt?: string }
  parties: { label: string; name: string; lines: Line[] }[]
  meta: [string, ReactNode][]
  columns: SheetColumn[]
  rows: SheetRow[]
  emptyText?: string
  totals: SheetTotal[]
  grand: { label: string; value: string }
  after?: SheetTotal[]
  words?: string | null
  pay?: { upi: string; qr?: string | null } | null
  notes?: string | null
  terms?: string | null
  declaration?: string | null
  hsn?: { head: string[]; rows: string[][]; foot?: string[] } | null
  signature?: { business: string; label: string; at?: string } | null
  einvoice?: { irn: string; ackNo?: string | null; ackDate?: string | null; qr?: string | null } | null
  extra?: { label: string; value: string }[]
  footer?: string | null
}

const clean = (lines: Line[]) => lines.filter((line): line is string => typeof line === 'string' && line.trim() !== '')

/** The document itself: the same markup is shown on screen and sent to the printer. */
export function DocumentSheet({ doc }: { doc: SheetDoc }) {
  const look = doc.look ?? 'grid'
  const style = { '--ps-accent': doc.accent || '#1E3A8A' } as CSSProperties
  const sellerLines = clean(doc.seller.lines)
  const showLogo = !!doc.seller.logo && doc.seller.logoAt !== 'hidden'
  return <article className={`ps-sheet ps-look-${look} ps-page-${doc.page ?? 'a4'}`} style={style}>
    {doc.stamp && <div className="ps-stamp" aria-hidden="true">{doc.stamp}</div>}
    <header className={`ps-head ps-logo-${doc.seller.logoAt ?? 'left'}`}>
      <div className="ps-seller">
        {showLogo && <img className="ps-logo" src={doc.seller.logo!} alt="" />}
        <div><h1>{doc.seller.name}</h1>{sellerLines.map(line => <p key={line}>{line}</p>)}</div>
      </div>
      <div className="ps-doc">
        <span className="ps-title">{doc.title}</span>
        {doc.copyLabel && <span className="ps-copy">{doc.copyLabel}</span>}
        <strong className="ps-number">{doc.number}</strong>
      </div>
    </header>

    <section className="ps-info">
      {doc.parties.map(party => <div className="ps-party" key={party.label}>
        <small>{party.label}</small><b>{party.name}</b>{clean(party.lines).map(line => <span key={line}>{line}</span>)}
      </div>)}
      <dl className="ps-meta">{doc.meta.map(([label, value]) => <div key={label}><dt>{label}</dt><dd>{value}</dd></div>)}</dl>
    </section>

    {doc.extra && doc.extra.length > 0 && <section className="ps-extra">{doc.extra.map(item => <div key={item.label}><small>{item.label}</small><span>{item.value}</span></div>)}</section>}

    <table className="ps-items">
      <thead><tr>{doc.columns.map(column => <th key={column.key} className={`ps-${column.align ?? 'left'}`} style={column.width ? { width: column.width } : undefined}>{column.label}</th>)}</tr></thead>
      <tbody>
        {doc.rows.length === 0 && <tr><td className="ps-empty" colSpan={doc.columns.length}>{doc.emptyText ?? 'No items'}</td></tr>}
        {doc.rows.map(row => <tr key={row.key}>{doc.columns.map(column => <td key={column.key} className={`ps-${column.align ?? 'left'}`}>{row.cells[column.key] ?? ''}</td>)}</tr>)}
      </tbody>
    </table>

    <section className="ps-summary">
      <div className="ps-summary-side">
        {doc.words && <div className="ps-block"><small>Amount in words</small><p className="ps-words">{doc.words}</p></div>}
        {doc.pay && <div className="ps-block ps-pay">
          {doc.pay.qr && <QRCodeSVG value={doc.pay.qr} size={78} marginSize={0} level="M" />}
          <div><small>Pay by UPI</small><b>{doc.pay.upi}</b>{doc.pay.qr && <span>Scan with any UPI app to pay</span>}</div>
        </div>}
        {doc.notes && <div className="ps-block"><small>Notes</small><p>{doc.notes}</p></div>}
      </div>
      <div className="ps-totals">
        {doc.totals.map(total => <div key={total.label} className={total.tone ? `ps-${total.tone}` : undefined}><span>{total.label}</span><b>{total.value}</b></div>)}
        <div className="ps-grand"><span>{doc.grand.label}</span><b>{doc.grand.value}</b></div>
        {doc.after?.map(total => <div key={total.label} className={total.tone ? `ps-${total.tone}` : undefined}><span>{total.label}</span><b>{total.value}</b></div>)}
      </div>
    </section>

    {doc.hsn && doc.hsn.rows.length > 0 && <table className="ps-hsn">
      <thead><tr>{doc.hsn.head.map((cell, index) => <th key={cell} className={index ? 'ps-right' : undefined}>{cell}</th>)}</tr></thead>
      <tbody>{doc.hsn.rows.map((row, r) => <tr key={r}>{row.map((cell, index) => <td key={index} className={index ? 'ps-right' : undefined}>{cell}</td>)}</tr>)}</tbody>
      {doc.hsn.foot && <tfoot><tr>{doc.hsn.foot.map((cell, index) => <td key={index} className={index ? 'ps-right' : undefined}>{cell}</td>)}</tr></tfoot>}
    </table>}

    {(doc.terms || doc.declaration || doc.signature) && <footer className={`ps-foot ps-sign-${doc.signature?.at ?? 'right'}`}>
      <div className="ps-legal">
        {doc.terms && <div className="ps-block"><small>Terms &amp; conditions</small><p>{doc.terms}</p></div>}
        {doc.declaration && <div className="ps-block"><small>Declaration</small><p>{doc.declaration}</p></div>}
      </div>
      {doc.signature && <div className="ps-sign"><small>For {doc.signature.business}</small><span className="ps-sign-space" /><b>{doc.signature.label}</b></div>}
    </footer>}

    {doc.einvoice && <section className="ps-irn">
      {doc.einvoice.qr && <QRCodeSVG value={doc.einvoice.qr} size={92} marginSize={0} level="L" />}
      <div><small>e-Invoice · IRN</small><code>{doc.einvoice.irn}</code>
        <span>{[doc.einvoice.ackNo && `Ack No. ${doc.einvoice.ackNo}`, doc.einvoice.ackDate && `Ack Date ${doc.einvoice.ackDate}`].filter(Boolean).map((part, index) => <Fragment key={index}>{index ? ' · ' : ''}{part}</Fragment>)}</span>
      </div>
    </section>}

    {doc.footer && <p className="ps-thanks">{doc.footer}</p>}
  </article>
}

/**
 * Shows the document as a sheet of paper on screen, and puts a copy on its own
 * layer that is the only thing the printer receives (no app page around it).
 */
export function PrintableSheet({ doc }: { doc: SheetDoc }) {
  // On narrow screens the page is drawn at full A4 width and shrunk to fit, like a PDF viewer,
  // so columns are never cut off.
  const box = useRef<HTMLDivElement>(null)
  const [fit, setFit] = useState<number | null>(null)
  const page = doc.look === 'compact' ? 302 : 794
  useEffect(() => {
    const node = box.current
    if (!node || typeof ResizeObserver === 'undefined') return
    const observer = new ResizeObserver(([entry]) => {
      const room = entry.contentRect.width
      setFit(room > 0 && room < page ? room / page : null)
    })
    observer.observe(node)
    return () => observer.disconnect()
  }, [page])
  return <>
    <div ref={box} className={`ps-preview ${fit ? 'ps-fit' : ''}`}>
      <div style={fit ? { width: page, zoom: fit } as CSSProperties : undefined}><DocumentSheet doc={doc} /></div>
    </div>
    {typeof document !== 'undefined' && createPortal(<div className="print-root"><DocumentSheet doc={doc} /></div>, document.body)}
  </>
}

/** Same as PrintableSheet, for documents that draw their own screen view (e.g. the e-way bill slip). */
export function PrintLayer({ children }: { children: ReactNode }) {
  return typeof document !== 'undefined' ? createPortal(<div className="print-root">{children}</div>, document.body) : null
}
