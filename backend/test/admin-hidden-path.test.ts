import test from 'node:test';
import assert from 'node:assert/strict';

// Each test file runs in its own process, so the setting is read fresh when the server loads.
process.env.ADMIN_API_PREFIX = 'ops/76299';
process.env.ADMIN_ALLOWED_IPS = '10.88.0.1';
const { app } = await import('../src/server.js');
const { prisma } = await import('../src/services/db.js');

test('with a hidden admin address set, the usual one is dark and the hidden one needs sign-in, a listed IP and the admin role', async () => {
  const stamp = Date.now();
  const email = `hid-${stamp}@example.com`;
  const reg = await app.inject({ method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': '10.88.0.9' }, payload: { name: 'Hidden Admin', email, password: 'owner-password-1', businessName: 'Hidden Shop' } });
  assert.equal(reg.statusCode, 201, reg.body);
  await prisma.user.update({ where: { email }, data: { role: 'admin' } });

  const listed = { 'x-real-ip': '10.88.0.1' };
  const login = await app.inject({ method: 'POST', url: '/api/v1/ops/76299/login', headers: listed, payload: { email, password: 'owner-password-1' } });
  assert.equal(login.statusCode, 200, login.body);
  const token = login.json().token as string;

  const hidden = await app.inject({ method: 'GET', url: '/api/v1/ops/76299/subscribers/stats', headers: { ...listed, authorization: `Bearer ${token}` } });
  assert.equal(hidden.statusCode, 200, hidden.body);
  assert.ok(typeof hidden.json().totalSubscribers === 'number');

  for (const url of ['/api/v1/admin/subscribers/stats', '/api/v1/admin/login', '/admin/', '/admin']) {
    const res = await app.inject({ method: url.includes('login') ? 'POST' : 'GET', url, headers: { ...listed, authorization: `Bearer ${token}` }, payload: url.includes('login') ? {} : undefined });
    assert.equal(res.statusCode, 404, `${url} should be gone, got ${res.statusCode}`);
  }

  const elsewhere = await app.inject({ method: 'GET', url: '/api/v1/ops/76299/subscribers/stats', headers: { 'x-real-ip': '203.0.113.9', authorization: `Bearer ${token}` } });
  assert.equal(elsewhere.statusCode, 404, 'an address that is not on the allow-list sees nothing');

  const noToken = await app.inject({ method: 'GET', url: '/api/v1/ops/76299/subscribers/stats', headers: listed });
  assert.equal(noToken.statusCode, 401);

  const user = await app.inject({ method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': '10.88.0.10' }, payload: { name: 'Plain Owner', email: `plain-${stamp}@example.com`, password: 'owner-password-1', businessName: 'Plain Shop' } });
  const plain = await app.inject({ method: 'GET', url: '/api/v1/ops/76299/subscribers/stats', headers: { ...listed, authorization: `Bearer ${user.json().token}` } });
  assert.equal(plain.statusCode, 403, 'a shop owner cannot use it even from a listed address');

  const normalApi = await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: { 'x-real-ip': '203.0.113.9', authorization: `Bearer ${user.json().token}` } });
  assert.equal(normalApi.statusCode, 200, 'the rest of the API is untouched');
});
