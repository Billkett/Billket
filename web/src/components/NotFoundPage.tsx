import { useEffect } from 'react'
import { appLink, onAppAddress, websiteLink } from '../lib/sites'
import { StatusScreen } from './StatusScreen'

/** Tell search engines this address is not a real page (the server answers 200 for every app route). */
function useNoIndex(title: string) {
  useEffect(() => {
    document.title = title
    let tag = document.querySelector<HTMLMetaElement>('meta[name="robots"]')
    const previous = tag?.content
    if (!tag) { tag = document.createElement('meta'); tag.name = 'robots'; document.head.appendChild(tag) }
    tag.content = 'noindex, follow'
    return () => { if (previous === undefined) tag?.remove(); else if (tag) tag.content = previous }
  }, [title])
}

/** Full-screen "page not found", for the website and for signed-out visitors of the app. */
export function NotFoundPage({ path }: { path: string }) {
  useNoIndex('Page not found — Billket')
  const onApp = onAppAddress()
  return <StatusScreen
    art="not-found"
    eyebrow="Error 404"
    title="This page isn’t on the bill"
    homeHref={websiteLink('/')}
    actions={onApp
      ? <><a className="ss-btn" href="/login">Sign in to Billket</a><a className="ss-btn ss-btn-quiet" href={websiteLink('/')}>Go to billket.com</a></>
      : <><a className="ss-btn" href={websiteLink('/')}>Back to home</a><a className="ss-btn ss-btn-quiet" href={appLink('/login')}>Open the web app</a></>}
    footer={<nav className="ss-links" aria-label="Popular pages">
      <a href={websiteLink('/docs')}>Billket Docs<span>Guides for every screen</span></a>
      <a href={websiteLink('/docs/getting-started/quickstart')}>Quickstart<span>Your first bill in minutes</span></a>
      <a href={websiteLink('/docs/troubleshooting/connection-problems')}>Troubleshooting<span>Fix common problems</span></a>
      <a href={websiteLink('/#pricing')}>Plans &amp; pricing<span>Start free, upgrade later</span></a>
    </nav>}
  >
    <p>We looked everywhere, but <code>{path}</code> doesn’t exist. The link may be old or mistyped.</p>
  </StatusScreen>
}

/** "Page not found" inside the signed-in workspace, under the app's own header and menu. */
export function WorkspaceNotFound({ path, onHome }: { path: string; onHome: () => void }) {
  useNoIndex('Page not found — Billket')
  return <StatusScreen
    art="not-found"
    layout="embedded"
    eyebrow="Error 404"
    title="This page isn’t on the bill"
    actions={<><button type="button" className="ss-btn" onClick={onHome}>Go to the dashboard</button><button type="button" className="ss-btn ss-btn-quiet" onClick={() => history.back()}>Go back</button></>}
  >
    <p>There’s no screen at <code>{path}</code>. Use the menu, or press <b>Ctrl K</b> to jump to any page.</p>
  </StatusScreen>
}
