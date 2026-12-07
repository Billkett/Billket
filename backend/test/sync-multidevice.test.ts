import assert from 'node:assert/strict';
import test from 'node:test';

import { app } from '../src/server.js';
import { givePlan } from './plan-helper.js';
import { prisma } from '../src/services/db.js';

// Reproduces the two-phone sync failures found in production: phone-local ids that
// collide across devices, duplicate bill numbers, partial cancel payloads, unsafe
// legacy deletes and pull pages that silently dropped records.

async function setup(label: string) {
  const reg = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/register',
    payload: { email: `${label}-${Date.now()}-${Math.random()}@example.com`, password: 'Password123!', name: label },
  });
  const { token } = reg.json() as { token: string };
  const biz = await app.inject({
    method: 'POST',
    url: '/api/v1/businesses',
    headers: { authorization: `Bearer ${token}` },
    payload: { name: `${label} Store` },
  });
  const business = biz.json() as { id: string };
  await givePlan(business.id);
  const headers = { authorization: `Bearer ${token}`, 'x-business-id': business.id };

  const push = async (items: Array<{ entity: string; entityId: string; op?: string; payload?: any; idempotencyKey?: string }>) => {
    const res = await app.inject({
      method: 'POST',
      url: '/api/v1/sync/push',
      headers,
      payload: {
        items: items.map((it, i) => ({
          businessId: business.id,
          entity: it.entity,
          entityId: it.entityId,
          op: it.op ?? 'upsert',
          payload: it.payload === undefined ? null : JSON.stringify(it.payload),
          idempotencyKey: it.idempotencyKey ?? `${label}#${it.entity}#${it.entityId}#${Date.now()}#${i}#${Math.random()}`,
        })),
      },
    });
    return res;
  };

  const pullAll = async (limit = 100, since?: string) => {
    const all: any[] = [];
    let cursor = since;
    for (let guard = 0; guard < 100; guard++) {
      const q = cursor ? `?since=${encodeURIComponent(cursor)}&limit=${limit}` : `?limit=${limit}`;
      const res = await app.inject({ method: 'GET', url: `/api/v1/sync/pull${q}`, headers });
      assert.equal(res.statusCode, 200);
      const body = res.json() as { changes: any[]; serverTime: string; hasMore: boolean };
      all.push(...body.changes);
      cursor = body.serverTime;
      if (!body.hasMore) break;
    }
    return { changes: all, cursor };
  };

  return { businessId: business.id, push, pullAll };
}

const invoicePayload = (uid: string | undefined, number: string, customerName: string, total: number, extra: Record<string, any> = {}) => ({
  ...(uid ? { uid } : {}),
  number,
  customer_name: customerName,
  date: '2026-12-01',
  subtotal: total,
  taxable: total,
  total,
  amount_paid: 0,
  status: 'Unpaid',
  items: [{ name: 'Rice 5kg', quantity: 2, price: total / 2, taxable: total, tax: 0 }],
  ...extra,
});

test('two phones using the same local id store two separate bills (no unique-id failure)', async () => {
  const { businessId, push, pullAll } = await setup('collide');

  const a = await push([{ entity: 'invoice', entityId: 'uid-phoneA-5', payload: invoicePayload('uid-phoneA-5', 'INV-0005', 'Ravi', 50000, { id: 5 }) }]);
  const b = await push([{ entity: 'invoice', entityId: 'uid-phoneB-5', payload: invoicePayload('uid-phoneB-5', 'INV-0006', 'Meena', 70000, { id: 5 }) }]);
  assert.equal(a.statusCode, 202);
  assert.equal(b.statusCode, 202, b.body);

  const invoices = await prisma.invoice.findMany({ where: { businessId }, orderBy: { number: 'asc' } });
  assert.deepEqual(invoices.map((i) => [i.number, i.customerName, i.total]), [
    ['INV-0005', 'Ravi', 50000],
    ['INV-0006', 'Meena', 70000],
  ]);

  const { changes } = await pullAll();
  const bills = changes.filter((c) => c.entity === 'invoice');
  assert.equal(bills.length, 2, 'both bills must reach the other phone');
  assert.deepEqual(new Set(bills.map((c) => c.entityId)), new Set(['uid-phoneA-5', 'uid-phoneB-5']));
});

test('an edit made on phone A is delivered to phone B after its last sync', async () => {
  const { push, pullAll } = await setup('edit');
  await push([{ entity: 'invoice', entityId: 'uid-edit-1', payload: invoicePayload('uid-edit-1', 'INV-0001', 'Ravi', 10000) }]);
  const { cursor } = await pullAll(); // phone B is now up to date

  await push([{ entity: 'invoice', entityId: 'uid-edit-1', op: 'update', payload: invoicePayload('uid-edit-1', 'INV-0001', 'Ravi Kumar', 25000) }]);
  const { changes } = await pullAll(100, cursor);
  const edit = changes.find((c) => c.entity === 'invoice' && c.entityId === 'uid-edit-1');
  assert.ok(edit, 'the edit must be pulled');
  const payload = JSON.parse(edit.payload);
  assert.equal(payload.total, 25000);
  assert.equal(payload.customer_name, 'Ravi Kumar');
});

test('the same bill number issued offline on two phones keeps both bills and renames the later one', async () => {
  const { businessId, push, pullAll } = await setup('dupnum');
  await push([{ entity: 'invoice', entityId: 'uid-A', payload: invoicePayload('uid-A', 'INV-0012', 'Ravi', 10000) }]);
  const res = await push([{ entity: 'invoice', entityId: 'uid-B', payload: invoicePayload('uid-B', 'INV-0012', 'Meena', 20000) }]);
  assert.equal(res.statusCode, 202, res.body);

  const rows = await prisma.invoice.findMany({ where: { businessId }, orderBy: { number: 'asc' } });
  assert.deepEqual(rows.map((r) => [r.number, r.customerName, r.syncUid]), [
    ['INV-0012', 'Ravi', 'uid-A'],
    ['INV-0012-2', 'Meena', 'uid-B'],
  ]);

  const { changes } = await pullAll();
  const renamed = changes.find((c) => c.entityId === 'uid-B');
  const payload = JSON.parse(renamed.payload);
  assert.equal(payload.number, 'INV-0012-2');
  assert.equal(payload._serverAdjusted, true, 'origin phone must apply the rename too');
});

test('legacy pushes (old app, no uid) never overwrite a different record that shares the local id', async () => {
  const { businessId, push } = await setup('legacy');
  await push([{ entity: 'customer', entityId: '3', payload: { name: 'Ravi Traders', phone: '9000000001' } }]);
  await push([{ entity: 'customer', entityId: '3', payload: { name: 'Meena Stores', phone: '9000000002' } }]);
  // phone A later edits its own customer #3
  await push([{ entity: 'customer', entityId: '3', payload: { name: 'Ravi Traders', phone: '9000000001', city: 'Pune' } }]);

  const rows = await prisma.customer.findMany({ where: { businessId }, orderBy: { name: 'asc' } });
  assert.deepEqual(rows.map((r) => [r.name, r.phone, r.city]), [
    ['Meena Stores', '9000000002', null],
    ['Ravi Traders', '9000000001', 'Pune'],
  ]);
});

test('legacy invoice with a colliding local id is stored instead of failing', async () => {
  const { businessId, push } = await setup('legacyinv');
  const first = await push([{ entity: 'invoice', entityId: '13', payload: invoicePayload(undefined, 'INV-0018', 'Ravi', 1000) }]);
  const second = await push([{ entity: 'invoice', entityId: '13', payload: invoicePayload(undefined, 'INV-0021', 'Meena', 2000) }]);
  assert.equal(first.statusCode, 202);
  assert.equal(second.statusCode, 202, second.body);
  const numbers = (await prisma.invoice.findMany({ where: { businessId } })).map((r) => r.number).sort();
  assert.deepEqual(numbers, ['INV-0018', 'INV-0021']);
});

test('a cancel that only sends the status keeps the bill total, customer and date', async () => {
  const { businessId, push } = await setup('cancel');
  await push([{ entity: 'invoice', entityId: '7', payload: invoicePayload(undefined, 'INV-0007', 'Ravi', 45000) }]);
  await push([{ entity: 'invoice', entityId: '7', op: 'update', payload: { id: 7, number: 'INV-0007', status: 'Cancelled', notes: 'wrong item' } }]);

  const inv = await prisma.invoice.findFirstOrThrow({ where: { businessId, number: 'INV-0007' } });
  assert.equal(inv.status, 'Cancelled');
  assert.equal(inv.total, 45000);
  assert.equal(inv.customerName, 'Ravi');
  assert.equal(inv.date.toISOString().slice(0, 10), '2026-12-01');
});

test('deletes remove only the record with that uid; legacy deletes never remove another phone\'s record', async () => {
  const { businessId, push } = await setup('delete');
  await push([
    { entity: 'payment', entityId: 'pay-A', payload: { uid: 'pay-A', amount: 500, date: '2026-12-01', party_name: 'Ravi' } },
    { entity: 'payment', entityId: 'pay-B', payload: { uid: 'pay-B', amount: 900, date: '2026-12-01', party_name: 'Meena' } },
  ]);
  await push([{ entity: 'payment', entityId: 'pay-A', op: 'delete', payload: { uid: 'pay-A' } }]);
  assert.deepEqual((await prisma.payment.findMany({ where: { businessId } })).map((p) => p.syncUid), ['pay-B']);

  // An old app deletes its local payment #1 while the server's #1 belongs to a different invoice-bearing record.
  await push([{ entity: 'invoice', entityId: '1', payload: invoicePayload(undefined, 'INV-0100', 'Ravi', 1000) }]);
  await push([{ entity: 'invoice', entityId: '1', op: 'delete' }]);
  assert.equal(await prisma.invoice.count({ where: { businessId, number: 'INV-0100' } }), 1);
});

test('paged pulls deliver every change exactly once even when pages are small', async () => {
  const { push, pullAll } = await setup('paging');
  const items = Array.from({ length: 9 }, (_, i) => ({
    entity: 'customer',
    entityId: `cust-uid-${i}`,
    payload: { uid: `cust-uid-${i}`, name: `Customer ${i}` },
  }));
  await push(items);
  const { changes } = await pullAll(2);
  const ids = changes.filter((c) => c.entity === 'customer').map((c) => c.entityId).sort();
  assert.deepEqual(ids, items.map((i) => i.entityId).sort());
});

test('the same pre-update bill edited on both phones stays one bill (legacy L- uids are aliased)', async () => {
  const { businessId, push, pullAll } = await setup('alias');
  // Bill created before the update (old app, no uid) and copied to both phones.
  await push([{ entity: 'invoice', entityId: '4', payload: invoicePayload(undefined, 'INV-0004', 'Ravi', 30000) }]);
  // After the update each phone gives its copy a different legacy uid.
  await push([{ entity: 'invoice', entityId: '4', op: 'update', payload: invoicePayload('L-phoneA', 'INV-0004', 'Ravi', 32000) }]);
  const res = await push([{ entity: 'invoice', entityId: '9', op: 'update', payload: invoicePayload('L-phoneB', 'INV-0004', 'Ravi', 35000) }]);
  assert.equal(res.statusCode, 202, res.body);

  const rows = await prisma.invoice.findMany({ where: { businessId } });
  assert.equal(rows.length, 1, 'still one bill');
  assert.equal(rows[0].total, 35000);
  assert.equal(rows[0].syncUid, 'L-phoneA');

  const { changes } = await pullAll();
  const last = changes.filter((c) => c.entity === 'invoice').map((c) => JSON.parse(c.payload));
  const fromB = last.find((p) => p._uidAliasOf === 'L-phoneB');
  assert.ok(fromB, 'phone B is told to adopt the canonical uid');
  assert.equal(fromB.uid, 'L-phoneA');
});

test('a new bill (plain uid) never merges into an old bill with the same number', async () => {
  const { businessId, push } = await setup('newvsold');
  await push([{ entity: 'invoice', entityId: '4', payload: invoicePayload(undefined, 'INV-0004', 'Ravi', 30000) }]);
  await push([{ entity: 'invoice', entityId: 'fresh-uid', payload: invoicePayload('fresh-uid', 'INV-0004', 'Ravi', 30000) }]);
  const numbers = (await prisma.invoice.findMany({ where: { businessId } })).map((r) => r.number).sort();
  assert.deepEqual(numbers, ['INV-0004', 'INV-0004-2']);
});

test('Safe retries: the same upload or the same record never creates a duplicate', async () => {
  const { businessId, push } = await setup('retry');
  const uid = `retry-${Date.now()}`;
  const bill = invoicePayload(uid, 'INV-R1', 'Walk-in', 10000);

  // Phone crashed after the server saved the upload but before it heard "OK":
  // it sends the identical upload again (same idempotency key).
  const key = `phone#invoice#1#create#${Date.now()}#abc`;
  const first = await push([{ entity: 'invoice', entityId: uid, op: 'create', payload: bill, idempotencyKey: key }]);
  const again = await push([{ entity: 'invoice', entityId: uid, op: 'create', payload: bill, idempotencyKey: key }]);
  assert.equal(first.statusCode, 202, first.body);
  assert.equal(again.statusCode, 202, again.body);
  assert.equal(await prisma.syncQueueItem.count({ where: { businessId, idempotencyKey: { endsWith: encodeURIComponent(key) } } }), 1, 'stored once');

  // The same bill queued twice on the phone (two keys, one stable uid).
  const twice = await push([{ entity: 'invoice', entityId: uid, op: 'create', payload: bill }]);
  assert.equal(twice.statusCode, 202, twice.body);
  assert.equal(await prisma.invoice.count({ where: { businessId, syncUid: uid } }), 1);
  assert.equal(await prisma.invoice.count({ where: { businessId, number: 'INV-R1' } }), 1);

  // Same for a payment.
  const payUid = `pay-${Date.now()}`;
  const pay = { uid: payUid, party_type: 'customer', party_name: 'Walk-in', amount: 5000, date: '2026-12-01', type: 'in', mode: 'Cash' };
  await push([{ entity: 'payment', entityId: payUid, op: 'create', payload: pay }]);
  await push([{ entity: 'payment', entityId: payUid, op: 'create', payload: pay }]);
  assert.equal(await prisma.payment.count({ where: { businessId, syncUid: payUid } }), 1);
});
