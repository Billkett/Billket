import test from 'node:test';
import assert from 'node:assert/strict';
import { app } from '../src/server.js';
import { config } from '../src/config.js';
import { prisma } from '../src/services/db.js';
import { otpSendLimiter, otpVerifyLimiter, accountLoginLimiter } from '../src/lib/rate_limiter.js';

async function reset() {
  for (const l of [otpSendLimiter, otpVerifyLimiter, accountLoginLimiter]) await l.reset();
}

test('3 wrong OTPs lock the number for 30 minutes', async (t) => {
  const oldKey = config.twoFactor.apiKey;
  const realFetch = globalThis.fetch;
  (config.twoFactor as any).apiKey = 'local-test-only';
  // Fake 2Factor: sending gives a session; every verify is a mismatch.
  globalThis.fetch = (async (url: any) => {
    const u = String(url);
    if (u.includes('/AUTOGEN')) return new Response(JSON.stringify({ Status: 'Success', Details: 'sess-1' }), { status: 200 });
    return new Response(JSON.stringify({ Status: 'Error', Details: 'OTP Mismatch' }), { status: 200 });
  }) as any;
  const send = (phone: string, ip: string) =>
    app.inject({ method: 'POST', url: '/api/v1/auth/phone/otp', headers: { 'x-real-ip': ip }, payload: { phone } });
  let sessionId = '';
  const verify = (phone: string, ip: string) =>
    app.inject({ method: 'POST', url: '/api/v1/auth/phone/verify', headers: { 'x-real-ip': ip }, payload: { phone, otp: '5555', sessionId } });
  try {
    await t.test('wrong 1 and 2 say how many tries are left; wrong 3 locks', async () => {
      await reset();
      const sent = await send('9876533333', '10.1.0.1');
      assert.equal(sent.statusCode, 200);
      sessionId = sent.json().sessionId;
      const r1 = await verify('9876533333', '10.1.0.1');
      assert.equal(r1.statusCode, 401);
      assert.equal(r1.json().attemptsLeft, 2);
      const r2 = await verify('9876533333', '10.1.0.2'); // other network: same number still counts
      assert.equal(r2.json().attemptsLeft, 1);
      const r3 = await verify('9876533333', '10.1.0.3');
      assert.equal(r3.statusCode, 429);
      assert.match(r3.json().error, /30 minute/);
    });
    await t.test('locked number: no more tries and no new SMS', async () => {
      assert.equal((await verify('9876533333', '10.1.0.4')).statusCode, 429);
      assert.equal((await send('9876533333', '10.1.0.4')).statusCode, 429);
    });
    await t.test('another number is not affected', async () => {
      assert.equal((await send('9876544444', '10.1.0.5')).statusCode, 200);
    });
    await t.test('the owner number 999999999 is never locked', async () => {
      for (let i = 0; i < 5; i++) {
        const r = await verify('999999999', '10.1.0.6');
        assert.notEqual(r.statusCode, 429);
      }
    });
  } finally {
    globalThis.fetch = realFetch;
    (config.twoFactor as any).apiKey = oldKey;
    await reset();
    await app.close();
    await prisma.$disconnect();
  }
});
