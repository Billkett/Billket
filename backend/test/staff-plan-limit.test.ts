import test from 'node:test';
import assert from 'node:assert/strict';
import { app } from '../src/server.js';
import { givePlan } from './plan-helper.js';
import { prisma } from '../src/services/db.js';

const auth = (token: string) => ({ authorization: `Bearer ${token}` });

test('Server enforces the staff limit of the plan (release 1.0.21)', async (t) => {
  const reg = await app.inject({
    method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': '10.43.0.1' },
    payload: { name: 'Seat Shop', email: `seats-${Date.now()}@example.com`, password: 'owner-password-1', businessName: 'Seat Shop' },
  });
  assert.equal(reg.statusCode, 201, reg.body);
  const token = reg.json().token as string;
  const biz = (await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(token) })).json()[0];
  await givePlan(biz.id); // Silver: 2 users = owner + 1 staff
  const staff = (id: number, phone: string, active = true) => app.inject({
    method: 'POST', url: '/api/v1/sync/push', headers: { ...auth(token), 'x-business-id': biz.id },
    payload: { items: [{ businessId: biz.id, entity: 'staff_member', entityId: String(id), op: 'upsert', idempotencyKey: `s${id}-${phone}-${active}-${Math.random()}`,
      payload: JSON.stringify({ uid: `st-${id}`, name: `Staff ${id}`, phone, pin: '1234', role: 'cashier', is_active: active ? 1 : 0 }) }] },
  });
  const active = () => prisma.staffAccount.count({ where: { businessId: biz.id, isActive: true } });

  await t.test('the first staff member fits the plan', async () => {
    assert.equal((await staff(1, '9800000001')).statusCode, 202);
    assert.equal(await active(), 1);
  });

  await t.test('one more than the plan allows is refused, with a clear reason', async () => {
    const res = await staff(2, '9800000002');
    assert.equal(res.statusCode, 422, res.body);
    assert.match(res.json().error, /allows 2 users including the owner/);
    assert.equal(await active(), 1);
  });

  await t.test('editing an existing staff member is never blocked', async () => {
    assert.equal((await staff(1, '9800000001')).statusCode, 202);
  });

  await t.test('after removing one, another can be added', async () => {
    assert.equal((await staff(1, '9800000001', false)).statusCode, 202);
    assert.equal((await staff(2, '9800000002')).statusCode, 202);
    assert.equal(await active(), 1);
  });
});
