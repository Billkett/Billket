interface AttemptRecord {
  count: number;
  firstAttempt: number;
  blockedUntil?: number;
}

export class LoginRateLimiter {
  private attempts = new Map<string, AttemptRecord>();
  private readonly maxAttempts: number;
  private readonly windowMs: number;
  private readonly lockoutMs: number;

  constructor(options: { maxAttempts?: number; windowMs?: number; lockoutMs?: number } = {}) {
    this.maxAttempts = options.maxAttempts ?? 5; // Max 5 failed attempts
    this.windowMs = options.windowMs ?? 15 * 60 * 1000; // 15-minute window
    this.lockoutMs = options.lockoutMs ?? 15 * 60 * 1000; // 15-minute lockout
  }

  isBlocked(key: string): { blocked: boolean; remainingSeconds?: number } {
    const record = this.attempts.get(key);
    if (!record) return { blocked: false };

    const now = Date.now();
    if (record.blockedUntil && record.blockedUntil > now) {
      const remainingSeconds = Math.ceil((record.blockedUntil - now) / 1000);
      return { blocked: true, remainingSeconds };
    }

    if (now - record.firstAttempt > this.windowMs) {
      this.attempts.delete(key);
      return { blocked: false };
    }

    return { blocked: false };
  }

  recordFailure(key: string): { blocked: boolean; remainingAttempts: number; remainingSeconds?: number } {
    const now = Date.now();
    let record = this.attempts.get(key);

    if (!record || (now - record.firstAttempt > this.windowMs)) {
      record = { count: 1, firstAttempt: now };
      this.attempts.set(key, record);
      return { blocked: false, remainingAttempts: this.maxAttempts - 1 };
    }

    record.count += 1;
    if (record.count >= this.maxAttempts) {
      record.blockedUntil = now + this.lockoutMs;
      const remainingSeconds = Math.ceil(this.lockoutMs / 1000);
      return { blocked: true, remainingAttempts: 0, remainingSeconds };
    }

    return { blocked: false, remainingAttempts: this.maxAttempts - record.count };
  }

  recordSuccess(key: string): void {
    this.attempts.delete(key);
  }

  reset(): void {
    this.attempts.clear();
  }
}

export const adminLoginLimiter = new LoginRateLimiter();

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
export const userLoginLimiter = new LoginRateLimiter({ maxAttempts: 20 });
/** OTP SMS sends (each one costs SMS credit): 20 per hour per IP. */
export const otpSendLimiter = new LoginRateLimiter({
  maxAttempts: 20,
  windowMs: 60 * 60 * 1000,
  lockoutMs: 60 * 60 * 1000,
});
/** Wrong OTP entries: 20 per 15 min per IP, then 15 min lockout. */
export const otpVerifyLimiter = new LoginRateLimiter({ maxAttempts: 20 });
/** New account registrations: 20 per hour per IP. */
export const registerLimiter = new LoginRateLimiter({
  maxAttempts: 20,
  windowMs: 60 * 60 * 1000,
  lockoutMs: 60 * 60 * 1000,
});

/**
 * Wrong password / OTP for one account (phone number or email), from any
 * device or network: 3 wrong tries, then the account's login is locked for
 * 30 minutes. A correct login clears the count.
 */
export const accountLoginLimiter = new LoginRateLimiter({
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
