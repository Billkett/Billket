import test from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import {
  encryptField, decryptField, isEncrypted, setFieldKeyForTesting, stripSecretFields, FieldKeyUnavailableError,
} from '../src/lib/field_crypto.js';
import { encryptExistingSecrets } from '../src/server.js';
import { prisma } from '../src/services/db.js';

const KEY = crypto.randomBytes(32);

test('AES-256-GCM: round trip, random IV, tamper detection, wrong key', () => {
  setFieldKeyForTesting(KEY);
  const a = encryptField('Portal@Pass1');
  const b = encryptField('Portal@Pass1');
  assert.ok(isEncrypted(a));
  assert.ok(!a.includes('Portal@Pass1'));
  assert.notEqual(a, b, 'a fresh IV every time');
  assert.equal(decryptField(a), 'Portal@Pass1');

  const parts = a.split(':');
  const ct = Buffer.from(parts[4], 'base64');
  ct[0] ^= 0xff;
  parts[4] = ct.toString('base64');
  assert.equal(decryptField(parts.join(':')), null, 'tampered value is refused');

  setFieldKeyForTesting(crypto.randomBytes(32));
  assert.equal(decryptField(a), null, 'wrong key cannot read it');
  setFieldKeyForTesting(KEY);
  assert.equal(decryptField('old-plain-value'), 'old-plain-value', 'legacy plain text still readable');
});

test('never stores plain text when the key is missing', () => {
  setFieldKeyForTesting(null);
  assert.throws(() => encryptField('x'), FieldKeyUnavailableError);
  setFieldKeyForTesting(KEY);
});

test('existing plain rows are re-saved encrypted (idempotent)', async () => {
  setFieldKeyForTesting(KEY);
  const biz = await prisma.business.create({
    data: { name: 'Crypto Shop', nicUsername: 'u1', nicPassword: 'PlainPass#9', nicSessionToken: 'tok-123' },
  });
  const r1 = await encryptExistingSecrets();
  assert.ok(r1.updated >= 1);
  const row = await prisma.business.findUnique({ where: { id: biz.id } });
  assert.ok(isEncrypted(row!.nicPassword));
  assert.ok(isEncrypted(row!.nicSessionToken));
  assert.equal(decryptField(row!.nicPassword), 'PlainPass#9');
  assert.equal(decryptField(row!.nicSessionToken), 'tok-123');
  const again = await prisma.business.findUnique({ where: { id: biz.id } });
  await encryptExistingSecrets();
  const after = await prisma.business.findUnique({ where: { id: biz.id } });
  assert.equal(after!.nicPassword, again!.nicPassword, 'already-encrypted rows are not touched');
});

test('API responses never include the portal password, token or hashes', () => {
  const body = { business: { id: 'b', nicPassword: 'enc:v1:x', nicSessionToken: 't', name: 'Shop' },
    list: [{ passwordHash: 'h', pinHash: 'p', ok: 1 }] };
  const out = stripSecretFields(structuredClone(body)) as any;
  assert.equal(out.business.nicPassword, undefined);
  assert.equal(out.business.nicSessionToken, undefined);
  assert.equal(out.business.name, 'Shop');
  assert.equal(out.list[0].passwordHash, undefined);
  assert.equal(out.list[0].ok, 1);

});
