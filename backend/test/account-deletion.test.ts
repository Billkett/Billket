import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { app } from '../src/server.js';
import { givePlan } from './plan-helper.js';
import { prisma } from '../src/services/db.js';
import { signAccessToken } from '../src/lib/jwt.js';
import { accountLoginLimiter, otpVerifyLimiter, registerLimiter } from '../src/lib/rate_limiter.js';
import { BUSINESS_SCOPED_MODELS, retainUntilFor, subjectHash, purgeExpiredRetainedRecords } from '../src/services/accountDeletion.js';

const auth = (token: string) => ({ authorization: `Bearer ${token}` });
const db = prisma as any;

async function register(label: string, ip: string) {
  await registerLimiter.reset();
  const email = `${label}-${Date.now()}-${Math.round(Math.random() * 1e6)}@example.com`;
  const reg = await app.inject({
    method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': ip },
    payload: { name: `${label} Owner`, email, password: 'owner-password-1', businessName: `${label} Mart` },
  });
  assert.equal(reg.statusCode, 201, reg.body);
  const token = reg.json().token as string;
  const list = await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(token) });
  const bizId = list.json()[0].id as string;
  const user = await prisma.user.findUniqueOrThrow({ where: { email: email.toLowerCase() } });
  return { email: user.email, token, bizId, userId: user.id, tokenVersion: user.tokenVersion };
}

/** A long-lived session that was refreshed: it carries no recent sign-in time. */
function staleToken(o: { userId: string; email: string; bizId: string; tokenVersion: number }) {
  return signAccessToken({ sub: o.userId, email: o.email, role: 'owner', businessId: o.bizId, tokenVersion: o.tokenVersion });
}

const del = (token: string, payload: Record<string, unknown>) =>
  app.inject({ method: 'DELETE', url: '/api/v1/auth/account', headers: auth(token), payload });

test('Account deletion (privacy)', async (t) => {
  const owner = await register('Deleter', '10.31.0.1');
  const other = await register('Neighbour', '10.31.0.2');
  const staffPhone = `97${String(Date.now()).slice(-8)}`;
  const paidOrderId = `order_del_${Date.now()}`;
  const unpaidOrderId = `order_unpaid_${Date.now()}`;

  await t.test('setup: paid plan, a customer, a bill, a staff sign-in, a phone and a cloud backup', async () => {
    await givePlan(owner.bizId);
    await db.subscriptionOrder.create({
      data: {
        businessId: owner.bizId, orderId: paidOrderId, tier: 'silver', amount: 169900,
        status: 'paid', paymentId: `pay_del_${Date.now()}`, paidAt: new Date('2026-06-15T10:00:00Z'),
      },
    });
    await db.subscriptionOrder.create({
      data: { businessId: owner.bizId, orderId: unpaidOrderId, tier: 'gold', amount: 299900, status: 'created' },
    });
    const customer = await db.customer.create({ data: { businessId: owner.bizId, name: 'Asha Verma', phone: '9811111111' } });
    await db.invoice.create({
      data: { businessId: owner.bizId, customerId: customer.id, customerName: 'Asha Verma', number: 'INV-DEL-1', date: new Date() },
    });
    await db.staffAccount.create({ data: { businessId: owner.bizId, name: 'Ravi', phone: staffPhone, role: 'cashier', pinHash: '$2a$10$abcdefghijklmnopqrstuv' } });
    await db.invoiceSeries.create({ data: { businessId: owner.bizId, deviceId: 'phone-1', code: '' } });
    await db.deviceSyncStatus.create({ data: { businessId: owner.bizId, deviceId: 'phone-1', deviceName: "Ravi's phone" } });
    await db.customer.create({ data: { businessId: other.bizId, name: 'Neighbour Customer' } });
    const dir = path.resolve(process.cwd(), 'backups', 'tenants', owner.bizId);
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(path.join(dir, 'backup.json'), '{}');
  });

  await t.test('preview needs the owner signed in and lists what will go', async () => {
    const anon = await app.inject({ method: 'GET', url: '/api/v1/auth/account/deletion-preview' });
    assert.equal(anon.statusCode, 401);
    const res = await app.inject({ method: 'GET', url: '/api/v1/auth/account/deletion-preview', headers: auth(owner.token) });
    assert.equal(res.statusCode, 200, res.body);
    const body = res.json();
    assert.equal(body.signInMethod, 'password');
    assert.equal(body.recentSignIn, true, 'a fresh sign-in is recent');
    assert.equal(body.businesses.length, 1);
    assert.equal(body.businesses[0].counts.staff, 1);
    assert.equal(body.hasActivePaidPlan, true);
  });

  await t.test('a staff member can never delete the owner account', async () => {
    const pinHash = (await import('../src/lib/crypto.js')).hashPassword;
    await db.staffAccount.update({ where: { businessId_phone: { businessId: owner.bizId, phone: staffPhone } }, data: { pinHash: await pinHash('2468') } });
    await accountLoginLimiter.reset(); await otpVerifyLimiter.reset();
    const login = await app.inject({ method: 'POST', url: '/api/v1/auth/staff/login', headers: { 'x-real-ip': '10.31.0.9' }, payload: { phone: staffPhone, pin: '2468' } });
    assert.equal(login.statusCode, 200, login.body);
    const res = await del(login.json().token, { confirm: 'DELETE' });
    assert.equal(res.statusCode, 403);
    assert.ok(await prisma.user.findUnique({ where: { id: owner.userId } }), 'owner still exists');
  });

  await t.test('typing DELETE is required', async () => {
    const res = await del(owner.token, {});
    assert.equal(res.statusCode, 400);
    assert.equal(res.json().code, 'CONFIRMATION_REQUIRED');
  });

  await t.test('an old or refreshed session must confirm identity again', async () => {
    const stale = staleToken(owner);
    const noProof = await del(stale, { confirm: 'DELETE' });
    assert.equal(noProof.statusCode, 401);
    assert.equal(noProof.json().code, 'REAUTH_REQUIRED');
    assert.equal(noProof.json().signInMethod, 'password');
    const wrong = await del(stale, { confirm: 'DELETE', password: 'not-the-password' });
    assert.equal(wrong.statusCode, 401);
    assert.equal(wrong.json().code, 'INVALID_PASSWORD');
    assert.ok(await prisma.user.findUnique({ where: { id: owner.userId } }));
  });

  await t.test('owner deletes: everything goes, Billket keeps only its own payment record', async () => {
    const res = await del(staleToken(owner), { confirm: 'DELETE', password: 'owner-password-1' });
    assert.equal(res.statusCode, 200, res.body);
    assert.equal(res.json().businessesDeleted, 1);

    assert.equal(await prisma.user.findUnique({ where: { id: owner.userId } }), null);
    assert.equal(await prisma.business.findUnique({ where: { id: owner.bizId } }), null);
    for (const model of BUSINESS_SCOPED_MODELS) {
      const delegate = db[model.charAt(0).toLowerCase() + model.slice(1)];
      const where = model.endsWith('Item') ? {} : { businessId: owner.bizId };
      if (model.endsWith('Item')) continue; // their parents are checked
      assert.equal(await delegate.count({ where }), 0, `${model} rows left behind`);
    }
    assert.equal(fs.existsSync(path.resolve(process.cwd(), 'backups', 'tenants', owner.bizId)), false, 'cloud backup folder removed');

    const kept = await db.retainedPaymentRecord.findMany({ where: { orderId: paidOrderId } });
    assert.equal(kept.length, 1, 'the paid order is kept');
    assert.equal(await db.retainedPaymentRecord.count({ where: { orderId: unpaidOrderId } }), 0, 'an unpaid order is not kept');
    assert.equal(kept[0].buyerGstin, null);
    assert.equal(kept[0].buyerName, null, 'no buyer name without a GSTIN');
    assert.equal(new Date(kept[0].retainUntil).toISOString(), retainUntilFor(new Date('2026-06-15T10:00:00Z')).toISOString());

    const log = await db.privacyRequest.findFirst({ where: { subjectHash: subjectHash(owner.userId) } });
    assert.equal(log.status, 'completed');
    assert.equal(log.userId, null, 'the log does not keep who it was');
    assert.ok(log.retainedPaymentCount >= 1);

    assert.equal(await db.customer.count({ where: { businessId: other.bizId } }), 1, 'another business is untouched');
    assert.ok(await prisma.user.findUnique({ where: { id: other.userId } }));
  });

  await t.test('the deleted account can no longer use its session', async () => {
    const res = await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(owner.token) });
    assert.equal(res.statusCode, 401);
    const again = await del(owner.token, { confirm: 'DELETE' });
    assert.equal(again.statusCode, 401);
  });

  await t.test('Terms acceptance is refused while the Terms are an unpublished draft', async () => {
    const status = await app.inject({ method: 'GET', url: '/api/v1/auth/legal', headers: auth(other.token) });
    assert.equal(status.statusCode, 200);
    assert.equal(status.json().published, false);
    assert.equal(status.json().needsAcceptance, false);
    const accept = await app.inject({ method: 'POST', url: '/api/v1/auth/legal/accept', headers: auth(other.token), payload: { termsVersion: 'draft' } });
    assert.equal(accept.statusCode, 409);
    assert.equal(accept.json().code, 'TERMS_NOT_PUBLISHED');
  });

  await t.test('only administrators can list privacy requests', async () => {
    const res = await app.inject({ method: 'GET', url: '/api/v1/admin/privacy-requests', headers: auth(other.token) });
    assert.ok(res.statusCode === 401 || res.statusCode === 403, `got ${res.statusCode}`);
  });

  await t.test('retained payment records are removed after their retention period', async () => {
    await db.retainedPaymentRecord.create({
      data: { orderId: `order_old_${Date.now()}`, tier: 'starter', amount: 79900, orderedAt: new Date('2010-01-01'), retainUntil: new Date('2019-03-31') },
    });
    assert.ok((await purgeExpiredRetainedRecords()) >= 1);
    assert.equal(await db.retainedPaymentRecord.count({ where: { retainUntil: { lt: new Date() } } }), 0);
  });
});

test('Every table with a businessId is erased on account deletion', () => {
  const schema = fs.readFileSync(path.resolve(process.cwd(), 'prisma', 'schema.prisma'), 'utf8');
  const withBusinessId = new Set<string>();
  let model = '';
  for (const line of schema.split(/\r?\n/)) {
    const m = /^model (\w+) \{/.exec(line);
    if (m) model = m[1];
    if (/^\s+businessId\s+String/.test(line) && model) withBusinessId.add(model);
  }
  const handled = new Set<string>(BUSINESS_SCOPED_MODELS);
  const missing = [...withBusinessId].filter((m) => !handled.has(m));
  assert.deepEqual(missing, [], `add these to BUSINESS_SCOPED_MODELS: ${missing.join(', ')}`);
});

test('Payment records are kept until 8 years after the end of the financial year', () => {
  assert.equal(retainUntilFor(new Date('2026-06-15T00:00:00Z')).toISOString().slice(0, 10), '2035-03-31');
  assert.equal(retainUntilFor(new Date('2027-02-10T00:00:00Z')).toISOString().slice(0, 10), '2035-03-31');
  assert.equal(retainUntilFor(new Date('2027-04-01T00:00:00Z')).toISOString().slice(0, 10), '2036-03-31');
});

test('Deletion-page sign-in never creates an account for an unknown number', async () => {
  await otpVerifyLimiter.reset(); await accountLoginLimiter.reset();
  const phone = `6${String(Date.now()).slice(-9)}`;
  const email = `${phone}@phone.billapp.in`;
  const res = await app.inject({
    method: 'POST', url: '/api/v1/auth/phone/verify',
    payload: { phone, otp: '1234', existingOnly: true },
  });
  assert.equal(res.statusCode, 404);
  assert.equal((res.json() as any).code, 'NO_ACCOUNT');
  assert.equal(await prisma.user.count({ where: { email } }), 0);

  // The normal app sign-in still creates the account, and then the deletion page can sign in to it.
  const normal = await app.inject({ method: 'POST', url: '/api/v1/auth/phone/verify', payload: { phone, otp: '1234' } });
  assert.equal(normal.statusCode, 200);
  const again = await app.inject({
    method: 'POST', url: '/api/v1/auth/phone/verify',
    payload: { phone, otp: '1234', existingOnly: true },
  });
  assert.equal(again.statusCode, 200);
  await prisma.user.deleteMany({ where: { email } });
});
