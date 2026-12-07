import test from 'node:test';
import assert from 'node:assert/strict';
import { app } from '../src/server.js';
import { givePlan } from './plan-helper.js';
import { seriesCodeFor } from '../src/services/invoiceSeries.js';

const auth = (token: string) => ({ authorization: `Bearer ${token}` });

test('Each phone gets its own invoice series (release 1.0.21)', async (t) => {
  const reg = await app.inject({
    method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': '10.31.0.1' },
    payload: { name: 'Series Owner', email: `series-${Date.now()}@example.com`, password: 'owner-password-1', businessName: 'Series Mart' },
  });
  assert.equal(reg.statusCode, 201, reg.body);
  const token = reg.json().token as string;
  const bizId = (await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(token) })).json()[0].id as string;
  await givePlan(bizId);
  const ask = (deviceId: string) => app.inject({
    method: 'POST', url: '/api/v1/sync/invoice-series', headers: { ...auth(token), 'x-business-id': bizId }, payload: { deviceId },
  });

  await t.test('first phone keeps the plain series; later phones get B, C', async () => {
    const a = await ask('device-aaaa-1111');
    assert.equal(a.statusCode, 200, a.body);
    assert.equal(a.json().code, '');
    assert.equal((await ask('device-bbbb-2222')).json().code, 'B');
    assert.equal((await ask('device-cccc-3333')).json().code, 'C');
  });

  await t.test('a phone always gets the same series back', async () => {
    assert.equal((await ask('device-aaaa-1111')).json().code, '');
    assert.equal((await ask('device-bbbb-2222')).json().code, 'B');
  });

  await t.test('phones asking at the same moment still get different series', async () => {
    const codes = (await Promise.all(['d-par-0001', 'd-par-0002', 'd-par-0003', 'd-par-0004'].map(ask)))
      .map((r) => r.json().code as string);
    assert.equal(new Set(codes).size, 4, codes.join(','));
    for (const c of codes) assert.ok(!['', 'B', 'C'].includes(c), c);
  });

  await t.test('requires sign-in and a device id', async () => {
    const noAuth = await app.inject({ method: 'POST', url: '/api/v1/sync/invoice-series', payload: { deviceId: 'device-zzzz-9999' } });
    assert.ok(noAuth.statusCode === 401 || noAuth.statusCode === 400, String(noAuth.statusCode));
    const noDevice = await app.inject({
      method: 'POST', url: '/api/v1/sync/invoice-series', headers: { ...auth(token), 'x-business-id': bizId }, payload: {},
    });
    assert.equal(noDevice.statusCode, 400);
  });

  await t.test('series codes never repeat and skip look-alike letters', () => {
    const codes = Array.from({ length: 200 }, (_, i) => seriesCodeFor(i));
    assert.equal(new Set(codes).size, 200);
    assert.ok(codes.slice(1).every((c) => !/[AIO]/.test(c)));
  });
});
