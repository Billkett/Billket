import * as Sentry from '@sentry/node';
import type { FastifyInstance, FastifyRequest } from 'fastify';

/**
 * Error monitoring: reports server crashes and 5xx errors to Sentry, which emails the team.
 * Off unless SENTRY_DSN is set, so local runs and tests send nothing.
 *
 * Privacy: no request bodies, headers, cookies, query strings or IP addresses are sent — only the
 * error, its stack, the route pattern (e.g. /api/v1/invoices/:id) and the business id.
 */
const dsn = process.env.SENTRY_DSN?.trim();
export const monitoringEnabled = Boolean(dsn) && process.env.NODE_ENV !== 'test';

const SECRET_KEYS = /pass|otp|pin|token|secret|authorization|cookie|key/i;

function scrub(value: unknown, depth = 0): unknown {
  if (depth > 4 || value === null || typeof value !== 'object') return value;
  if (Array.isArray(value)) return value.map((item) => scrub(item, depth + 1));
  const out: Record<string, unknown> = {};
  for (const [key, item] of Object.entries(value as Record<string, unknown>)) {
    out[key] = SECRET_KEYS.test(key) ? '[hidden]' : scrub(item, depth + 1);
  }
  return out;
}

// Share of requests timed for the performance view: 10% unless SENTRY_TRACES_SAMPLE_RATE (0 to 1) says otherwise.
const configuredRate = process.env.SENTRY_TRACES_SAMPLE_RATE?.trim();
const tracesSampleRate = configuredRate && Number.isFinite(Number(configuredRate)) ? Math.min(1, Math.max(0, Number(configuredRate))) : 0.1;

if (monitoringEnabled) {
  Sentry.init({
    dsn,
    environment: process.env.SENTRY_ENVIRONMENT || process.env.NODE_ENV || 'production',
    release: process.env.APP_VERSION || undefined,
    sendDefaultPii: false,
    tracesSampleRate,
    beforeSend(event) {
      if (event.request) {
        delete event.request.data;
        delete event.request.headers;
        delete event.request.cookies;
        delete event.request.query_string;
      }
      if (event.user) event.user = { id: event.user.id };
      if (event.extra) event.extra = scrub(event.extra) as typeof event.extra;
      return event;
    },
  });
}

function routeOf(request: FastifyRequest) {
  return request.routeOptions?.url ?? request.url.split('?')[0];
}

/** Report 5xx errors and crashes from every route. 4xx (bad input, no permission) are not errors. */
export function registerMonitoring(app: FastifyInstance) {
  if (!monitoringEnabled) return;
  app.addHook('onError', async (request, reply, error) => {
    const status = (error as { statusCode?: number }).statusCode ?? reply.statusCode;
    if (status && status < 500) return;
    Sentry.withScope((scope) => {
      scope.setTag('route', routeOf(request));
      scope.setTag('method', request.method);
      const user = (request as unknown as { user?: { businessId?: string; isStaff?: boolean } }).user;
      if (user?.businessId) scope.setTag('business', user.businessId);
      if (user?.isStaff) scope.setTag('staff', 'yes');
      scope.setTag('platform', String(request.headers['x-client-platform'] ?? 'unknown'));
      Sentry.captureException(error);
    });
  });
}

/** Flush queued reports before the process exits (called from the shutdown handler). */
export async function flushMonitoring() {
  if (monitoringEnabled) await Sentry.flush(2000).catch(() => undefined);
}
