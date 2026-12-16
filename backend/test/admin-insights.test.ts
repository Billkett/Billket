import test from 'node:test';
import assert from 'node:assert/strict';
import { app } from '../src/server.js';
import { prisma } from '../src/services/db.js';
import { bucketKeys } from '../src/services/adminInsights.js';

const auth = (token: string) => ({ authorization: `Bearer ${token}` });

test('browsers may PATCH from Billket sites, and only from them', async () => {
  const preflight = (origin: string) => app.inject({ method: 'OPTIONS', url: '/api/v1/admin/businesses/x/subscription', headers: { origin, 'access-control-request-method': 'PATCH', 'access-control-request-headers': 'authorization,content-type' } });
  const ok = await preflight('https://www.billket.com');
  assert.match(String(ok.headers['access-control-allow-methods']), /PATCH/);
  assert.equal(ok.headers['access-control-allow-origin'], 'https://www.billket.com');
  const bad = await preflight('https://evil.example');
  assert.notEqual(bad.headers['access-control-allow-origin'], 'https://evil.example');
});

test('chart buckets: one per day, one per week for long ranges', () => {
  const to = new Date('2026-12-16T12:00:00Z');
  const daily = bucketKeys(new Date('2026-12-10T00:00:00Z'), to, 7);
  assert.deepEqual(daily.keys, ['2026-12-10', '2026-12-11', '2026-12-12', '2026-12-13', '2026-12-14', '2026-12-15', '2026-12-16']);
  const weekly = bucketKeys(new Date('2026-09-01T00:00:00Z'), to, 365);
  assert.ok(weekly.keys.length < 20 && weekly.keys.every((k) => new Date(`${k}T00:00:00Z`).getUTCDay() === 1), 'weeks start on Monday');
  assert.equal(weekly.keyOf(new Date('2026-12-16T05:00:00Z')), '2026-12-14');
});

test('admin panel pages: dashboard, payments, renewals, referrals, shop profile, notes, plan change', async (t) => {
  const stamp = Date.now();
  const mk = async (name: string, ip: string) => {
    const res = await app.inject({ method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': ip }, payload: { name: `${name} Owner`, email: `${name.toLowerCase().replace(/\W/g, '')}-${stamp}@example.com`, password: 'owner-password-1', businessName: `${name} ${stamp}` } });
    assert.equal(res.statusCode, 201, res.body);
    const biz = (await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(res.json().token) })).json()[0];
    return { token: res.json().token as string, id: biz.id as string };
  };
  const a = await mk('Alpha', '10.55.0.1'), b = await mk('Beta', '10.55.0.2'), c = await mk('Gamma', '10.55.0.3');
  const soon = new Date(Date.now() + 5 * 86_400_000), later = new Date(Date.now() + 200 * 86_400_000), lapsed = new Date(Date.now() - 4 * 86_400_000);
  await prisma.business.update({ where: { id: a.id }, data: { subscriptionTier: 'gold', subscriptionExpiresAt: soon, referredBy: 'Ramesh K', state: 'Karnataka', nicPassword: 'enc:secret', phone: '9000000001' } });
  await prisma.business.update({ where: { id: b.id }, data: { subscriptionTier: 'silver', subscriptionExpiresAt: later, referredBy: ' ramesh k ' } });
  await prisma.business.update({ where: { id: c.id }, data: { subscriptionTier: 'starter', subscriptionExpiresAt: lapsed } });
  for (const [biz, amount, n] of [[a.id, 236000, 1], [b.id, 118000, 2], [c.id, 59000, 3]] as const) {
    await prisma.subscriptionOrder.create({ data: { businessId: biz, orderId: `ord_ins_${stamp}_${n}`, tier: 'x', amount, status: 'paid', paymentId: `pay_ins_${stamp}_${n}`, paidAt: new Date(Date.now() - n * 86_400_000) } });
  }
  await prisma.subscriptionOrder.create({ data: { businessId: a.id, orderId: `ord_ins_${stamp}_f`, tier: 'gold', amount: 100, status: 'failed' } });
  await prisma.deviceSyncStatus.create({ data: { businessId: a.id, deviceId: `device-${stamp}-1`, deviceName: 'Counter 1', platform: 'android', appVersion: '1.0.25' } });

  await prisma.user.create({ data: { name: 'Insight Admin', email: `insight-${stamp}@example.com`, passwordHash: 'x', role: 'admin' } }).catch(() => undefined);
  await app.inject({ method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': '10.55.0.9' }, payload: { name: 'Insight Admin', email: `insightadm-${stamp}@example.com`, password: 'owner-password-1', businessName: 'Admin Co' } });
  await prisma.user.update({ where: { email: `insightadm-${stamp}@example.com` }, data: { role: 'admin' } });
  const login = await app.inject({ method: 'POST', url: '/api/v1/admin/login', headers: { 'x-real-ip': '10.55.0.10' }, payload: { email: `insightadm-${stamp}@example.com`, password: 'owner-password-1' } });
  assert.equal(login.statusCode, 200, login.body);
  const admin = auth(login.json().token);
  const get = async (url: string) => { const r = await app.inject({ method: 'GET', url, headers: admin }); assert.equal(r.statusCode, 200, `${url}: ${r.body}`); return r.json(); };

  await t.test('every page needs an administrator', async () => {
    for (const url of ['/api/v1/admin/insights/dashboard', '/api/v1/admin/insights/payments', '/api/v1/admin/insights/renewals', '/api/v1/admin/insights/referrals', `/api/v1/admin/shops/${a.id}/profile`, '/api/v1/admin/insights/export/payments.xlsx']) {
      assert.equal((await app.inject({ method: 'GET', url, headers: auth(a.token) })).statusCode, 403, url);
    }
    assert.equal((await app.inject({ method: 'POST', url: `/api/v1/admin/shops/${a.id}/notes`, headers: auth(a.token), payload: { text: 'x' } })).statusCode, 403);
  });

  await t.test('dashboard: new sign-ups, revenue, plan mix and a chart series', async () => {
    const d = await get('/api/v1/admin/insights/dashboard?days=30');
    assert.equal(d.days, 30);
    assert.ok(d.kpis.signups.value >= 3);
    assert.ok(d.kpis.revenueInPaise.value >= 236000 + 118000 + 59000);
    assert.ok(d.kpis.paidActive >= 2 && d.kpis.expired >= 1);
    assert.ok(d.kpis.renewalsDue30 >= 1);
    assert.ok(d.kpis.activeShops7d >= 1);
    assert.ok(d.series.length >= 30 && d.series.every((p: any) => typeof p.date === 'string'));
    assert.equal(d.series.reduce((sum: number, p: any) => sum + p.revenueInPaise, 0), d.kpis.revenueInPaise.value, 'the chart adds up to the headline');
    assert.ok(d.planMix.some((p: any) => p.tier === 'gold'));
    assert.ok(d.topStates.some((s: any) => s.state === 'Karnataka'));
    assert.equal((await get('/api/v1/admin/insights/dashboard?days=5')).days, 30, 'an unknown range falls back to 30 days');
  });

  await t.test('payments: filter, search and totals', async () => {
    const all = await get(`/api/v1/admin/insights/payments?q=${stamp}`);
    assert.ok(all.total >= 4);
    const failed = await get(`/api/v1/admin/insights/payments?status=failed&q=Alpha ${stamp}`);
    assert.equal(failed.total, 1);
    assert.equal(failed.rows[0].businessName, `Alpha ${stamp}`);
    assert.ok(all.summary.some((s: any) => s.status === 'paid' && s.amountInPaise >= 413000));
    assert.equal((await app.inject({ method: 'GET', url: '/api/v1/admin/insights/payments?status=bogus', headers: admin })).statusCode, 400);
  });

  await t.test('renewals: ending soon and just lapsed, soonest first', async () => {
    const r = await get('/api/v1/admin/insights/renewals?days=30');
    const mine = r.rows.filter((row: any) => [a.id, b.id, c.id].includes(row.businessId));
    assert.deepEqual(mine.map((row: any) => row.businessId), [c.id, a.id], 'lapsed first, then the one ending in 5 days; the one ending in 200 days is not listed');
    assert.equal(mine[0].overdue, true);
    assert.ok(mine[1].daysLeft >= 4 && mine[1].daysLeft <= 5);
    assert.ok(r.overdue >= 1 && r.upcoming >= 1);
  });

  await t.test('referrals: the same person spelled differently is one referrer', async () => {
    const r = await get('/api/v1/admin/insights/referrals');
    const ramesh = r.rows.find((row: any) => row.referrer.trim().toLowerCase() === 'ramesh k');
    assert.ok(ramesh);
    assert.ok(ramesh.shops >= 2 && ramesh.paying >= 2);
    assert.ok(ramesh.revenueInPaise >= 236000 + 118000);
  });

  await t.test('shop profile has orders, devices and counts, and never the portal password', async () => {
    const p = await get(`/api/v1/admin/shops/${a.id}/profile`);
    assert.equal(p.business.name, `Alpha ${stamp}`);
    assert.equal(p.payState, 'paid');
    assert.equal(p.orders.length, 2);
    assert.equal(p.devices[0].deviceName, 'Counter 1');
    assert.equal(typeof p.counts.invoices, 'number');
    assert.ok(!JSON.stringify(p).includes('enc:secret'), 'portal password never leaves the server');
    assert.equal((await app.inject({ method: 'GET', url: '/api/v1/admin/shops/nope/profile', headers: admin })).statusCode, 404);
    assert.ok(await prisma.auditLog.findFirst({ where: { action: 'ADMIN_VIEW_SHOP', businessId: a.id } }), 'looking at a shop is logged');
  });

  await t.test('notes are saved with the author and shown on the profile', async () => {
    const res = await app.inject({ method: 'POST', url: `/api/v1/admin/shops/${a.id}/notes`, headers: admin, payload: { text: '  Called, wants Platinum next month  ' } });
    assert.equal(res.statusCode, 201, res.body);
    assert.equal(res.json().text, 'Called, wants Platinum next month');
    assert.equal((await app.inject({ method: 'POST', url: `/api/v1/admin/shops/${a.id}/notes`, headers: admin, payload: { text: '   ' } })).statusCode, 400);
    assert.equal((await app.inject({ method: 'POST', url: '/api/v1/admin/shops/nope/notes', headers: admin, payload: { text: 'x' } })).statusCode, 404);
    assert.equal((await get(`/api/v1/admin/shops/${a.id}/profile`)).notes[0].text, 'Called, wants Platinum next month');
  });

  await t.test('changing a plan needs a real plan name and a reason, and the reason is logged', async () => {
    const patch = (payload: any) => app.inject({ method: 'PATCH', url: `/api/v1/admin/businesses/${c.id}/subscription`, headers: admin, payload });
    assert.equal((await patch({ tier: 'gold' })).statusCode, 400, 'no reason');
    assert.equal((await patch({ tier: 'platinum', reason: 'test' })).statusCode, 400, 'a plan that does not exist');
    const ok = await patch({ tier: 'gold', expiresAt: new Date(Date.now() + 90 * 86_400_000).toISOString(), reason: 'Paid by bank transfer, ref 123' });
    assert.equal(ok.statusCode, 200, ok.body);
    assert.equal(ok.json().subscriptionTier, 'gold');
    assert.ok(await prisma.auditLog.findFirst({ where: { businessId: c.id, action: 'ADMIN_PLAN_CHANGE_REASON', after: 'Paid by bank transfer, ref 123' } }));
  });

  await t.test('exports are real Excel files', async () => {
    for (const kind of ['payments', 'renewals', 'referrals']) {
      const res = await app.inject({ method: 'GET', url: `/api/v1/admin/insights/export/${kind}.xlsx`, headers: admin });
      assert.equal(res.statusCode, 200, kind);
      assert.equal(res.rawPayload.subarray(0, 2).toString(), 'PK');
      assert.match(String(res.headers['content-disposition']), new RegExp(`billket-${kind}-\\d{4}-\\d{2}-\\d{2}\\.xlsx`));
    }
    assert.equal((await app.inject({ method: 'GET', url: '/api/v1/admin/insights/export/secrets.xlsx', headers: admin })).statusCode, 404);
  });
});
