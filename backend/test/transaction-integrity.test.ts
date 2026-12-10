import test from 'node:test';
import assert from 'node:assert/strict';
import { app } from '../src/server.js';
import { givePlan } from './plan-helper.js';
import { prisma } from '../src/services/db.js';
import { samePayload } from '../src/services/sync.js';

const auth = (token: string) => ({ authorization: `Bearer ${token}` });

async function shop(label: string, ip: string) {
  const reg = await app.inject({
    method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': ip },
    payload: { name: label, email: `${label}-${Date.now()}@example.com`, password: 'owner-password-1', businessName: label },
  });
  assert.equal(reg.statusCode, 201, reg.body);
  const token = reg.json().token as string;
  const biz = (await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(token) })).json()[0];
  await givePlan(biz.id);
  const push = (entity: string, op: string, payload: Record<string, any>, key: string) => app.inject({
    method: 'POST', url: '/api/v1/sync/push', headers: { ...auth(token), 'x-business-id': biz.id },
    payload: { items: [{ businessId: biz.id, entity, entityId: payload.uid, op, idempotencyKey: key, payload: JSON.stringify(payload) }] },
  });
  const status = (key: string) => app.inject({
    method: 'GET', url: `/api/v1/sync/operation?businessId=${encodeURIComponent(biz.id)}&key=${encodeURIComponent(key)}`, headers: auth(token),
  });
  return { token, biz, push, status };
}

test('A bill can never be saved twice, whatever the network does', async (t) => {
  const a = await shop('integrity-a', '10.43.0.1');
  const stock = async () => (await prisma.product.findFirst({ where: { businessId: a.biz.id, syncUid: 'tp-1' } }))!.stock;
  const bills = (uid: string) => prisma.invoice.count({ where: { businessId: a.biz.id, syncUid: uid } });
  assert.equal((await a.push('product', 'create', { uid: 'tp-1', name: 'Oil', stock: 20, sale_price: 10000 }, 'tp-1')).statusCode, 202);
  const sale = (uid: string, qty = 2) => ({ uid, number: `T-${uid}`, customer_name: 'Walk-in', date: '2026-12-10', total: qty * 10000,
    amount_paid: 0, status: 'Unpaid', items: [{ product_uid: 'tp-1', name: 'Oil', quantity: qty, price: 10000 }] });

  await t.test('two identical requests at the same moment save one bill and take stock once', async () => {
    const [r1, r2, r3] = await Promise.all([1, 2, 3].map(() => a.push('invoice', 'create', sale('ti-1'), 'ti-1#create')));
    for (const r of [r1, r2, r3]) assert.equal(r.statusCode, 202, r.body);
    assert.equal(await bills('ti-1'), 1);
    assert.equal(await stock(), 18);
  });

  await t.test('a retry after a lost response returns the saved result and changes nothing', async () => {
    // The response was lost; the client sends the same change again (send time differs).
    const again = await a.push('invoice', 'create', { ...sale('ti-1'), updatedAt: new Date().toISOString() }, 'ti-1#create');
    assert.equal(again.statusCode, 202, again.body);
    assert.equal(again.json().records[0].status, 'synced');
    assert.equal(await bills('ti-1'), 1);
    assert.equal(await stock(), 18);
  });

  await t.test('the same key with different details is refused and the saved bill is kept', async () => {
    const changed = await a.push('invoice', 'create', sale('ti-1', 9), 'ti-1#create');
    assert.equal(changed.statusCode, 409);
    assert.equal(changed.json().code, 'IDEMPOTENCY_KEY_REUSED');
    assert.equal(await stock(), 18);
    assert.equal((await prisma.invoice.findFirst({ where: { businessId: a.biz.id, syncUid: 'ti-1' } }))!.total, 20000);
  });

  await t.test('the client can ask whether a change reached the server', async () => {
    const saved = await a.status('ti-1#create');
    assert.equal(saved.statusCode, 200);
    assert.equal(saved.json().status, 'saved');
    assert.equal((await a.status('never-sent')).json().status, 'not_found');
  });

  await t.test('another business cannot see or reuse this business’s keys', async () => {
    const b = await shop('integrity-b', '10.43.0.2');
    assert.equal((await b.status('ti-1#create')).json().status, 'not_found');
    // The same key in another business is a different change, saved there.
    assert.equal((await b.push('product', 'create', { uid: 'tp-1', name: 'Oil', stock: 5 }, 'tp-1')).statusCode, 202);
    assert.equal((await b.push('invoice', 'create', sale('ti-1'), 'ti-1#create')).statusCode, 202);
    assert.equal(await prisma.invoice.count({ where: { businessId: b.biz.id, syncUid: 'ti-1' } }), 1);
    assert.equal(await stock(), 18); // business A untouched
  });

  await t.test('a payment sent twice at once is counted once', async () => {
    await a.push('customer', 'create', { uid: 'tc-1', name: 'Asha' }, 'tc-1');
    await a.push('invoice', 'create', { ...sale('ti-2'), customer_uid: 'tc-1', customer_name: 'Asha' }, 'ti-2#create');
    const pay = { uid: 'tpay-1', party_type: 'customer', party_uid: 'tc-1', amount: 5000, date: '2026-12-10', mode: 'Cash', type: 'in',
      allocations: [{ invoice_uid: 'ti-2', invoice_number: 'T-ti-2', amount: 5000 }] };
    await Promise.all([1, 2].map(() => a.push('payment', 'create', pay, 'tpay-1')));
    assert.equal(await prisma.payment.count({ where: { businessId: a.biz.id, syncUid: 'tpay-1' } }), 1);
    assert.equal((await prisma.invoice.findFirst({ where: { businessId: a.biz.id, syncUid: 'ti-2' } }))!.amountPaid, 5000);
  });

  await t.test('a change the server refused can be retried explicitly', async () => {
    const key = 'ti-3#create';
    await a.push('invoice', 'create', sale('ti-3'), key);
    await prisma.syncQueueItem.updateMany({ where: { businessId: a.biz.id, idempotencyKey: { endsWith: encodeURIComponent(key) } }, data: { status: 'failed', lastError: 'test' } });
    assert.equal((await a.status(key)).json().status, 'refused');
    const retry = await a.push('invoice', 'create', sale('ti-3'), key);
    assert.equal(retry.statusCode, 202, retry.body);
    assert.equal(await bills('ti-3'), 1);
    assert.equal((await a.status(key)).json().status, 'saved');
  });
});

test('Payloads differing only in send-time stamps are the same change', () => {
  assert.ok(samePayload('{"a":1,"updatedAt":"x","originDevice":"p1"}', '{"originDevice":"web","a":1,"updatedAt":"y"}'));
  assert.ok(!samePayload('{"a":1}', '{"a":2}'));
});
