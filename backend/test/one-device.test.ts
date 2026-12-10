import test from 'node:test';
import assert from 'node:assert/strict';
import { app } from '../src/server.js';

// Free and Starter: one phone at a time. Signing in on a second phone ends the
// first phone's session; signing in on the web does not (the web shows the
// upgrade screen to these plans, so it never counts as a device).
test('one-phone plans: a web sign-in does not sign the phone out', async () => {
  const email = `one-device-${Date.now()}@example.com`;
  const password = 'owner-password-1';
  const reg = await app.inject({
    method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': '10.61.0.1' },
    payload: { name: 'One Phone', email, password, businessName: 'One Phone Mart' },
  });
  assert.equal(reg.statusCode, 201, reg.body);

  const login = (platform: string, ip: string) => app.inject({
    method: 'POST', url: '/api/v1/auth/login', headers: { 'x-client-platform': platform, 'x-real-ip': ip },
    payload: { email, password },
  });
  const works = async (token: string) => (await app.inject({
    method: 'GET', url: '/api/v1/businesses', headers: { authorization: `Bearer ${token}`, 'x-client-platform': 'android' },
  })).statusCode === 200;

  const phone = await login('android', '10.61.0.2');
  assert.equal(phone.statusCode, 200, phone.body);
  const phoneToken = phone.json().token;
  assert.ok(await works(phoneToken));

  const web = await login('web', '10.61.0.3');
  assert.equal(web.statusCode, 200, web.body);
  assert.ok(await works(phoneToken), 'the phone stays signed in after a web sign-in');

  const secondPhone = await login('android', '10.61.0.4');
  assert.equal(secondPhone.statusCode, 200, secondPhone.body);
  assert.equal(await works(phoneToken), false, 'a second phone ends the first phone\'s session');
  assert.ok(await works(secondPhone.json().token));
});
