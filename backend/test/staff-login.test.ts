import test from 'node:test';
import assert from 'node:assert/strict';
import { app } from '../src/server.js';
import { givePlan } from './plan-helper.js';
import { prisma } from '../src/services/db.js';
import { accountLoginLimiter, otpVerifyLimiter } from '../src/lib/rate_limiter.js';

const auth = (token: string) => ({ authorization: `Bearer ${token}` });

test('Staff sign-in on their own phone (release 1.0.18)', async (t) => {
  const email = `staff-owner-${Date.now()}@example.com`;
  const staffPhone = `98${String(Date.now()).slice(-8)}`;
  let ownerToken = '';
  let bizId = '';
  let staffToken = '';

  const pushStaff = (payload: Record<string, unknown>, op = 'upsert', token = ownerToken) =>
    app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: auth(token),
      payload: { items: [{ businessId: bizId, entity: 'staff', entityId: '7', op, payload: JSON.stringify(payload) }] },
    });
  const staffLogin = (pin: string, ip = '10.9.0.1') =>
    app.inject({ method: 'POST', url: '/api/v1/auth/staff/login', headers: { 'x-real-ip': ip }, payload: { phone: staffPhone, pin } });
  const resetLimits = async () => { await accountLoginLimiter.reset(); await otpVerifyLimiter.reset(); };

  await t.test('owner adds a cashier with a PIN; the server keeps only a hash', async () => {
    const reg = await app.inject({
      method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': '10.9.9.9' },
      payload: { name: 'Shop Owner', email, password: 'owner-password-1', businessName: 'Staff Test Mart' },
    });
    assert.equal(reg.statusCode, 201);
    ownerToken = reg.json().token;
    const list = await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(ownerToken) });
    bizId = list.json()[0].id;
    await givePlan(bizId);

    const res = await pushStaff({ name: 'Ravi', phone: `+91 ${staffPhone}`, role: 'cashier', pin: '2468', is_active: 1 }, 'create');
    assert.equal(res.statusCode, 202, res.body);
    const row = await (prisma as any).staffAccount.findFirst({ where: { businessId: bizId, phone: staffPhone } });
    assert.ok(row, 'staff stored');
    assert.notEqual(row.pinHash, '2468');
    assert.ok(row.pinHash.startsWith('$2'));
  });

  await t.test('3 wrong PINs lock the number for 30 minutes, even for the right PIN', async () => {
    await resetLimits();
    assert.equal((await staffLogin('1111')).statusCode, 401);
    assert.equal((await staffLogin('2222')).statusCode, 401);
    assert.equal((await staffLogin('3333')).statusCode, 429);
    const right = await staffLogin('2468', '10.9.0.2');
    assert.equal(right.statusCode, 429);
    assert.match(right.json().error, /minute/);
  });

  await t.test('right PIN: staff token with the cashier defaults and the business', async () => {
    await resetLimits();
    const res = await staffLogin('2468');
    assert.equal(res.statusCode, 200, res.body);
    const body = res.json();
    staffToken = body.token;
    assert.equal(body.business.id, bizId);
    assert.equal(body.staff.role, 'cashier');
    assert.ok(body.staff.permissions.includes('sales_create'));
    assert.ok(!body.staff.permissions.includes('purchases'));
  });

  await t.test('staff token: only their business, sync, no owner actions', async () => {
    const list = await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(staffToken) });
    assert.equal(list.statusCode, 200);
    assert.deepEqual(list.json().map((b: any) => b.id), [bizId]);

    const pull = await app.inject({ method: 'GET', url: '/api/v1/sync/pull', headers: { ...auth(staffToken), 'x-business-id': bizId } });
    assert.equal(pull.statusCode, 200);
    for (const c of pull.json().changes) {
      if (/^staff/.test(c.entity)) assert.equal(JSON.parse(c.payload).pin, undefined, 'no PINs to staff phones');
    }

    const edit = await app.inject({ method: 'PUT', url: `/api/v1/businesses/${bizId}`, headers: auth(staffToken), payload: { name: 'Hacked' } });
    assert.equal(edit.statusCode, 403);
    const del = await app.inject({ method: 'DELETE', url: '/api/v1/auth/account', headers: auth(staffToken) });
    assert.equal(del.statusCode, 403);
    const other = await app.inject({ method: 'GET', url: '/api/v1/sync/pull', headers: { ...auth(staffToken), 'x-business-id': 'someone-elses-business' } });
    assert.notEqual(other.statusCode, 200);
  });

  await t.test('a staff phone cannot make itself admin or change the business profile', async () => {
    const promote = await pushStaff({ name: 'Ravi', phone: staffPhone, role: 'admin', pin: '2468', is_active: 1 }, 'upsert', staffToken);
    assert.equal(promote.statusCode, 202);
    assert.equal(promote.json().records[0].status, 'skipped');
    const row = await (prisma as any).staffAccount.findFirst({ where: { businessId: bizId, phone: staffPhone } });
    assert.equal(row.role, 'cashier');

    const biz = await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: auth(staffToken),
      payload: { items: [{ businessId: bizId, entity: 'business', entityId: '1', op: 'update', payload: JSON.stringify({ name: 'Hacked' }) }] },
    });
    assert.equal(biz.json().records[0].status, 'skipped');
    const stored = await prisma.business.findUnique({ where: { id: bizId } });
    assert.equal(stored!.name, 'Staff Test Mart');

    const exp = await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: auth(staffToken),
      payload: { items: [{ businessId: bizId, entity: 'expense', entityId: '3', op: 'create', payload: JSON.stringify({ category: 'Rent', amount: 100 }) }] },
    });
    assert.equal(exp.json().records[0].status, 'skipped', 'cashier has no Expenses permission');
  });

  await t.test('staff signing out never signs the owner out', async () => {
    const out = await app.inject({ method: 'POST', url: '/api/v1/auth/logout', headers: auth(staffToken) });
    assert.equal(out.statusCode, 200);
    const owner = await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(ownerToken) });
    assert.equal(owner.statusCode, 200);
  });

  await t.test('owner changing the role ends the old staff session; removing blocks sign-in', async () => {
    const res = await pushStaff({ name: 'Ravi', phone: staffPhone, role: 'salesman', pin: '2468', is_active: 1 });
    assert.equal(res.statusCode, 202);
    const old = await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(staffToken) });
    assert.equal(old.statusCode, 401);
    const refresh = await app.inject({ method: 'POST', url: '/api/v1/auth/refresh', headers: auth(staffToken) });
    assert.equal(refresh.statusCode, 401);

    await resetLimits();
    const again = await staffLogin('2468');
    assert.equal(again.statusCode, 200);
    assert.equal(again.json().staff.role, 'salesman');

    await pushStaff({ name: 'Ravi', phone: staffPhone }, 'delete');
    await resetLimits();
    assert.equal((await staffLogin('2468')).statusCode, 401);
  });

  await t.test('existing staff: switching a permission ON then OFF applies at the next sign-in', async () => {
    const withUid = (extra: Record<string, unknown>) =>
      pushStaff({ uid: 'uid-ravi-2', name: 'Ravi', phone: staffPhone, role: 'cashier', pin: '2468', is_active: 1, ...extra });
    assert.equal((await withUid({})).statusCode, 202, 'added back after removal');
    await resetLimits();
    const first = await staffLogin('2468');
    assert.equal(first.statusCode, 200, first.body);
    assert.ok(!first.json().staff.permissions.includes('expenses'));

    await withUid({ permissions: JSON.stringify(['sales_create', 'expenses']) });
    await resetLimits();
    const on = await staffLogin('2468');
    assert.equal(on.statusCode, 200);
    assert.deepEqual([...on.json().staff.permissions].sort(), ['expenses', 'sales_create']);
    const oldSession = await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(first.json().token) });
    assert.equal(oldSession.statusCode, 401, 'changing access ends the older session');

    await withUid({ permissions: JSON.stringify(['sales_create']) });
    await resetLimits();
    const off = await staffLogin('2468');
    assert.deepEqual(off.json().staff.permissions, ['sales_create']);
  });

  await t.test('delete switches: staff without them cannot delete, cancel or hide anything, even with a changed app', async () => {
    const withUid = (extra: Record<string, unknown>) =>
      pushStaff({ uid: 'uid-ravi-2', name: 'Ravi', phone: staffPhone, role: 'cashier', pin: '2468', is_active: 1, ...extra });
    const tries = async (token: string) => {
      const push = async (entity: string, op: string, payload: Record<string, unknown>) => (await app.inject({
        method: 'POST', url: '/api/v1/sync/push', headers: auth(token),
        payload: { items: [{ businessId: bizId, entity, entityId: String(payload.uid), op, payload: JSON.stringify(payload) }] },
      })).json().records[0].status as string;
      return {
        cancelBill: await push('invoice', 'upsert', { uid: 'ds-inv', number: 'INV-9001', total: 100, status: 'Cancelled', cancelled: true }),
        deleteBill: await push('invoice', 'delete', { uid: 'ds-inv-2', cancelled: true }),
        hideCustomer: await push('customer', 'upsert', { uid: 'ds-cust', name: 'Hidden Co', inactive: 1 }),
        hideItem: await push('product', 'upsert', { uid: 'ds-prod', name: 'Hidden Item', inactive: 1 }),
        cancelPurchase: await push('purchase', 'delete', { uid: 'ds-pur', category: 'Purchase', amount: 500, cancelled: true }),
        cancelPaymentOut: await push('payment', 'delete', { uid: 'ds-pay', type: 'out', amount: 500, cancelled: true }),
        deleteQuotation: await push('txn_quotation', 'delete', { uid: 'ds-quo' }),
        normalCustomer: await push('customer', 'upsert', { uid: 'ds-cust-ok', name: 'Normal Co' }),
      };
    };
    const base = ['sales_create', 'estimates', 'parties_manage', 'items_manage', 'purchases', 'payments_in'];
    await withUid({ permissions: JSON.stringify(base) });
    await resetLimits();
    const without = await staffLogin('2468');
    assert.equal(without.statusCode, 200, without.body);
    const denied = await tries(without.json().token);
    for (const [what, status] of Object.entries(denied)) {
      if (what === 'normalCustomer') assert.notEqual(status, 'skipped', 'normal edits still work');
      else assert.equal(status, 'skipped', `${what} must need the owner's delete switch`);
    }

    await withUid({ permissions: JSON.stringify([...base, 'sales_delete', 'parties_delete', 'items_delete', 'purchases_delete']) });
    await resetLimits();
    const withSwitches = await staffLogin('2468');
    assert.equal(withSwitches.statusCode, 200);
    const allowed = await tries(withSwitches.json().token);
    for (const [what, status] of Object.entries(allowed)) assert.notEqual(status, 'skipped', `${what} allowed once switched on`);

    await withUid({ permissions: JSON.stringify(['sales_create']) });
  });

  await t.test('a late delete of an old staff entry does not remove the same person added again', async () => {
    // Old entry (other uid) deleted late from a second phone, with a phone-local id.
    const late = await app.inject({
      method: 'POST', url: '/api/v1/sync/push', headers: auth(ownerToken),
      payload: { items: [{ businessId: bizId, entity: 'staff', entityId: '2', op: 'delete',
        payload: JSON.stringify({ uid: 'uid-ravi-OLD', name: 'Ravi', phone: staffPhone, is_active: 0 }) }] },
    });
    assert.equal(late.statusCode, 202, late.body);
    await resetLimits();
    assert.equal((await staffLogin('2468')).statusCode, 200, 'still allowed to sign in');

    // The real delete (same uid) removes access.
    await pushStaff({ uid: 'uid-ravi-2', name: 'Ravi', phone: staffPhone }, 'delete');
    await resetLimits();
    assert.equal((await staffLogin('2468')).statusCode, 401);
  });
});

