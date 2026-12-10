import test from 'node:test';
import assert from 'node:assert/strict';
import { app } from '../src/server.js';
import { prisma } from '../src/services/db.js';
import { cloudMoveDate } from '../src/services/sync.js';

// A Free phone that kept its bills on the device moves them to the cloud in one go.
// Last year's bills must not use up this year's allowance of 10, and new bills past
// the allowance must still be refused.

async function freeOwner(label: string, ip: string) {
  const reg = await app.inject({
    method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': ip },
    payload: { name: label, email: `${label}-${Date.now()}@example.com`, password: 'owner-password-1', businessName: `${label} Shop` },
  });
  assert.equal(reg.statusCode, 201, reg.body);
  const token = reg.json().token as string;
  const id = (await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: { authorization: `Bearer ${token}` } })).json()[0].id as string;
  const headers = { authorization: `Bearer ${token}`, 'x-business-id': id };
  const bill = (n: string, date: string) => app.inject({
    method: 'POST', url: '/api/v1/sync/push', headers,
    payload: { items: [{
      businessId: id, entity: 'invoice', entityId: `inv-${n}`, op: 'create',
      payload: JSON.stringify({ uid: `inv-${n}`, number: `INV-${n}`, date, customer_name: 'Walk-in', total: 10000, items: [] }),
    }] },
  });
  return { id, bill };
}

test('Free plan: bills moving to the cloud count in their own year', async (t) => {
  const now = new Date();
  const thisYear = now.getFullYear();
  const lastYearDate = `${thisYear - 1}-06-15`;
  // A date this year and before today, so it is a bill made before the move.
  const thisYearDate = new Date(Math.max(new Date(thisYear, 0, 2).getTime(), now.getTime() - 86400000)).toISOString().slice(0, 10);

  await t.test('only bills made before the move qualify', () => {
    assert.ok(cloudMoveDate({ date: lastYearDate }, now));
    assert.equal(cloudMoveDate({ date: '2027-01-10' }, new Date('2027-01-20T00:00:00Z')), null, 'made after going online-only');
    assert.equal(cloudMoveDate({ date: '2025-01-10' }, new Date('2027-06-01T00:00:00Z')), null, 'the move period has ended');
    assert.equal(cloudMoveDate({}, now), null);
  });

  await t.test('10 of last year plus 10 of this year all move; an 11th bill of this year is refused', async () => {
    const o = await freeOwner('mover', '10.61.0.1');
    for (let i = 1; i <= 10; i++) {
      const r = await o.bill(`OLD-${i}`, lastYearDate);
      assert.equal(r.statusCode, 202, `last year's bill ${i}: ${r.body}`);
    }
    for (let i = 1; i <= 10; i++) {
      const r = await o.bill(`NEW-${i}`, thisYearDate);
      assert.equal(r.statusCode, 202, `this year's bill ${i}: ${r.body}`);
    }
    const over = await o.bill('NEW-11', thisYearDate);
    assert.equal(over.statusCode, 422, 'the 11th bill this year is over the Free allowance');
    assert.match(over.body, /limit/i);

    assert.equal(await prisma.invoice.count({ where: { businessId: o.id } }), 20);
    const old = await prisma.invoice.findFirst({ where: { businessId: o.id, number: 'INV-OLD-1' } });
    assert.equal(old?.createdAt.getFullYear(), thisYear - 1, 'a moved bill sits in its own year');

    const status = await prisma.business.findUnique({ where: { id: o.id }, select: { subscriptionTier: true } });
    assert.equal(status?.subscriptionTier ?? 'free', 'free');
  });

  await t.test('editing a bill that already moved is never refused', async () => {
    const o = await freeOwner('editor', '10.61.0.2');
    for (let i = 1; i <= 10; i++) assert.equal((await o.bill(`E-${i}`, thisYearDate)).statusCode, 202);
    assert.equal((await o.bill('E-3', thisYearDate)).statusCode, 202, 'an edit of an existing bill');
  });
});
