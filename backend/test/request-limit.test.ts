import test from 'node:test';
import assert from 'node:assert/strict';
import { app } from '../src/server.js';
import { RequestRateLimiter, ipRequestLimiter, userRequestLimiter, accountRequestLimiter, isAllowedOrigin } from '../src/lib/request_limiter.js';
import { signAccessToken } from '../src/lib/jwt.js';

test('limiter: allows up to the limit, then asks to wait, then resets after the window', () => {
  const l = new RequestRateLimiter(3, 60_000);
  const t0 = 1_000_000;
  assert.equal(l.hit('a', t0), 0);
  assert.equal(l.hit('a', t0 + 1), 0);
  assert.equal(l.hit('a', t0 + 2), 0);
  const wait = l.hit('a', t0 + 10_000);
  assert.ok(wait > 0 && wait <= 60, `wait ${wait}`);
  assert.equal(l.hit('b', t0 + 10_000), 0, 'other keys are separate');
  assert.equal(l.hit('a', t0 + 60_001), 0, 'new window');
});

test('API: per-IP limit answers 429 with Retry-After', async () => {
  const old = ipRequestLimiter.limit;
  ipRequestLimiter.reset();
  ipRequestLimiter.limit = 2;
  try {
    const ip = '203.0.113.77';
    const r1 = await app.inject({ method: 'GET', url: '/api/v1/health', headers: { 'x-real-ip': ip } });
    const r2 = await app.inject({ method: 'GET', url: '/api/v1/health', headers: { 'x-real-ip': ip } });
    const r3 = await app.inject({ method: 'GET', url: '/api/v1/health', headers: { 'x-real-ip': ip } });
    assert.notEqual(r1.statusCode, 429);
    assert.notEqual(r2.statusCode, 429);
    assert.equal(r3.statusCode, 429);
    assert.ok(Number(r3.headers['retry-after']) > 0);
    const other = await app.inject({ method: 'GET', url: '/api/v1/health', headers: { 'x-real-ip': '203.0.113.78' } });
    assert.notEqual(other.statusCode, 429, 'another IP is not affected');
    const health = await app.inject({ method: 'GET', url: '/health', headers: { 'x-real-ip': ip } });
    assert.notEqual(health.statusCode, 429, '/health is never limited');
  } finally {
    ipRequestLimiter.limit = old;
    ipRequestLimiter.reset();
  }
});

test('API: per-user limit applies across IPs', async () => {
  const old = userRequestLimiter.limit;
  userRequestLimiter.reset();
  userRequestLimiter.limit = 2;
  try {
    const token = signAccessToken({ sub: 'user-limit-test' });
    const call = (ip: string) =>
      app.inject({ method: 'GET', url: '/api/v1/health', headers: { authorization: `Bearer ${token}`, 'x-real-ip': ip } });
    await call('198.51.100.1');
    await call('198.51.100.2');
    const r = await call('198.51.100.3');
    assert.equal(r.statusCode, 429);
  } finally {
    userRequestLimiter.limit = old;
    userRequestLimiter.reset();
  }
});

test('API: each phone of one account has its own limit; the account has a wider ceiling', async () => {
  const oldPhone = userRequestLimiter.limit;
  const oldAccount = accountRequestLimiter.limit;
  userRequestLimiter.reset(); accountRequestLimiter.reset();
  userRequestLimiter.limit = 2;
  accountRequestLimiter.limit = 5;
  try {
    const now = Math.floor(Date.now() / 1000);
    const phoneA = signAccessToken({ sub: 'shop-owner-limit', iat: now - 100 });
    const phoneB = signAccessToken({ sub: 'shop-owner-limit', iat: now - 50 });
    const phoneC = signAccessToken({ sub: 'shop-owner-limit', iat: now - 10 });
    const call = (token: string, ip: string) =>
      app.inject({ method: 'GET', url: '/api/v1/health', headers: { authorization: `Bearer ${token}`, 'x-real-ip': ip } });
    assert.notEqual((await call(phoneA, '198.51.101.1')).statusCode, 429);
    assert.notEqual((await call(phoneA, '198.51.101.1')).statusCode, 429);
    assert.equal((await call(phoneA, '198.51.101.1')).statusCode, 429, 'phone A used its own share');
    assert.notEqual((await call(phoneB, '198.51.101.2')).statusCode, 429, 'phone B is not slowed down by phone A');
    assert.notEqual((await call(phoneB, '198.51.101.2')).statusCode, 429);
    assert.equal((await call(phoneC, '198.51.101.3')).statusCode, 429, 'the whole account still has a ceiling');
  } finally {
    userRequestLimiter.limit = oldPhone; accountRequestLimiter.limit = oldAccount;
    userRequestLimiter.reset(); accountRequestLimiter.reset();
  }
});

test('CORS: own domains allowed, other sites refused, apps (no Origin) unaffected', async () => {
  assert.equal(isAllowedOrigin(undefined), true);
  assert.equal(isAllowedOrigin('https://api.billket.com'), true);
  assert.equal(isAllowedOrigin('https://app.billket.com'), true);
  assert.equal(isAllowedOrigin('https://www.billket.com'), true);
  assert.equal(isAllowedOrigin('https://evil.example'), false);

  const bad = await app.inject({ method: 'GET', url: '/health', headers: { origin: 'https://evil.example' } });
  assert.equal(bad.headers['access-control-allow-origin'], undefined);
  const good = await app.inject({ method: 'GET', url: '/health', headers: { origin: 'https://billket.com' } });
  assert.equal(good.headers['access-control-allow-origin'], 'https://billket.com');
});
