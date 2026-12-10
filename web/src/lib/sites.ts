/**
 * Billket runs on two addresses:
 *   - the public website (VITE_PUBLIC_SITE_URL, https://www.billket.com): home page, docs, legal pages;
 *   - the web app (VITE_APP_URL, https://app.billket.com): sign-in, dashboard and every business screen.
 * Each page belongs to one of them. Opening a page on the wrong address moves it to the right one
 * (same path, query and #section), so the dashboard is never shown on the website and the marketing
 * home page is never the app's start page.
 *
 * Only active when both addresses are set and the page is opened on one of them: on localhost and in
 * tests everything stays on one address, as before.
 */
export const PUBLIC_SITE_URL = clean(import.meta.env.VITE_PUBLIC_SITE_URL as string | undefined) || 'https://www.billket.com'
export const APP_URL = clean(import.meta.env.VITE_APP_URL as string | undefined)

function clean(value: string | undefined) {
  return (value ?? '').trim().replace(/\/+$/, '')
}

/** Paths shown only on the public website. */
function isWebsitePath(path: string) {
  return path === '/' || path === '/home' || path === '/privacy' || path === '/terms' ||
    path === '/docs' || path.startsWith('/docs/')
}

/** Pages of the web app (sign-in and every workspace screen, including deeper paths like /sales/123). */
const APP_SECTIONS = ['/login', '/sales', '/parties', '/inventory', '/banking', '/payments', '/purchases', '/quotations',
  '/orders', '/delivery', '/returns', '/reports', '/staff', '/subscription', '/settings', '/activity', '/import', '/compliance']

export function isAppPath(path: string) {
  const clean = path.replace(/\/+$/, '') || '/'
  return APP_SECTIONS.some(section => clean === section || clean.startsWith(`${section}/`))
}

/** Paths that work on both addresses (deleting an account may use the app's sign-in). */
function isSharedPath(path: string) {
  return path === '/account-deletion' || path === '/robots.txt' || path === '/sitemap.xml'
}

export interface Sites { site: string; app: string }

/** Where this URL should be opened instead, or null when it is already on the right address. */
export function siteRedirect(href: string, sites: Sites = { site: PUBLIC_SITE_URL, app: APP_URL }): string | null {
  if (!sites.site || !sites.app) return null
  let url: URL, site: URL, app: URL
  try { url = new URL(href); site = new URL(sites.site); app = new URL(sites.app) } catch { return null }
  if (site.host === app.host) return null
  const path = url.pathname.replace(/\/+$/, '') || '/'
  const rest = `${url.pathname}${url.search}${url.hash}`
  if (url.host === site.host) {
    // App pages move to the app. Anything else unknown stays here and shows the website's "page not found".
    return isAppPath(path) ? `${app.origin}${rest}` : null
  }
  if (url.host === app.host) {
    if (path === '/' || isSharedPath(path) || !isWebsitePath(path)) return null
    return `${site.origin}${path === '/home' ? '/' : rest}`
  }
  return null
}

/** True on the app address when the website and the app are split (the app's "/" is the dashboard). */
export function onAppAddress(href = window.location.href, sites: Sites = { site: PUBLIC_SITE_URL, app: APP_URL }) {
  if (!sites.site || !sites.app) return false
  try {
    const app = new URL(sites.app)
    return new URL(href).host === app.host && new URL(sites.site).host !== app.host
  } catch { return false }
}

/** True on the website address when the website and the app are split: no workspace screen is ever shown here. */
export function onSiteAddress(href = window.location.href, sites: Sites = { site: PUBLIC_SITE_URL, app: APP_URL }) {
  if (!sites.site || !sites.app) return false
  try {
    const site = new URL(sites.site)
    return new URL(href).host === site.host && new URL(sites.app).host !== site.host
  } catch { return false }
}

/**
 * Link into the web app from the public website: an absolute app.billket.com address when the
 * addresses are split, otherwise the plain path (localhost, tests).
 */
export function appLink(path: string, sites: Sites = { site: PUBLIC_SITE_URL, app: APP_URL }) {
  return sites.app && sites.site && new URL(sites.app).host !== new URL(sites.site).host ? `${sites.app}${path}` : path
}

/** Link to the public website from the web app (absolute when the addresses are split). */
export function websiteLink(path: string, sites: Sites = { site: PUBLIC_SITE_URL, app: APP_URL }) {
  return sites.app && sites.site && new URL(sites.app).host !== new URL(sites.site).host ? `${sites.site}${path}` : path
}
