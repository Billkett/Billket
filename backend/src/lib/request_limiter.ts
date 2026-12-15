/**
 * General request limits for the whole API (on top of the login/OTP limits in
 * rate_limiter.ts). Counted per client IP and per signed-in user over a
 * 1-minute window. Over the limit the API answers 429 with Retry-After, and
 * the app waits that long before trying again.
 *
 * The IP limit is generous because many Indian mobile users share one carrier
 * IP (CGNAT); the per-user limit is the tighter one.
 */
export class RequestRateLimiter {
  private hits = new Map<string, { count: number; windowStart: number }>();
  private lastSweep = Date.now();

  constructor(
    public limit: number,
    readonly windowMs = 60_000,
  ) {}

  /** Counts one request. Returns seconds to wait when over the limit, else 0. */
  hit(key: string, now = Date.now()): number {
    this.sweep(now);
    let rec = this.hits.get(key);
    if (!rec || now - rec.windowStart >= this.windowMs) {
      rec = { count: 0, windowStart: now };
      this.hits.set(key, rec);
    }
    rec.count += 1;
    if (rec.count <= this.limit) return 0;
    return Math.max(1, Math.ceil((rec.windowStart + this.windowMs - now) / 1000));
  }

  reset(): void {
    this.hits.clear();
  }

  private sweep(now: number): void {
    if (now - this.lastSweep < this.windowMs) return;
    this.lastSweep = now;
    for (const [k, v] of this.hits) {
      if (now - v.windowStart >= this.windowMs) this.hits.delete(k);
    }
  }
}

function envInt(name: string, fallback: number): number {
  const v = Number(process.env[name]);
  return Number.isFinite(v) && v > 0 ? Math.floor(v) : fallback;
}

/** Requests per minute from one IP (all users behind it together). */
// Test runs make many requests from one user, so they start unlimited; the
// limiter's own tests lower the limit explicitly.
const testing = process.env.NODE_ENV === 'test';
export const ipRequestLimiter = new RequestRateLimiter(envInt('RATE_LIMIT_IP_PER_MIN', testing ? 1_000_000 : 600));
/** Requests per minute from one signed-in user or staff member. */
/** Requests per minute from one signed-in phone (one sign-in session of a user or staff member). */
export const userRequestLimiter = new RequestRateLimiter(envInt('RATE_LIMIT_USER_PER_MIN', testing ? 1_000_000 : 240));
/** Requests per minute from all phones of one account together (Gold/Platinum shops run several counters on one login). */
export const accountRequestLimiter = new RequestRateLimiter(envInt('RATE_LIMIT_ACCOUNT_PER_MIN', testing ? 1_000_000 : 1200));

/** Browser origins allowed to call the API. Mobile apps send no Origin. */
export const allowedOrigins = new Set(
  (process.env.CORS_ORIGINS ??
    'https://api.billket.com,https://billket.com,https://www.billket.com,https://app.billket.com')
    .split(',')
    .map((s) => s.trim().replace(/\/+$/, ''))
    .filter(Boolean),
);

export function isAllowedOrigin(origin: string | undefined): boolean {
  if (!origin) return true; // not a browser (the Android app, curl, Razorpay)
  return allowedOrigins.has(origin.replace(/\/+$/, ''));
}
