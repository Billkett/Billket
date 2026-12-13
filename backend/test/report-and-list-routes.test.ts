import test from 'node:test';
import assert from 'node:assert/strict';
import { app } from '../src/server.js';
import { givePlan } from './plan-helper.js';

const auth = (token: string) => ({ authorization: `Bearer ${token}` });

test('Reports, Home, reminders and the sales list are built on the server', async (t) => {
  const email = `reports-${Date.now()}@example.com`;
  const reg = await app.inject({
    method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': '10.42.0.7' },
    payload: { name: 'Report Shop', email, password: 'owner-password-1', businessName: 'Report Shop' },
  });
  assert.equal(reg.statusCode, 201, reg.body);
  const token = reg.json().token as string;
  const biz = (await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(token) })).json()[0];
  await givePlan(biz.id);
  const headers = { ...auth(token), 'x-business-id': biz.id };
  let seq = 0;
  const push = (entity: string, op: string, payload: Record<string, any>) => app.inject({
    method: 'POST', url: '/api/v1/sync/push', headers,
    payload: { items: [{ businessId: biz.id, entity, entityId: payload.uid, op, idempotencyKey: `r${++seq}`, payload: JSON.stringify(payload) }] },
  });
  const get = async (url: string) => { const res = await app.inject({ method: 'GET', url, headers }); assert.equal(res.statusCode, 200, `${url}: ${res.body}`); return res.json(); };

  assert.equal((await push('customer', 'create', { uid: 'c-1', name: 'Ravi Stores', phone: '9876543210' })).statusCode, 202);
  assert.equal((await push('product', 'create', { uid: 'p-1', name: 'Rice', stock: 100, sale_price: 5000 })).statusCode, 202);
  for (let i = 1; i <= 60; i++) {
    const total = 1000 * i;
    const res = await push('invoice', 'create', {
      uid: `i-${i}`, number: `INV-${String(i).padStart(4, '0')}`, customer_uid: 'c-1', customer_name: 'Ravi Stores',
      date: `2026-11-${String(1 + (i % 28)).padStart(2, '0')}`, due_date: i === 5 ? '2026-12-10' : undefined,
      total, taxable: total, amount_paid: i % 2 === 0 ? total : 0, status: i % 2 === 0 ? 'Paid' : 'Unpaid',
      items: [{ product_uid: 'p-1', name: 'Rice', quantity: 1, price: total }],
    });
    assert.equal(res.statusCode, 202, res.body);
  }

  await t.test('the sales list comes 50 at a time, newest first, with totals for every bill', async () => {
    const first = await get('/api/v1/lists/invoices?offset=0&limit=50');
    assert.equal(first.items.length, 50);
    assert.equal(first.total, 60);
    assert.equal(first.nextOffset, 50);
    assert.equal(first.summary.count, 60);
    assert.equal(first.summary.totalValue, (60 * 61 / 2) * 1000);
    assert.ok(first.items[0].date >= first.items[49].date, 'newest first');
    assert.ok(first.items.every((row: any) => Array.isArray(row.items) && row.items.length === 1), 'each bill carries its lines');
    const second = await get('/api/v1/lists/invoices?offset=50&limit=50');
    assert.equal(second.items.length, 10);
    assert.equal(second.nextOffset, null);
    const ids = new Set([...first.items, ...second.items].map((row: any) => row.id));
    assert.equal(ids.size, 60, 'no bill repeated or missing across pages');
  });

  await t.test('search and status filter run on the server', async () => {
    const found = await get('/api/v1/lists/invoices?q=INV-0007');
    assert.deepEqual(found.items.map((row: any) => row.number), ['INV-0007']);
    const unpaid = await get('/api/v1/lists/invoices?status=unpaid&limit=200');
    assert.equal(unpaid.total, 30);
    assert.ok(unpaid.items.every((row: any) => row.status.toLowerCase() === 'unpaid'));
    assert.equal((await app.inject({ method: 'GET', url: '/api/v1/lists/invoices?limit=5000', headers })).statusCode, 400);
  });

  await t.test('a later receipt shows on the bill, and the cache refreshes after the save', async () => {
    const before = await get('/api/v1/lists/invoices?q=INV-0001');
    assert.equal(before.items[0].status, 'Unpaid');
    assert.equal((await push('payment', 'create', { uid: 'pay-1', party_type: 'customer', party_uid: 'c-1', amount: 1000, date: '2026-11-20', mode: 'Cash', type: 'in',
      allocations: [{ invoice_uid: 'i-1', invoice_number: 'INV-0001', amount: 1000 }] })).statusCode, 202);
    const after = await get('/api/v1/lists/invoices?q=INV-0001');
    assert.equal(after.items[0].status, 'Paid');
  });

  await t.test('invoice numbers come without the bills', async () => {
    const { numbers } = await get('/api/v1/lists/invoice-numbers');
    assert.equal(numbers.length, 60);
    assert.deepEqual(Object.keys(numbers[0]).sort(), ['id', 'number']);
  });

  await t.test('Home figures', async () => {
    const home = await get('/api/v1/reports/dashboard');
    assert.equal(home.latestInvoices.length, 5);
    assert.equal(home.customers, 1);
    assert.equal(home.activeProducts, 1);
    assert.deepEqual(Object.keys(home.snapshots).sort(), ['month', 'today', 'week', 'year']);
    assert.equal(home.months.length, 6);
    // The phone app's Home figures: sales/purchases/expenses with change pills, to collect / to pay.
    assert.deepEqual(Object.keys(home.home).sort(), ['month', 'today', 'week', 'year']);
    assert.equal(typeof home.home.month.trends.sales.formatted, 'string');
    assert.equal(typeof home.home.year.profit, 'number');
    assert.equal(home.home.year.salesHistory.length, 12);
    assert.equal(typeof home.toCollect.total, 'number');
    assert.equal(typeof home.toPay.partyCount, 'number');
  });

  await t.test('a customer deleted on a phone leaves the lists, as on the phones', async () => {
    assert.equal((await push('customer', 'create', { uid: 'c-dup', name: 'Copy Stores', phone: '9000000001' })).statusCode, 202);
    assert.ok((await get('/api/v1/customers')).some((row: any) => row.name === 'Copy Stores'));
    assert.equal((await push('customer', 'delete', { uid: 'c-dup' })).statusCode, 202);
    const names = (await get('/api/v1/customers')).map((row: any) => row.name);
    assert.ok(!names.includes('Copy Stores'), 'deleted customer still listed');
    assert.ok(names.includes('Ravi Stores'));
    assert.equal((await get('/api/v1/reports/dashboard')).customers, 1);
  });

  await t.test('every report answers, and dated reports need a period', async () => {
    const range = 'from=2026-11-01&to=2026-11-30';
    for (const id of ['pl', 'cashflow', 'sales', 'billprofit', 'daybook', 'party', 'gstr1', 'gstr3b', 'gstr2b', 'hsn', 'tally']) await get(`/api/v1/reports/${id}?${range}`);
    for (const id of ['balance', 'stock']) await get(`/api/v1/reports/${id}`);
    const pl = await get(`/api/v1/reports/pl?${range}`);
    assert.equal(pl.grossSales, (60 * 61 / 2) * 1000);
    const party = await get(`/api/v1/reports/party?${range}&partyType=customer`);
    assert.equal(party.party.name, 'Ravi Stores');
    assert.equal((await app.inject({ method: 'GET', url: '/api/v1/reports/pl', headers })).statusCode, 400);
    assert.equal((await app.inject({ method: 'GET', url: '/api/v1/reports/nope?from=2026-11-01&to=2026-11-30', headers })).statusCode, 404);
  });

  await t.test('reminders list bills due soon', async () => {
    const reminders = await get('/api/v1/reports/reminders?today=2026-12-08&expiry=0');
    assert.equal(reminders.items.length, 1);
    assert.equal(reminders.items[0].invoice.number, 'INV-0005');
    assert.equal(reminders.items[0].customer.phone, '9876543210');
  });

  await t.test('settings log returns only settings records', async () => {
    await push('txn_app_lock', 'create', { uid: 'lock-1', pin_hash: 'abc' });
    const { changes } = await get('/api/v1/lists/settings-log');
    assert.deepEqual(changes.map((change: any) => change.entity), ['txn_app_lock']);
  });

  await t.test('another account cannot read this business', async () => {
    const other = await app.inject({
      method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': '10.42.0.8' },
      payload: { name: 'Other', email: `other-${Date.now()}@example.com`, password: 'owner-password-1', businessName: 'Other' },
    });
    const otherHeaders = { ...auth(other.json().token), 'x-business-id': biz.id };
    for (const url of ['/api/v1/lists/invoices', '/api/v1/reports/dashboard', '/api/v1/reports/pl?from=2026-11-01&to=2026-11-30', '/api/v1/lists/settings-log']) {
      const res = await app.inject({ method: 'GET', url, headers: otherHeaders });
      assert.ok(res.statusCode === 403 || res.statusCode === 404, `${url} gave ${res.statusCode}`);
    }
  });
});
