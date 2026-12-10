import test from 'node:test';
import assert from 'node:assert/strict';
import { app } from '../src/server.js';
import { givePlan } from './plan-helper.js';
import { prisma } from '../src/services/db.js';
import { deviceSyncState, OFFLINE_AFTER_MS } from '../src/services/deviceStatus.js';

const auth = (token: string) => ({ authorization: `Bearer ${token}` });

test('Phones report unsynced changes; the web and other phones see them', async (t) => {
  const reg = await app.inject({
    method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': '10.32.0.1' },
    payload: { name: 'Device Owner', email: `devices-${Date.now()}@example.com`, password: 'owner-password-1', businessName: 'Device Mart' },
  });
  assert.equal(reg.statusCode, 201, reg.body);
  const token = reg.json().token as string;
  const bizId = (await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(token) })).json()[0].id as string;
  const headers = { ...auth(token), 'x-business-id': bizId };
  const report = (payload: Record<string, unknown>) =>
    app.inject({ method: 'POST', url: '/api/v1/sync/device-status', headers, payload });
  const list = async () => (await app.inject({ method: 'GET', url: '/api/v1/sync/devices', headers })).json().devices as any[];

  await t.test('every plan can report (online-only: all plans use the cloud)', async () => {
    const res = await report({ deviceId: 'phone-aaaa-0000', pendingCount: 0 });
    assert.equal(res.statusCode, 200, res.body);
    await prisma.deviceSyncStatus.deleteMany({ where: { businessId: bizId } });
  });

  await givePlan(bizId);

  await t.test('a phone with changes waiting is listed as waiting', async () => {
    const res = await report({
      deviceId: 'phone-aaaa-0001', deviceName: 'Redmi Note 13', platform: 'android', appVersion: '1.0.22',
      pendingCount: 3, oldestPendingAt: '2026-12-08T04:30:00.000Z', appState: 'active',
    });
    assert.equal(res.statusCode, 200, res.body);
    const [d] = await list();
    assert.equal(d.deviceName, 'Redmi Note 13');
    assert.equal(d.pendingCount, 3);
    assert.equal(d.state, 'waiting');
    assert.equal(d.oldestPendingAt, '2026-12-08T04:30:00.000Z');
  });

  await t.test('after uploading and closing online, the phone is synced', async () => {
    await report({ deviceId: 'phone-aaaa-0001', pendingCount: 0, appState: 'background', lastSyncAt: new Date().toISOString() });
    const [d] = await list();
    assert.equal(d.state, 'synced');
    assert.equal(d.oldestPendingAt, null);
  });

  await t.test('changes the server keeps refusing show as an error with the reason', async () => {
    await report({ deviceId: 'phone-aaaa-0001', pendingCount: 0, failedCount: 2, lastError: 'Product not found', appState: 'active' })
    const [d] = await list();
    assert.equal(d.state, 'error');
    assert.equal(d.failedCount, 2);
    assert.equal(d.lastError, 'Product not found');
    await report({ deviceId: 'phone-aaaa-0001', pendingCount: 0, failedCount: 0, lastError: 'old', appState: 'background' });
    const [after] = await list();
    assert.equal(after.state, 'synced');
    assert.equal(after.lastError, null);
  });

  await t.test('rejects bad input', async () => {
    assert.equal((await report({ deviceId: 'short', pendingCount: 0 })).statusCode, 400);
    assert.equal((await report({ deviceId: 'phone-aaaa-0001', pendingCount: -1 })).statusCode, 400);
  });

  await t.test('state rules', () => {
    const now = new Date('2026-12-08T10:00:00Z');
    const ago = (ms: number) => new Date(now.getTime() - ms);
    assert.equal(deviceSyncState({ pendingCount: 2, appState: 'background', lastSeenAt: now }, now), 'waiting');
    assert.equal(deviceSyncState({ pendingCount: 2, failedCount: 1, appState: 'active', lastSeenAt: now }, now), 'error');
    assert.equal(deviceSyncState({ pendingCount: 0, appState: 'active', lastSeenAt: ago(60_000) }, now), 'synced');
    assert.equal(deviceSyncState({ pendingCount: 0, appState: 'active', lastSeenAt: ago(OFFLINE_AFTER_MS + 1) }, now), 'offline');
    assert.equal(deviceSyncState({ pendingCount: 0, appState: 'background', lastSeenAt: ago(86_400_000) }, now), 'synced');
  });
});
