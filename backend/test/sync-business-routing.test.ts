import test from 'node:test';
import assert from 'node:assert/strict';
import { app } from '../src/server.js';
import { givePlan } from './plan-helper.js';
import { prisma } from '../src/services/db.js';

const auth = (token: string) => ({ authorization: `Bearer ${token}` });

test('Sync never guesses the business (release 1.0.21)', async (t) => {
  const email = `routing-${Date.now()}@example.com`;
  const reg = await app.inject({
    method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': '10.41.0.1' },
    payload: { name: 'Two Shops', email, password: 'owner-password-1', businessName: 'Shop One' },
  });
  assert.equal(reg.statusCode, 201, reg.body);
  const token = reg.json().token as string;
  const first = (await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(token) })).json()[0];
  await givePlan(first.id);
  const user = await prisma.user.findUnique({ where: { email } });
  const push = (businessId: string, number: string) => app.inject({
    method: 'POST', url: '/api/v1/sync/push', headers: auth(token),
    payload: { items: [{ businessId, entity: 'invoice', entityId: `u-${number}`, op: 'create',
      payload: JSON.stringify({ uid: `u-${number}`, number, customer_name: 'Walk-in', date: '2026-12-07', total: 1000, items: [] }) }] },
  });

  await t.test('one business: a phone that sends no cloud id still syncs to it', async () => {
    const res = await push('1', 'ONE-0001');
    assert.equal(res.statusCode, 202, res.body);
    assert.ok(await prisma.invoice.findFirst({ where: { businessId: first.id, number: 'ONE-0001' } }));
  });

  const second = await prisma.business.create({ data: { name: 'Shop Two', ownerId: user!.id } });
  await givePlan(second.id);

  await t.test('two businesses: no cloud id is refused, nothing lands in either business', async () => {
    const res = await push('1', 'GUESS-0001');
    assert.equal(res.statusCode, 409, res.body);
    assert.equal(res.json().code, 'BUSINESS_REQUIRED');
    assert.equal(await prisma.invoice.count({ where: { number: 'GUESS-0001' } }), 0);
  });

  await t.test('two businesses: each bill goes to the business the phone names', async () => {
    assert.equal((await push(second.id, 'TWO-0001')).statusCode, 202);
    assert.equal((await push(first.id, 'ONE-0002')).statusCode, 202);
    assert.ok(await prisma.invoice.findFirst({ where: { businessId: second.id, number: 'TWO-0001' } }));
    assert.ok(await prisma.invoice.findFirst({ where: { businessId: first.id, number: 'ONE-0002' } }));
  });

  await t.test('a business id that does not exist is refused, not redirected', async () => {
    const res = await push('ckdoesnotexist000000000000', 'LOST-0001');
    assert.equal(res.statusCode, 409, res.body);
    assert.equal(await prisma.invoice.count({ where: { number: 'LOST-0001' } }), 0);
  });

  await t.test('pull without a business id is refused too', async () => {
    const res = await app.inject({ method: 'GET', url: '/api/v1/sync/pull', headers: auth(token) });
    assert.equal(res.statusCode, 400);
  });

  await t.test('a placeholder business that already holds bills is never overwritten by a new business', async () => {
    const placeholder = await prisma.business.update({ where: { id: second.id }, data: { name: "Two Shops's Business", gstin: null } });
    const res = await app.inject({
      method: 'POST', url: '/api/v1/businesses', headers: auth(token), payload: { name: 'Shop Three' },
    });
    const after = await prisma.business.findUnique({ where: { id: placeholder.id } });
    assert.equal(after!.name, "Two Shops's Business", `create returned ${res.statusCode}`);
  });
});
