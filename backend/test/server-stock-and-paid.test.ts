import test from 'node:test';
import assert from 'node:assert/strict';
import { app } from '../src/server.js';
import { givePlan } from './plan-helper.js';
import { prisma } from '../src/services/db.js';

const auth = (token: string) => ({ authorization: `Bearer ${token}` });

test('Server keeps stock and paid amounts current (release 1.0.21)', async (t) => {
  const email = `stock-${Date.now()}@example.com`;
  const reg = await app.inject({
    method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': '10.42.0.1' },
    payload: { name: 'Stock Shop', email, password: 'owner-password-1', businessName: 'Stock Shop' },
  });
  assert.equal(reg.statusCode, 201, reg.body);
  const token = reg.json().token as string;
  const biz = (await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(token) })).json()[0];
  await givePlan(biz.id);
  let seq = 0;
  const push = (entity: string, op: string, payload: Record<string, any>, key?: string) => app.inject({
    method: 'POST', url: '/api/v1/sync/push', headers: { ...auth(token), 'x-business-id': biz.id },
    payload: { items: [{ businessId: biz.id, entity, entityId: payload.uid, op, idempotencyKey: key ?? `k${++seq}`,
      payload: JSON.stringify(payload) }] },
  });
  const stock = async () => (await prisma.product.findFirst({ where: { businessId: biz.id, syncUid: 'p-1' } }))!.stock;
  const bill = async (uid: string) => (await prisma.invoice.findFirst({ where: { businessId: biz.id, syncUid: uid } }))!;

  assert.equal((await push('product', 'create', { uid: 'p-1', name: 'Rice', stock: 10, sale_price: 5000 })).statusCode, 202);
  assert.equal((await push('customer', 'create', { uid: 'c-1', name: 'Ravi' })).statusCode, 202);
  const sale = { uid: 'i-1', number: 'INV-0001', customer_uid: 'c-1', customer_name: 'Ravi', date: '2026-12-07',
    total: 15000, amount_paid: 0, status: 'Unpaid', items: [{ product_uid: 'p-1', name: 'Rice', quantity: 3, price: 5000 }] };

  await t.test('a synced bill reduces stock, once', async () => {
    assert.equal((await push('invoice', 'create', sale, 'sale-1')).statusCode, 202);
    assert.equal(await stock(), 7);
    assert.equal((await push('invoice', 'create', sale, 'sale-1')).statusCode, 202); // same upload retried
    assert.equal((await push('invoice', 'update', sale)).statusCode, 202); // same bill re-sent
    assert.equal(await stock(), 7);
  });

  await t.test('editing the bill moves stock by the difference', async () => {
    await push('invoice', 'update', { ...sale, items: [{ product_uid: 'p-1', name: 'Rice', quantity: 5, price: 5000 }], total: 25000 });
    assert.equal(await stock(), 5);
  });

  await t.test('a payment updates the bill paid amount and status, once', async () => {
    const pay = { uid: 'pay-1', party_type: 'customer', party_uid: 'c-1', amount: 10000, date: '2026-12-07', mode: 'Cash', type: 'in',
      allocations: [{ invoice_uid: 'i-1', invoice_number: 'INV-0001', amount: 10000 }] };
    assert.equal((await push('payment', 'create', pay, 'pay-1')).statusCode, 202);
    assert.equal((await bill('i-1')).amountPaid, 10000);
    assert.equal((await bill('i-1')).status, 'Partially paid');
    await push('payment', 'create', pay, 'pay-1');
    await push('payment', 'update', pay);
    assert.equal((await bill('i-1')).amountPaid, 10000);
  });

  await t.test('cancelling the payment takes it off the bill', async () => {
    await push('payment', 'delete', { uid: 'pay-1', amount: 10000, cancelled: true });
    assert.equal((await bill('i-1')).amountPaid, 0);
    assert.equal((await bill('i-1')).status, 'Unpaid');
  });

  await t.test('cancelling the bill puts its stock back, once', async () => {
    await push('invoice', 'update', { ...sale, items: [{ product_uid: 'p-1', name: 'Rice', quantity: 5, price: 5000 }], status: 'Cancelled', cancelled: true });
    assert.equal(await stock(), 10);
    await push('invoice', 'update', { ...sale, status: 'Cancelled', cancelled: true });
    assert.equal(await stock(), 10);
  });

  await t.test('a purchase adds stock; cancelling it removes it again', async () => {
    const pur = { uid: 'pur-1', category: 'Purchase', amount: 20000, date: '2026-12-07', vendor: 'Mill',
      items: [{ product_uid: 'p-1', name: 'Rice', quantity: 4 }] };
    assert.equal((await push('purchase', 'create', pur, 'pur-1')).statusCode, 202);
    assert.equal(await stock(), 14);
    await push('purchase', 'create', pur, 'pur-1');
    assert.equal(await stock(), 14);
    await push('purchase', 'delete', { ...pur, cancelled: true });
    assert.equal(await stock(), 10);
  });

  await t.test('bills synced before this change are never reversed', async () => {
    await push('invoice', 'create', { ...sale, uid: 'i-old', number: 'INV-0002' });
    assert.equal(await stock(), 7);
    await prisma.invoice.updateMany({ where: { syncUid: 'i-old' }, data: { stockApplied: false } }); // as an old row
    await prisma.product.updateMany({ where: { syncUid: 'p-1' }, data: { stock: 10 } });
    await push('invoice', 'update', { ...sale, uid: 'i-old', number: 'INV-0002', status: 'Cancelled', cancelled: true });
    assert.equal(await stock(), 10);
  });

  await t.test('a cancelled bill or purchase stays cancelled: a late older upload cannot bring it back', async () => {
    await prisma.product.updateMany({ where: { syncUid: 'p-1' }, data: { stock: 10 } });
    const b = { ...sale, uid: 'i-stale', number: 'INV-0003' };
    await push('invoice', 'create', b);
    assert.equal(await stock(), 7);
    await push('invoice', 'update', { ...b, status: 'Cancelled', cancelled: true });
    assert.equal(await stock(), 10);
    const late = await push('invoice', 'update', { ...b, status: 'Unpaid' }); // phone that was offline
    assert.equal(late.json().records[0].status, 'skipped');
    assert.equal(late.json().records[0].lastError, 'ALREADY_CANCELLED');
    assert.equal((await bill('i-stale')).status, 'Cancelled');
    assert.equal(await stock(), 10, 'stock unchanged');

    const pur = { uid: 'pur-stale', category: 'Purchase', amount: 20000, date: '2026-12-07', vendor: 'Mill',
      items: [{ product_uid: 'p-1', name: 'Rice', quantity: 4 }] };
    await push('purchase', 'create', pur);
    assert.equal(await stock(), 14);
    await push('purchase', 'delete', { ...pur, cancelled: true });
    assert.equal(await stock(), 10);
    const latePur = await push('purchase', 'update', pur);
    assert.equal(latePur.json().records[0].status, 'skipped');
    assert.equal(await stock(), 10);

    const fresh = await push('invoice', 'create', { ...sale, uid: 'i-restored-new', number: 'INV-0004' }); // restore = a new bill
    assert.equal(fresh.json().records[0].status, 'synced');
    assert.equal(await stock(), 7);
  });
  await t.test('a phone that edits an item with an old stock figure does not overwrite server stock', async () => {
    await prisma.product.updateMany({ where: { syncUid: 'p-1' }, data: { stock: 0 } });
    await push('invoice', 'create', { ...sale, uid: 'i-neg', number: 'INV-0101', items: [{ product_uid: 'p-1', name: 'Rice', quantity: 2, price: 5000 }] });
    assert.equal(await stock(), -2, 'phone A sold 2 below zero');
    // Phone B has not received that sale (still shows 0) and changes the price.
    await push('product', 'update', { uid: 'p-1', name: 'Rice', stock: 0, sale_price: 5500, _stockDelta: 0, originDevice: 'phone-b' });
    assert.equal(await stock(), -2, 'B\'s stale 0 must not replace -2');
    // A stock adjustment sends the change.
    await push('product', 'update', { uid: 'p-1', name: 'Rice', stock: 5, _stockDelta: 5, originDevice: 'phone-b' });
    assert.equal(await stock(), 3);
    // A physical count sends the exact figure.
    await push('product', 'update', { uid: 'p-1', name: 'Rice', stock: 12, _stockDelta: 2, _stockSet: 12, originDevice: 'phone-b' });
    assert.equal(await stock(), 12);
  });
});
