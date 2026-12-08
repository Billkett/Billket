import type { FastifyServerOptions } from 'fastify';

/**
 * Structured JSON logs (one line per event) for production, shipped to
 * CloudWatch by the Docker log driver. Secrets never reach the logs:
 * authorization headers, cookies, passwords, PINs, OTPs, tokens, API keys and
 * payment signatures are replaced with "[hidden]", and query strings are
 * dropped from logged URLs.
 */
export const REDACT_PATHS = [
  'req.headers.authorization',
  'req.headers.cookie',
  'req.headers["x-api-key"]',
  'res.headers["set-cookie"]',
  ...[
    'password', 'newPassword', 'oldPassword', 'currentPassword', 'passwordHash',
    'pin', 'pinHash', 'otp', 'code', 'token', 'accessToken', 'refreshToken', 'idToken',
    'apiKey', 'secret', 'clientSecret', 'gstPassword', 'nicPassword', 'ewbPassword',
    'signature', 'razorpay_signature', 'authorization',
  ].flatMap((k) => [k, `*.${k}`, `*.*.${k}`]),
];

export function stripQuery(url: string | undefined): string {
  return (url ?? '').split('?')[0];
}

export function loggerOptions(nodeEnv: string): FastifyServerOptions['logger'] {
  if (nodeEnv === 'test') return false;
  return {
    level: process.env.LOG_LEVEL ?? 'info',
    redact: { paths: REDACT_PATHS, censor: '[hidden]' },
    base: { service: 'billket-api' },
    timestamp: () => `,"time":"${new Date().toISOString()}"`,
    formatters: { level: (label: string) => ({ level: label }) },
    serializers: {
      req(req: any) {
        return {
          id: req.id,
          method: req.method,
          url: stripQuery(req.url),
          ip: req.headers?.['x-real-ip'] ?? req.ip,
          appVersion: req.headers?.['x-app-version'],
        };
      },
      res(res: any) {
        return { statusCode: res.statusCode };
      },
    },
  };
}
