import test from 'node:test';
import assert from 'node:assert/strict';
import { app } from '../src/server.js';
import { prisma } from '../src/services/db.js';
import { backfillStaffAccounts, findStaffForLogin } from '../src/services/sync.js';
import { calculateUpgradeQuote } from '../src/services/subscriptionService.js';
import { accountLoginLimiter, userLoginLimiter } from '../src/lib/rate_limiter.js';

const auth = (token: string) => ({ authorization: `Bearer ${token}` });

async function register(tag: string) {
  const email = `${tag}-${Date.now()}-${Math.random().toString(36).slice(2, 7)}@example.com`;
  const reg = await app.inject({
    method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': '10.20.0.1' },
    payload: { name: 'Owner', email, password: 'owner-password-1', businessName: `Shop ${tag}` },
  });
  assert.equal(reg.statusCode, 201, reg.body);
  const bizId = (await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(reg.json().token) })).json()[0].id;
  return { email, bizId };
}
const login = async (email: string) => {
  await accountLoginLimiter.reset();
  await userLoginLimiter.reset();
  const res = await app.inject({
    method: 'POST', url: '/api/v1/auth/login', headers: { 'x-real-ip': `10.20.1.${Math.floor(Math.random() * 200)}` },
    payload: { email, password: 'owner-password-1' },
  });
  assert.equal(res.statusCode, 200, res.body);
  return res.json().token as string;
};
const refresh = (token: string) => app.inject({ method: 'POST', url: '/api/v1/auth/refresh', headers: auth(token), payload: { token } });

test('Free / Starter: one phone at a time; Silver: many phones', async (t) => {
  await t.test('free plan: signing in on phone 2 signs phone 1 out with a clear reason', async () => {
    const { email } = await register('free1');
    const phone1 = await login(email);
    const phone2 = await login(email);
    const p1 = await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(phone1) });
    assert.equal(p1.statusCode, 401);
    const r1 = await refresh(phone1);
    assert.equal(r1.statusCode, 401);
    assert.equal(r1.json().code, 'SIGNED_IN_ELSEWHERE');
    assert.match(r1.json().error, /another phone/);
    assert.equal((await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(phone2) })).statusCode, 200);
  });

  await t.test('silver plan: both phones stay signed in', async () => {
    const { email, bizId } = await register('silver1');
    await prisma.business.update({
      where: { id: bizId },
      data: { subscriptionTier: 'silver', subscriptionStatus: 'active', subscriptionExpiresAt: new Date(Date.now() + 86400000 * 200) },
    });
    const phone1 = await login(email);
    const phone2 = await login(email);
    assert.equal((await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(phone1) })).statusCode, 200);
    assert.equal((await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(phone2) })).statusCode, 200);
  });

  await t.test('the Play test store (phone 9999999999) is never limited', async () => {
    const { email, bizId } = await register('demo1');
    await prisma.business.update({ where: { id: bizId }, data: { phone: '9999999999' } });
    const phone1 = await login(email);
    await login(email);
    assert.equal((await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(phone1) })).statusCode, 200);
  });

  await t.test('naming a shop "Billket Superstore" gives no test-store rights', async () => {
    const { email, bizId } = await register('demo2');
    await prisma.business.update({ where: { id: bizId }, data: { name: 'Billket Superstore' } });
    const phone1 = await login(email);
    await login(email);
    assert.equal((await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(phone1) })).statusCode, 401);
  });
});

test('Upgrade credit is the current plan price (Silver reached by upgrade → Gold credits ₹1499)', async () => {
  const biz = await prisma.business.create({
    data: { name: `Credit ${Date.now()}`, subscriptionTier: 'silver', subscriptionStatus: 'active',
      subscriptionExpiresAt: new Date(Date.now() + 86400000 * 300) },
  });
  await prisma.subscriptionOrder.create({
    data: { orderId: `order_up_${Date.now()}`, businessId: biz.id, tier: 'silver', amount: 92000, currency: 'INR', status: 'paid', paidAt: new Date() },
  });
  const q = await calculateUpgradeQuote(biz.id, 'gold');
  assert.equal(q.creditInInr, 1499);
  assert.equal(q.baseInInr, 1500);
  assert.equal(q.netPayableInInr, 1770, '₹1500 + 18% GST');
  const down = await calculateUpgradeQuote(biz.id, 'starter');
  assert.equal(down.creditInInr, 0, 'lower plan: allowed, full price, no credit');
  assert.equal(down.netPayableInInr, 942.82, 'new Starter ₹799 + 18% GST');
});

test('Existing staff (added before staff sign-in) get sign-in records from the sync history', async () => {
  const { bizId } = await register('staffbf');
  const phone = `97${String(Date.now()).slice(-8)}`;
  const removedPhone = `96${String(Date.now()).slice(-8)}`;
  const item = (entityId: string, op: string, payload: object, ms: number) => prisma.syncQueueItem.create({
    data: { businessId: bizId, entity: 'staff', entityId, op, payload: JSON.stringify(payload), status: 'synced', createdAt: new Date(Date.now() - ms) } as any,
  });
  // Old history written by an older server that had no StaffAccount table.
  await item('1', 'create', { uid: 'old-s1', name: 'Ravi', phone, role: 'cashier', pin: '2468', is_active: 1 }, 50000);
  await item('1', 'upsert', { uid: 'old-s1', name: 'Ravi', phone, role: 'salesman', pin: '2468', is_active: 1 }, 40000);
  await item('2', 'create', { uid: 'old-s2', name: 'Gone', phone: removedPhone, role: 'cashier', pin: '1111', is_active: 1 }, 30000);
  await item('2', 'delete', { uid: 'old-s2', name: 'Gone', phone: removedPhone, is_active: 0 }, 20000);
  await (prisma as any).staffAccount.deleteMany({ where: { businessId: bizId } });

  const r1 = await backfillStaffAccounts(prisma, bizId);
  assert.equal(r1.items, 4);
  assert.equal(r1.created, 1);
  const ravi = await findStaffForLogin(phone, '2468');
  assert.ok(ravi, 'existing staff can sign in');
  assert.equal(ravi!.role, 'salesman', 'latest change wins');
  assert.equal(await findStaffForLogin(removedPhone, '1111'), null, 'removed staff stay removed');

  // Running again changes nothing and does not end Ravi's session.
  const before = await (prisma as any).staffAccount.findFirst({ where: { businessId: bizId, phone } });
  await backfillStaffAccounts(prisma, bizId);
  const after = await (prisma as any).staffAccount.findFirst({ where: { businessId: bizId, phone } });
  assert.equal(after.tokenVersion, before.tokenVersion);

  const res = await app.inject({ method: 'POST', url: '/api/v1/auth/staff/login', headers: { 'x-real-ip': '10.20.9.9' }, payload: { phone, pin: '2468' } });
  assert.equal(res.statusCode, 200, res.body);
});
