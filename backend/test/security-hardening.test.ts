import test from 'node:test';
import assert from 'node:assert/strict';
import { app } from '../src/server.js';
import { config } from '../src/config.js';
import { prisma } from '../src/services/db.js';
import { TwoFactorService } from '../src/services/twoFactorService.js';
import {
  otpSendLimiter,
  otpVerifyLimiter,
  registerLimiter,
  userLoginLimiter,
  adminLoginLimiter,
  accountLoginLimiter,
} from '../src/lib/rate_limiter.js';

async function resetLimiters() {
  for (const l of [otpSendLimiter, otpVerifyLimiter, registerLimiter, userLoginLimiter, adminLoginLimiter, accountLoginLimiter]) {
    await l.reset();
  }
}

test('Security hardening: rate limits and OTP brute-force protection', async (t) => {
  const email = `sec-${Date.now()}@example.com`;

  await t.test('setup user', async () => {
    await resetLimiters();
    const res = await app.inject({
      method: 'POST',
      url: '/api/v1/auth/register',
      headers: { 'x-real-ip': '10.0.0.1' },
      payload: { name: 'Sec Owner', email, password: 'correct-password-1', businessName: 'Sec Biz' },
    });
    assert.equal(res.statusCode, 201);
  });

  await t.test('password login locks an IP after 20 failures; a forged X-Forwarded-For does not bypass it', async () => {
    await resetLimiters();
    // Different accounts each time, so the 3-try account lock does not
    // trigger first: this checks the per-IP limit.
    for (let i = 0; i < 19; i++) {
      const res = await app.inject({
        method: 'POST',
        url: '/api/v1/auth/login',
        headers: { 'x-real-ip': '10.0.0.2', 'x-forwarded-for': `203.0.113.${i}` },
        payload: { email: i === 0 ? email : `nobody-${i}-${email}`, password: 'wrong-password' },
      });
      assert.equal(res.statusCode, 401);
    }
    const locked = await app.inject({
      method: 'POST',
      url: '/api/v1/auth/login',
      headers: { 'x-real-ip': '10.0.0.2', 'x-forwarded-for': '198.51.100.7' },
      payload: { email, password: 'wrong-password' },
    });
    assert.equal(locked.statusCode, 429);
    assert.ok(locked.headers['retry-after']);

    // Even the right password is refused from the locked IP during lockout.
    const stillLocked = await app.inject({
      method: 'POST',
      url: '/api/v1/auth/login',
      headers: { 'x-real-ip': '10.0.0.2' },
      payload: { email, password: 'correct-password-1' },
    });
    assert.equal(stillLocked.statusCode, 429);

    // Another client is unaffected.
    const other = await app.inject({
      method: 'POST',
      url: '/api/v1/auth/login',
      headers: { 'x-real-ip': '10.0.0.3' },
      payload: { email, password: 'correct-password-1' },
    });
    assert.equal(other.statusCode, 200);
  });

  await t.test('3 wrong passwords lock that account for 30 minutes, from any IP', async () => {
    await resetLimiters();
    for (let i = 0; i < 2; i++) {
      const res = await app.inject({
        method: 'POST', url: '/api/v1/auth/login', headers: { 'x-real-ip': `10.1.0.${i}` },
        payload: { email, password: 'wrong-password' },
      });
      assert.equal(res.statusCode, 401);
    }
    const third = await app.inject({
      method: 'POST', url: '/api/v1/auth/login', headers: { 'x-real-ip': '10.1.0.9' },
      payload: { email, password: 'wrong-password' },
    });
    assert.equal(third.statusCode, 429);
    const right = await app.inject({
      method: 'POST', url: '/api/v1/auth/login', headers: { 'x-real-ip': '10.1.0.10' },
      payload: { email, password: 'correct-password-1' },
    });
    assert.equal(right.statusCode, 429);
    assert.match((right.json() as any).error, /30 minute/);
    await resetLimiters();
  });

  await t.test('OTP sends are capped per IP (protects SMS credit)', async () => {
    await resetLimiters();
    for (let i = 0; i < 20; i++) {
      const phone = `98${String(10000000 + i).padStart(8, '0')}`;
      const res = await app.inject({
        method: 'POST',
        url: '/api/v1/auth/phone/otp',
        headers: { 'x-real-ip': '10.0.0.4' },
        payload: { phone },
      });
      assert.equal(res.statusCode, 200, res.body);
    }
    const blocked = await app.inject({
      method: 'POST',
      url: '/api/v1/auth/phone/otp',
      headers: { 'x-real-ip': '10.0.0.4' },
      payload: { phone: '9876500099' },
    });
    assert.equal(blocked.statusCode, 429);
  });

  await t.test('wrong OTP entries are capped per IP', async () => {
    await resetLimiters();
    let last = 0;
    for (let i = 0; i < 20; i++) {
      const res = await app.inject({
        method: 'POST',
        url: '/api/v1/auth/phone/verify',
        headers: { 'x-real-ip': '10.0.0.5' },
        payload: { phone: '9876511111', otp: '9999' },
      });
      last = res.statusCode;
    }
    assert.equal(last, 429);
  });

  await t.test('OTP cannot be guessed with a stale sessionId once the server session is gone', async () => {
    await resetLimiters();
    const svc = TwoFactorService.getInstance();
    const oldKey = config.twoFactor.apiKey;
    const realFetch = globalThis.fetch;
    let gatewayCalls = 0;
    (config.twoFactor as any).apiKey = 'local-test-only';
    globalThis.fetch = (async () => {
      gatewayCalls += 1;
      return new Response(JSON.stringify({ Status: 'Error', Details: 'OTP Mismatch' }), { status: 200 });
    }) as any;
    try {
      // No session on the server for this phone: must refuse without asking the gateway.
      const r1 = await svc.verifyOtp('9876522222', '4321', 'session-from-an-earlier-otp-call');
      assert.equal(r1.success, false);
      assert.equal(gatewayCalls, 0);

      // With a live session, a different sessionId is refused without asking the gateway.
      await svc.sendOtp('9876533333');
      const r2 = await svc.verifyOtp('9876533333', '4321', 'some-other-session');
      assert.equal(r2.success, false);
      assert.equal(gatewayCalls, 0);

      // The real session gets at most 5 gateway checks, then is invalidated.
      for (let i = 0; i < 8; i++) await svc.verifyOtp('9876533333', '4321');
      assert.ok(gatewayCalls <= 5, `gateway called ${gatewayCalls} times`);
      const after = await svc.verifyOtp('9876533333', '4321');
      assert.equal(after.success, false);
      assert.ok(gatewayCalls <= 5);
    } finally {
      globalThis.fetch = realFetch;
      (config.twoFactor as any).apiKey = oldKey;
    }
  });

  await t.test('registrations are capped per IP', async () => {
    await resetLimiters();
    let last = 0;
    for (let i = 0; i < 21; i++) {
      const res = await app.inject({
        method: 'POST',
        url: '/api/v1/auth/register',
        headers: { 'x-real-ip': '10.0.0.6' },
        payload: { name: 'Spam', email: `spam-${Date.now()}-${i}@example.com`, password: 'password123', businessName: 'Spam' },
      });
      last = res.statusCode;
    }
    assert.equal(last, 429);
  });

  await t.test('Play Store review login (9999999999) still works', async () => {
    await resetLimiters();
    const send = await app.inject({
      method: 'POST',
      url: '/api/v1/auth/phone/otp',
      headers: { 'x-real-ip': '10.0.0.7' },
      payload: { phone: '9999999999' },
    });
    assert.equal(send.statusCode, 200);
    const verify = await app.inject({
      method: 'POST',
      url: '/api/v1/auth/phone/verify',
      headers: { 'x-real-ip': '10.0.0.7' },
      payload: { phone: '9999999999', otp: '123456' },
    });
    assert.equal(verify.statusCode, 200, verify.body);
  });

  await resetLimiters();
  await app.close();
  await prisma.$disconnect();
});
