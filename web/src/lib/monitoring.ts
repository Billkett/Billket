import * as Sentry from '@sentry/react'

/**
 * Error monitoring for the web app: crashes and unexpected errors go to Sentry, which emails the team.
 * Off unless VITE_SENTRY_DSN is set at build time, so local runs and tests send nothing.
 *
 * Privacy: no screen recordings, no request bodies, no cookies, no IP address. Text that looks like
 * a phone number, email, GSTIN or PAN is masked before sending; only the user's account id is kept.
 */
const dsn = (import.meta.env.VITE_SENTRY_DSN as string | undefined)?.trim()
export const monitoringEnabled = Boolean(dsn) && import.meta.env.MODE !== 'test'

const PATTERNS: [RegExp, string][] = [
  [/[\w.+-]+@[\w-]+\.[\w.-]+/g, '[email]'],
  [/\b\d{2}[A-Z]{5}\d{4}[A-Z][1-9A-Z]Z[0-9A-Z]\b/g, '[gstin]'],
  [/\b[A-Z]{5}\d{4}[A-Z]\b/g, '[pan]'],
  [/(?:\+?91[\s-]?)?\b[6-9]\d{9}\b/g, '[phone]'],
]
export function maskText(text: string) { return PATTERNS.reduce((out, [pattern, label]) => out.replace(pattern, label), text) }

export function initMonitoring() {
  if (!monitoringEnabled) return
  Sentry.init({
    dsn,
    environment: (import.meta.env.VITE_SENTRY_ENVIRONMENT as string | undefined) || import.meta.env.MODE,
    release: (import.meta.env.VITE_APP_VERSION as string | undefined) || undefined,
    sendDefaultPii: false,
    tracesSampleRate: 0,
    // Browser extensions and ad blockers throw errors that are not ours.
    denyUrls: [/extensions\//i, /^chrome:\/\//i, /^moz-extension:\/\//i, /^safari-extension:\/\//i],
    ignoreErrors: ['ResizeObserver loop limit exceeded', 'ResizeObserver loop completed with undelivered notifications', 'AbortError'],
    beforeSend(event) {
      if (event.request) { delete event.request.data; delete event.request.cookies; delete event.request.headers; if (event.request.url) event.request.url = event.request.url.split('?')[0] }
      if (event.user) event.user = { id: event.user.id }
      for (const exception of event.exception?.values ?? []) if (exception.value) exception.value = maskText(exception.value)
      if (event.message) event.message = maskText(event.message)
      return event
    },
    beforeBreadcrumb(crumb) {
      // Clicks record the button text, which can be a customer's name; keep only the element type.
      if (crumb.category === 'ui.click' || crumb.category === 'ui.input') return { ...crumb, message: crumb.message?.replace(/\s*>\s*[^>]*$/, '') }
      if (crumb.message) crumb.message = maskText(crumb.message)
      if (crumb.data?.url && typeof crumb.data.url === 'string') crumb.data.url = crumb.data.url.split('?')[0]
      return crumb
    },
  })
}

/** Tag reports with the signed-in account and business, by id only. */
export function setMonitoringUser(userId?: string, businessId?: string) {
  if (!monitoringEnabled) return
  Sentry.setUser(userId ? { id: userId } : null)
  Sentry.setTag('business', businessId ?? 'none')
}

export function reportError(error: unknown, context?: Record<string, string>) {
  if (!monitoringEnabled) return
  Sentry.withScope(scope => { if (context) scope.setTags(context); Sentry.captureException(error) })
}
