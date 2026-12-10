import test from 'node:test';
import assert from 'node:assert/strict';
import { app } from '../src/server.js';
import { givePlan } from './plan-helper.js';

const auth = (token: string) => ({ authorization: `Bearer ${token}` });

test('Bill numbers are handed out by the server, one series for every device', async (t) => {
  const email = `numbers-${Date.now()}@example.com`;
  const reg = await app.inject({
    method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': '10.42.0.9' },
    payload: { name: 'Number Shop', email, password: 'owner-password-1', businessName: 'Number Shop' },
  });
  assert.equal(reg.statusCode, 201, reg.body);
  const token = reg.json().token as string;
  const biz = (await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(token) })).json()[0];
  await givePlan(biz.id);
  const headers = { ...auth(token), 'x-business-id': biz.id };
  let seq = 0;
  const pushBill = (uid: string, number: string) => app.inject({
    method: 'POST', url: '/api/v1/sync/push', headers,
    payload: { items: [{ businessId: biz.id, entity: 'invoice', entityId: uid, op: 'create', idempotencyKey: `n${++seq}`,
      payload: JSON.stringify({ uid, number, customer_name: 'Walk-in', date: '2026-12-09', total: 1000, taxable: 1000, amount_paid: 0, status: 'Unpaid', items: [] }) }] },
  });
  const next = async () => {
    const res = await app.inject({ method: 'POST', url: '/api/v1/invoice-numbers/next', headers, payload: {} });
    assert.equal(res.statusCode, 200, res.body);
    return res.json().number as string;
  };

  await t.test('numbers skip bills made before the server handed them out', async () => {
    // Bills a phone numbered itself: the counter must move past them.
    for (const n of [1, 2, 3, 7]) assert.equal((await pushBill(`old-${n}`, `INV-${String(n).padStart(4, '0')}`)).statusCode, 202);
    const peek = await app.inject({ method: 'GET', url: '/api/v1/invoice-numbers/peek', headers });
    assert.equal(peek.statusCode, 200, peek.body);
    assert.equal(peek.json().number, 'INV-0008');
    assert.equal(await next(), 'INV-0008');
    assert.equal(await next(), 'INV-0009');
  });

  await t.test('two devices asking at the same moment never get the same number', async () => {
    const numbers = await Promise.all(Array.from({ length: 12 }, () => next()));
    assert.equal(new Set(numbers).size, numbers.length, `duplicates in ${numbers.join(', ')}`);
    const seqs = numbers.map(n => Number(n.slice(4))).sort((a, b) => a - b);
    assert.deepEqual(seqs, Array.from({ length: 12 }, (_, i) => 10 + i), 'one unbroken series');
  });

  await t.test('a bill saved with its handed-out number keeps it (no "-2")', async () => {
    const number = await next();
    const res = await pushBill('new-1', number);
    assert.equal(res.statusCode, 202, res.body);
    const check = await app.inject({ method: 'GET', url: `/api/v1/invoice-numbers/check?number=${number}&excludeUid=new-1`, headers });
    assert.equal(check.json().available, true, 'the bill itself does not block its own number');
    const list = await app.inject({ method: 'GET', url: `/api/v1/lists/invoices?q=${number}`, headers });
    assert.deepEqual(list.json().items.map((row: any) => row.number), [number]);
  });

  await t.test('a number typed by hand is checked against every device', async () => {
    const taken = await app.inject({ method: 'GET', url: '/api/v1/invoice-numbers/check?number=INV-0007', headers });
    assert.equal(taken.json().available, false);
    const free = await app.inject({ method: 'GET', url: '/api/v1/invoice-numbers/check?number=SPECIAL-1', headers });
    assert.equal(free.json().available, true);
  });

  await t.test('the series uses the business prefix', async () => {
    const res = await app.inject({ method: 'POST', url: '/api/v1/invoice-numbers/next', headers, payload: { prefix: 'bk' } });
    assert.match(res.json().number, /^BK-\d{4}$/);
  });

  await t.test('another business cannot take numbers from this one', async () => {
    const other = await app.inject({
      method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': '10.42.0.10' },
      payload: { name: 'Other', email: `other-${Date.now()}@example.com`, password: 'owner-password-1', businessName: 'Other' },
    });
    const res = await app.inject({
      method: 'POST', url: '/api/v1/invoice-numbers/next',
      headers: { ...auth(other.json().token), 'x-business-id': biz.id }, payload: {},
    });
    assert.ok(res.statusCode === 403 || res.statusCode === 404, `got ${res.statusCode}`);
  });
});
