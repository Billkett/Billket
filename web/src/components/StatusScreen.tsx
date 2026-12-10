import type { ReactNode } from 'react'
import { StatusArt, type StatusArtKind } from './StatusArt'
import './StatusScreen.css'

const YEAR = new Date().getFullYear()

type Layout =
  /** Covers the whole window with Billket's logo on top: website 404, app crash. */
  | 'page'
  /** Fills the workspace's content area, under the app's own header and menu. */
  | 'embedded'
  /** Compact, for a dialog card (connection lost). */
  | 'card'

interface Props {
  art: StatusArtKind
  /** Small label above the title, e.g. "Error 404". */
  eyebrow?: string
  title: string
  children: ReactNode
  actions?: ReactNode
  /** Extra content under the actions (suggested links, notes). */
  footer?: ReactNode
  layout?: Layout
  /** Where the logo goes on a full page (website home, or the app). */
  homeHref?: string
  titleId?: string
  descriptionId?: string
}

/** One design for every "something's not right" screen: an animated illustration, a clear title, what to do next. */
export function StatusScreen({ art, eyebrow, title, children, actions, footer, layout = 'page', homeHref = '/', titleId, descriptionId }: Props) {
  const body = <div className="ss-body">
    <div className="ss-art"><StatusArt kind={art} /></div>
    {eyebrow && <p className="ss-eyebrow">{eyebrow}</p>}
    {layout === 'card' ? <h2 id={titleId} className="ss-title">{title}</h2> : <h1 id={titleId} className="ss-title">{title}</h1>}
    <div id={descriptionId} className="ss-text">{children}</div>
    {actions && <div className="ss-actions">{actions}</div>}
    {footer && <div className="ss-footer">{footer}</div>}
  </div>
  if (layout !== 'page') return <section className={`ss ss-${layout}`}>{body}</section>
  return <div className="ss ss-page">
    <header className="ss-top"><a className="ss-logo" href={homeHref}><img src="/billket-logo.png" alt="" width="30" height="30" /><span>Billket</span></a></header>
    <main className="ss-main" id="main">{body}</main>
    <p className="ss-copy">© {YEAR} Billket · GST billing for Indian businesses</p>
  </div>
}
