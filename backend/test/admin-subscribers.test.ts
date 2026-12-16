import test from 'node:test';
import assert from 'node:assert/strict';
import { app } from '../src/server.js';
import { prisma } from '../src/services/db.js';
import { normalizeAdminPrefix, rewriteAdminUrl, parseAllowedIps } from '../src/lib/adminPath.js';
import { payStateOf } from '../src/services/adminReports.js';
import { issueInvoiceForOrder, emailInvoice, financialYear, isValidGstin, invoiceHtml } from '../src/services/subscriptionInvoice.js';

const auth = (token: string) => ({ authorization: `Bearer ${token}` });

test('the hidden admin address is only a path rewrite, and the old one goes dark', () => {
  assert.equal(normalizeAdminPrefix('/ops/76299/'), 'ops/76299');
  assert.equal(normalizeAdminPrefix('admin'), '', 'the usual name is never a hidden name');
  assert.equal(normalizeAdminPrefix('../x'), '');
  assert.equal(normalizeAdminPrefix(''), '');
  assert.deepEqual(rewriteAdminUrl('/api/v1/ops/76299/subscribers?pay=paid', 'ops/76299'), { url: '/api/v1/admin/subscribers?pay=paid', viaHidden: true });
  assert.deepEqual(rewriteAdminUrl('/api/v1/admin/subscribers', 'ops/76299'), { url: '/__not_found__', viaHidden: false });
  assert.deepEqual(rewriteAdminUrl('/admin/', 'ops/76299'), { url: '/__not_found__', viaHidden: false });
  assert.deepEqual(rewriteAdminUrl('/api/v1/invoices', 'ops/76299'), { url: '/api/v1/invoices', viaHidden: false });
  assert.deepEqual(rewriteAdminUrl('/api/v1/admin/x', ''), { url: '/api/v1/admin/x', viaHidden: false }, 'unset: nothing changes');
  assert.deepEqual([...parseAllowedIps(' 1.2.3.4, 5.6.7.8 ,')], ['1.2.3.4', '5.6.7.8']);
});

test('free, paid and expired are told apart', () => {
  const now = new Date('2026-12-16T00:00:00Z');
  assert.equal(payStateOf('free', null, now), 'free');
  assert.equal(payStateOf('free', new Date('2030-01-01'), now), 'free');
  assert.equal(payStateOf('gold', new Date('2027-01-01'), now), 'paid');
  assert.equal(payStateOf('gold', new Date('2026-01-01'), now), 'expired');
  assert.equal(payStateOf('silver', null, now), 'expired');
});

test('GST numbers and the Indian financial year', () => {
  assert.equal(isValidGstin('29ABCDE1234F1Z5'), true);
  assert.equal(isValidGstin('29abcde1234f1z5'), false, 'checked after upper-casing by the caller');
  assert.equal(isValidGstin('NOTAGSTIN'), false);
  assert.equal(financialYear(new Date('2026-12-16T00:00:00Z')), '2026-27');
  assert.equal(financialYear(new Date('2027-03-31T00:00:00Z')), '2026-27');
  assert.equal(financialYear(new Date('2027-04-01T00:00:00Z')), '2027-28');
});

test('a paid order gets one numbered invoice; admin lists, filters, exports and resends', async (t) => {
  const stamp = Date.now();
  const owner = await app.inject({ method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': '10.77.0.1' },
    payload: { name: 'Paying Owner', email: `payer-${stamp}@example.com`, password: 'owner-password-1', businessName: `Paying Shop ${stamp}` } });
  assert.equal(owner.statusCode, 201, owner.body);
  const ownerToken = owner.json().token as string;
  const biz = (await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(ownerToken) })).json()[0];
  await prisma.business.update({ where: { id: biz.id }, data: { subscriptionTier: 'gold', subscriptionExpiresAt: new Date(Date.now() + 86_400_000 * 300), gstin: '29ABCDE1234F1Z5', referredBy: 'Ramesh K' } });
  const order = await prisma.subscriptionOrder.create({ data: {
    businessId: biz.id, orderId: `order_${stamp}`, tier: 'gold', amount: 118000, status: 'paid', paymentId: `pay_${stamp}`, paidAt: new Date('2026-12-16T05:00:00Z'),
    customerGstin: '29ABCDE1234F1Z5', referredBy: 'Ramesh K', notes: JSON.stringify({ planName: 'Gold', baseInPaise: 100000, gstInPaise: 18000, gstRatePercent: 18 }) } });

  const first = await issueInvoiceForOrder(order.orderId);
  assert.ok(first);
  assert.match(first!.number, /^BLK\/2026-27\/\d{5}$/);
  assert.equal(first!.totalInPaise, 118000);
  assert.equal(first!.gstInPaise, 18000);
  assert.equal(first!.customerGstin, '29ABCDE1234F1Z5');
  const again = await issueInvoiceForOrder(order.orderId);
  assert.equal(again!.id, first!.id, 'asking twice never makes a second invoice');
  assert.equal(await prisma.subscriptionInvoice.count({ where: { orderId: order.id } }), 1);

  const unpaid = await prisma.subscriptionOrder.create({ data: { businessId: biz.id, orderId: `order_u_${stamp}`, tier: 'gold', amount: 1, status: 'created' } });
  assert.equal(await issueInvoiceForOrder(unpaid.orderId), null, 'an unpaid order gets no invoice');

  assert.equal(await emailInvoice(first!.id), 'not_configured', 'no mail server set up: recorded, nothing sent, nothing breaks');
  assert.equal((await prisma.subscriptionInvoice.findUnique({ where: { id: first!.id } }))!.emailStatus, 'not_configured');
  assert.match(invoiceHtml(first!), /Tax invoice BLK\/2026-27\//);

  const admin = await app.inject({ method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': '10.77.0.2' },
    payload: { name: 'Admin', email: `adm-${stamp}@example.com`, password: 'owner-password-1', businessName: 'Admin Shop' } });
  await prisma.user.update({ where: { email: `adm-${stamp}@example.com` }, data: { role: 'admin' } });
  const login = await app.inject({ method: 'POST', url: '/api/v1/admin/login', headers: { 'x-real-ip': '10.77.0.3' }, payload: { email: `adm-${stamp}@example.com`, password: 'owner-password-1' } });
  assert.equal(login.statusCode, 200, login.body);
  const adminToken = login.json().token as string;
  void admin;

  await t.test('only an admin may look', async () => {
    assert.equal((await app.inject({ method: 'GET', url: '/api/v1/admin/subscribers/stats', headers: auth(ownerToken) })).statusCode, 403);
    assert.equal((await app.inject({ method: 'GET', url: '/api/v1/admin/subscribers/export.xlsx', headers: auth(ownerToken) })).statusCode, 403);
    assert.equal((await app.inject({ method: 'GET', url: '/api/v1/admin/subscribers/stats' })).statusCode, 401);
  });

  await t.test('totals, tiers, GST numbers, paid and unpaid', async () => {
    const res = await app.inject({ method: 'GET', url: '/api/v1/admin/subscribers/stats', headers: auth(adminToken) });
    assert.equal(res.statusCode, 200, res.body);
    const stats = res.json();
    assert.ok(stats.totalSubscribers >= 2);
    assert.ok(stats.paidActive >= 1);
    assert.ok(stats.withGstNumber >= 1);
    assert.ok(stats.referred >= 1);
    assert.ok(stats.byTier.some((row: any) => row.tier === 'gold'));
    assert.ok(stats.payments.paid >= 1 && stats.payments.created >= 1);
    assert.ok(stats.payments.revenueInPaise >= 118000);
    assert.equal(stats.freeUsers + stats.paidActive + stats.paidExpired, stats.totalSubscribers);
  });

  await t.test('the list filters by plan, payment state, GST and search', async () => {
    const get = async (q: string) => (await app.inject({ method: 'GET', url: `/api/v1/admin/subscribers?${q}`, headers: auth(adminToken) })).json();
    const paid = await get(`pay=paid&q=Paying Shop ${stamp}`);
    assert.equal(paid.total, 1);
    const row = paid.rows[0];
    assert.equal(row.businessName, `Paying Shop ${stamp}`);
    assert.equal(row.payState, 'paid');
    assert.equal(row.gstin, '29ABCDE1234F1Z5');
    assert.equal(row.referredBy, 'Ramesh K');
    assert.equal(row.invoiceNumber, first!.number);
    assert.equal(row.lastPaymentPaise, 118000, 'money and invoice come from the last PAID order');
    assert.equal(row.lastPaymentStatus, 'created', 'while the status shows the latest attempt');
    assert.equal((await get(`pay=free&q=Paying Shop ${stamp}`)).total, 0);
    assert.equal((await get(`hasGst=1&q=Paying Shop ${stamp}`)).total, 1);
    assert.equal((await get(`tier=gold&q=Paying Shop ${stamp}`)).total, 1);
    assert.equal((await app.inject({ method: 'GET', url: '/api/v1/admin/subscribers?pay=bogus', headers: auth(adminToken) })).statusCode, 400);
  });

  await t.test('the Excel file is a real xlsx with the same rows', async () => {
    const res = await app.inject({ method: 'GET', url: `/api/v1/admin/subscribers/export.xlsx?q=Paying Shop ${stamp}`, headers: auth(adminToken) });
    assert.equal(res.statusCode, 200);
    assert.match(String(res.headers['content-type']), /spreadsheetml\.sheet/);
    assert.match(String(res.headers['content-disposition']), /billket-subscribers-\d{4}-\d{2}-\d{2}\.xlsx/);
    const bytes = res.rawPayload;
    assert.equal(bytes.subarray(0, 2).toString(), 'PK', 'a zip container');
    const text = bytes.toString('latin1');
    assert.ok(text.includes(`Paying Shop ${stamp}`) && text.includes('29ABCDE1234F1Z5') && text.includes('Ramesh K') && text.includes('Payment status'));
    assert.ok(await prisma.auditLog.findFirst({ where: { action: 'ADMIN_EXPORT_SUBSCRIBERS' } }), 'every export is logged');
  });

  await t.test('resending an invoice is logged', async () => {
    const res = await app.inject({ method: 'POST', url: `/api/v1/admin/subscription-invoices/${first!.id}/resend`, headers: auth(adminToken) });
    assert.equal(res.statusCode, 200);
    assert.equal(res.json().outcome, 'not_configured');
    assert.ok(await prisma.auditLog.findFirst({ where: { action: 'ADMIN_RESEND_INVOICE', entityId: first!.id } }));
  });
});
