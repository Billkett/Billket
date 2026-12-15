import { prisma } from '../services/db.js';

/**
 * Login / OTP / registration limits, stored in the database (table
 * RateLimitBucket) so that every API server sees the same counts and a
 * restart or deploy never lifts a lockout.
 *
 * Each step is a single atomic SQL statement, so two servers counting the
 * same key at the same moment never lose a count.
 */
export class LoginRateLimiter {
  private readonly name: string;
  private readonly maxAttempts: number;
  private readonly windowMs: number;
  private readonly lockoutMs: number;

  constructor(options: { name: string; maxAttempts?: number; windowMs?: number; lockoutMs?: number }) {
    // Each test file runs in its own process; give it its own counters so one
    // file's sign-ups don't count against the next (production uses the name as is).
    this.name = process.env.NODE_ENV === 'test' && !options.name.includes('test') ? `${options.name}#${process.pid}` : options.name;
    this.maxAttempts = options.maxAttempts ?? 5; // Max 5 failed attempts
    this.windowMs = options.windowMs ?? 15 * 60 * 1000; // 15-minute window
    this.lockoutMs = options.lockoutMs ?? 15 * 60 * 1000; // 15-minute lockout
  }

  private k(key: string): string {
    return `${this.name}:${key}`;
  }

  async isBlocked(key: string): Promise<{ blocked: boolean; remainingSeconds?: number }> {
    const row = await prisma.rateLimitBucket.findUnique({ where: { key: this.k(key) } });
    const now = Date.now();
    const until = row?.blockedUntil?.getTime();
    if (until && until > now) return { blocked: true, remainingSeconds: Math.ceil((until - now) / 1000) };
    return { blocked: false };
  }

  async recordFailure(key: string): Promise<{ blocked: boolean; remainingAttempts: number; remainingSeconds?: number }> {
    const k = this.k(key);
    const now = Date.now();
    const nowDate = new Date(now);
    // 1. A finished window (and no running lockout) starts again from zero.
    await prisma.rateLimitBucket.updateMany({
      where: {
        key: k,
        firstAttempt: { lt: new Date(now - this.windowMs) },
        OR: [{ blockedUntil: null }, { blockedUntil: { lte: nowDate } }],
      },
      data: { count: 0, firstAttempt: nowDate, blockedUntil: null },
    });
    // 2. Count this failure (atomic increment, safe across servers).
    const row = await prisma.rateLimitBucket.upsert({
      where: { key: k },
      create: { key: k, count: 1, firstAttempt: nowDate },
      update: { count: { increment: 1 } },
    });
    if (row.count < this.maxAttempts) {
      return { blocked: false, remainingAttempts: this.maxAttempts - row.count };
    }
    // 3. Limit reached: lock, unless a lockout is already running.
    const until = new Date(now + this.lockoutMs);
    await prisma.rateLimitBucket.updateMany({
      where: { key: k, OR: [{ blockedUntil: null }, { blockedUntil: { lte: nowDate } }] },
      data: { blockedUntil: until },
    });
    const fresh = await prisma.rateLimitBucket.findUnique({ where: { key: k } });
    const end = fresh?.blockedUntil?.getTime() ?? until.getTime();
    return { blocked: true, remainingAttempts: 0, remainingSeconds: Math.max(1, Math.ceil((end - now) / 1000)) };
  }

  async recordSuccess(key: string): Promise<void> {
    await prisma.rateLimitBucket.deleteMany({ where: { key: this.k(key) } });
  }

  /** Clears this limiter's counts (tests and admin only). */
  async reset(): Promise<void> {
    await prisma.rateLimitBucket.deleteMany({ where: { key: { startsWith: `${this.name}:` } } });
  }
}

/**
 * Forgets finished counts so the table stays small. Only rows whose window
 * ended over a day ago and that are not locked are removed; these are
 * counters, never customer data.
 */
export async function pruneRateLimits(now = Date.now()): Promise<number> {
  const res = await prisma.rateLimitBucket.deleteMany({
    where: {
      firstAttempt: { lt: new Date(now - 24 * 60 * 60 * 1000) },
      OR: [{ blockedUntil: null }, { blockedUntil: { lt: new Date(now) } }],
    },
  });
  return res.count;
}

if (process.env.NODE_ENV !== 'test') {
  setInterval(() => { pruneRateLimits().catch(() => undefined); }, 10 * 60 * 1000).unref();
}

export const adminLoginLimiter = new LoginRateLimiter({ name: 'admin-login' });

/**
 * Real client address for rate limiting.
 *
 * The API port is bound to 127.0.0.1 and only nginx can reach it. nginx sets
 * X-Real-IP to the TCP peer address ($remote_addr), which a client cannot
 * forge. X-Forwarded-For is NOT used: nginx appends to whatever the client
 * sent, so its first entry is attacker-controlled.
 */
export function clientIp(request: { headers: Record<string, unknown>; socket?: { remoteAddress?: string } }): string {
  const realIp = request.headers['x-real-ip'];
  if (typeof realIp === 'string' && realIp.trim()) return realIp.trim();
  return request.socket?.remoteAddress || 'unknown';
}

// Limits are per client IP and generous on purpose: many Indian mobile users
// share one carrier IP (CGNAT), so only clearly abusive volumes are blocked.
/** Failed email/password logins: 20 per 15 min, then 15 min lockout. */
export const userLoginLimiter = new LoginRateLimiter({ name: 'user-login', maxAttempts: 20 });
/** OTP SMS sends (each one costs SMS credit): 20 per hour per IP. */
export const otpSendLimiter = new LoginRateLimiter({ name: 'otp-send',
  maxAttempts: 20,
  windowMs: 60 * 60 * 1000,
  lockoutMs: 60 * 60 * 1000,
});
/** Wrong OTP entries: 20 per 15 min per IP, then 15 min lockout. */
export const otpVerifyLimiter = new LoginRateLimiter({ name: 'otp-verify', maxAttempts: 20 });
/** New account registrations: 20 per hour per IP. */
export const registerLimiter = new LoginRateLimiter({ name: 'register',
  maxAttempts: 20,
  windowMs: 60 * 60 * 1000,
  lockoutMs: 60 * 60 * 1000,
});

/**
 * Wrong password / OTP for one account (phone number or email), from any
 * device or network: 3 wrong tries, then the account's login is locked for
 * 30 minutes. A correct login clears the count.
 */
export const accountLoginLimiter = new LoginRateLimiter({ name: 'account',
  maxAttempts: 3,
  windowMs: 30 * 60 * 1000,
  lockoutMs: 30 * 60 * 1000,
});

/** Stable key for an account: last 10 digits of a phone, or the lower-case email. */
export function accountKey(raw: string | undefined | null): string {
  const value = String(raw ?? '').trim();
  if (value.includes('@')) return `email:${value.toLowerCase()}`;
  const digits = value.replace(/\D/g, '');
  return `phone:${digits.length > 10 ? digits.slice(-10) : digits}`;
}

/**
 * The owner's superuser number (999999999) and the Google Play reviewer
 * account (9999999999) are never locked: a typo must not block the owner or
 * the Play review.
 */
export function isLockExempt(raw: string | undefined | null): boolean {
  const digits = String(raw ?? '').replace(/\D/g, '');
  return digits === '999999999' || digits.slice(-10) === '9999999999';
}
