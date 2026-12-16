/**
 * Hidden admin address. With ADMIN_API_PREFIX=ops/76299 the admin API answers only at /api/v1/ops/76299/...;
 * the usual /api/v1/admin/... (and the old /admin page) then answer 404. Hiding the address is only one layer:
 * sign-in, the admin role check on every call, an optional IP allow-list and rate limits protect it.
 * Unset, nothing changes, so the old panel keeps working until the new one is live.
 */
export function normalizeAdminPrefix(raw: string | undefined | null): string {
  const value = String(raw ?? '').trim().replace(/^\/+|\/+$/g, '');
  return /^[A-Za-z0-9_-]+(\/[A-Za-z0-9_-]+)*$/.test(value) && value.toLowerCase() !== 'admin' ? value : '';
}

export const NOT_FOUND_PATH = '/__not_found__';

/** The URL the router should see, and whether the request came through the hidden admin address. */
export function rewriteAdminUrl(url: string, prefix: string): { url: string; viaHidden: boolean } {
  if (!prefix) return { url, viaHidden: false };
  const q = url.indexOf('?');
  const path = q === -1 ? url : url.slice(0, q);
  const query = q === -1 ? '' : url.slice(q);
  const hidden = `/api/v1/${prefix}`;
  if (path === hidden || path.startsWith(`${hidden}/`)) return { url: `/api/v1/admin${path.slice(hidden.length)}${query}`, viaHidden: true };
  if (path === '/api/v1/admin' || path.startsWith('/api/v1/admin/') || path === '/admin' || path.startsWith('/admin/')) {
    return { url: `${NOT_FOUND_PATH}${query}`, viaHidden: false };
  }
  return { url, viaHidden: false };
}

export function parseAllowedIps(raw: string | undefined | null): Set<string> {
  return new Set(String(raw ?? '').split(',').map((v) => v.trim()).filter(Boolean));
}
