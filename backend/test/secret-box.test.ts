import test from 'node:test';
import assert from 'node:assert/strict';
import { openSecret, sealSecret, withoutSecrets } from '../src/lib/secretBox.js';

test('GST portal passwords are stored encrypted and read back', () => {
  const sealed = sealSecret('nic-Pass@123')!;
  assert.ok(sealed.startsWith('enc:v1:'));
  assert.ok(!sealed.includes('nic-Pass@123'));
  assert.notEqual(sealSecret('nic-Pass@123'), sealed, 'a fresh IV every time');
  assert.equal(openSecret(sealed), 'nic-Pass@123');
});

test('older plain-text values still work, empty stays empty', () => {
  assert.equal(openSecret('old-plain'), 'old-plain');
  assert.equal(sealSecret(''), '');
  assert.equal(sealSecret(null), null);
  assert.equal(openSecret(null), null);
  const once = sealSecret('x')!;
  assert.equal(sealSecret(once), once, 'never encrypted twice');
});

test('a tampered value is refused, never returned as ciphertext', () => {
  const sealed = sealSecret('secret')!;
  const tampered = sealed.slice(0, -4) + (sealed.endsWith('AAAA') ? 'BBBB' : 'AAAA');
  assert.equal(openSecret(tampered), null);
});

test('business rows sent to phones and the web carry no secrets', () => {
  const row = withoutSecrets({ id: 'b1', name: 'Shop', nicUsername: 'shop_api', nicPassword: 'enc:v1:xyz', nicSessionToken: 'enc:v1:abc', nicTokenExpiresAt: new Date() });
  assert.equal('nicPassword' in row, false);
  assert.equal('nicSessionToken' in row, false);
  assert.equal(row.nicConfigured, true);
  assert.equal(row.nicUsername, 'shop_api');
  assert.equal(withoutSecrets(null), null);
});
