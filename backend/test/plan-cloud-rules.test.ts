import test from 'node:test';
import assert from 'node:assert/strict';
import { app } from '../src/server.js';
import { prisma } from '../src/services/db.js';
import { givePlan } from './plan-helper.js';

// Free: everything stays on the phone (no sync, no cloud backup/restore).
// Starter: cloud backup & restore, no sync. Silver+: both.
// Exempt (999999999, demo store, admins): never limited. Nothing is deleted.

async function owner(label: string, ip: string) {
  const reg = await app.inject({
    method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': ip },
    payload: { name: label, email: `${label}-${Date.now()}@example.com`, password: 'owner-password-1', businessName: `${label} Shop` },
  });
  assert.equal(reg.statusCode, 201, reg.body);
  const token = reg.json().token as string;
  const id = (await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: { authorization: `Bearer ${token}` } })).json()[0].id as string;
  const headers = { authorization: `Bearer ${token}`, 'x-business-id': id };
  const push = (n: string) => app.inject({
    method: 'POST', url: '/api/v1/sync/push', headers,
    payload: { items: [{ businessId: id, entity: 'customer', entityId: `c-${n}`, op: 'create', payload: JSON.stringify({ uid: `c-${n}`, name: `Cust ${n}` }) }] },
  });
  const pull = () => app.inject({ method: 'GET', url: '/api/v1/sync/pull', headers });
  const backup = () => app.inject({
    method: 'POST', url: '/api/v1/backup/upload', headers,
    payload: { base64Data: Buffer.from('ENCRYPTED_TEST_SNAPSHOT_BYTES').toString('base64'), filename: 'snap.enc', checksum: 'x', deviceName: 'Phone' },
  });
  const list = () => app.inject({ method: 'GET', url: '/api/v1/backup/list', headers });
  return { id, push, pull, backup, list };
}

test('Plan rules for cloud sync and backup (release 1.0.21)', async (t) => {
  await t.test('Free: no sync and no cloud backup; nothing is stored', async () => {
    const o = await owner('free-plan', '10.51.0.1');
    const p = await o.push('F1');
    assert.equal(p.statusCode, 402, p.body);
    assert.equal(p.json().code, 'PLAN_REQUIRED');
    assert.equal(await prisma.syncQueueItem.count({ where: { businessId: o.id } }), 0);
    assert.equal((await o.backup()).statusCode, 402);
    // Reading back is always allowed (there is simply nothing to read).
    assert.equal((await o.pull()).statusCode, 200);
    assert.equal((await o.list()).json().backups.length, 0);
  });

  await t.test('Starter: cloud backup and restore work, sync does not', async () => {
    const o = await owner('starter-plan', '10.51.0.2');
    await givePlan(o.id, 'starter');
    assert.equal((await o.backup()).statusCode, 201);
    const l = await o.list();
    assert.equal(l.statusCode, 200);
    assert.equal(l.json().backups.length, 1);
    assert.equal((await o.push('S1')).statusCode, 402);
  });

  await t.test('Silver: sync and backup both work', async () => {
    const o = await owner('silver-plan', '10.51.0.3');
    await givePlan(o.id, 'silver');
    assert.equal((await o.push('V1')).statusCode, 202);
    assert.equal((await o.pull()).statusCode, 200);
    assert.equal((await o.backup()).statusCode, 201);
  });

  await t.test('an expired Silver plan counts as Free, and its cloud data is kept', async () => {
    const o = await owner('expired-plan', '10.51.0.4');
    await givePlan(o.id, 'silver');
    assert.equal((await o.push('E1')).statusCode, 202);
    await prisma.business.update({ where: { id: o.id }, data: { subscriptionExpiresAt: new Date(Date.now() - 86400000) } });
    assert.equal((await o.push('E2')).statusCode, 402);
    assert.equal(await prisma.syncQueueItem.count({ where: { businessId: o.id } }), 1, 'earlier data is never deleted');
  });

  await t.test('a customer who comes back after 8 months with an ended plan gets the same data and backups', async () => {
    const o = await owner('returning', '10.51.0.6');
    await givePlan(o.id, 'silver');
    assert.equal((await o.push('R1')).statusCode, 202);
    assert.equal((await o.backup()).statusCode, 201);
    // 8 months later the plan has ended.
    await prisma.business.update({ where: { id: o.id }, data: { subscriptionExpiresAt: new Date(Date.now() - 240 * 86400000) } });
    const pulled = await o.pull();
    assert.equal(pulled.statusCode, 200);
    assert.ok(pulled.json().changes.some((c: any) => c.entityId === 'c-R1'), 'the same customer record comes back');
    const backups = await o.list();
    assert.equal(backups.statusCode, 200);
    assert.equal(backups.json().backups.length, 1, 'the same backup is still there');
  });

  await t.test('exempt accounts (superuser 999999999) are never limited', async () => {
    const o = await owner('superuser', '10.51.0.5');
    await prisma.business.update({ where: { id: o.id }, data: { phone: '999999999' } });
    assert.equal((await o.push('X1')).statusCode, 202);
    assert.equal((await o.backup()).statusCode, 201);
  });
});
