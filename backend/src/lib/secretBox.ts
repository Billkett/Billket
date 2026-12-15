/**
 * Encrypts secrets kept in the database (GST portal password and session token) with AES-256-GCM.
 *
 * Key: DATA_ENCRYPTION_KEY (32 bytes as 64 hex characters or base64), kept outside the database,
 * for example in AWS Secrets Manager. Without it the key is derived from JWT_SECRET, so a database
 * leak alone still reveals nothing; set DATA_ENCRYPTION_KEY in production so rotating JWT_SECRET
 * never makes saved passwords unreadable.
 *
 * Stored form: "enc:v1:" + base64(iv | tag | ciphertext). A value without that prefix is an older
 * plain-text value: it is still read, and is encrypted the next time it is saved.
 */
import crypto from 'node:crypto';
import { config } from '../config.js';

const PREFIX = 'enc:v1:';

function loadKey(): Buffer {
  const raw = (process.env.DATA_ENCRYPTION_KEY ?? '').trim();
  if (raw) {
    const key = /^[0-9a-f]{64}$/i.test(raw) ? Buffer.from(raw, 'hex') : Buffer.from(raw, 'base64');
    if (key.length !== 32) throw new Error('DATA_ENCRYPTION_KEY must be 32 bytes (64 hex characters or base64)');
    return key;
  }
  return Buffer.from(crypto.hkdfSync('sha256', config.jwtSecret, 'billket', 'billket-secret-box-v1', 32));
}

let cachedKey: Buffer | null = null;
const key = () => (cachedKey ??= loadKey());

/** Whether DATA_ENCRYPTION_KEY is set (production should set it). */
export const hasDedicatedEncryptionKey = () => !!(process.env.DATA_ENCRYPTION_KEY ?? '').trim();

export function sealSecret(plain: string | null | undefined): string | null {
  if (plain == null || plain === '') return plain ?? null;
  if (plain.startsWith(PREFIX)) return plain;
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv('aes-256-gcm', key(), iv);
  const body = Buffer.concat([cipher.update(plain, 'utf8'), cipher.final()]);
  return PREFIX + Buffer.concat([iv, cipher.getAuthTag(), body]).toString('base64');
}

/** The plain value; null when it cannot be decrypted (wrong key or damaged), never the ciphertext. */
export function openSecret(stored: string | null | undefined): string | null {
  if (stored == null || stored === '') return stored ?? null;
  if (!stored.startsWith(PREFIX)) return stored; // older plain-text value
  try {
    const data = Buffer.from(stored.slice(PREFIX.length), 'base64');
    const decipher = crypto.createDecipheriv('aes-256-gcm', key(), data.subarray(0, 12));
    decipher.setAuthTag(data.subarray(12, 28));
    return Buffer.concat([decipher.update(data.subarray(28)), decipher.final()]).toString('utf8');
  } catch {
    return null;
  }
}

/** A business row without its stored secrets, for sending to phones and the web. */
export function withoutSecrets<T extends Record<string, unknown>>(business: T): Omit<T, 'nicPassword' | 'nicSessionToken' | 'nicTokenExpiresAt'> & { nicConfigured: boolean };
export function withoutSecrets(business: null | undefined): null;
export function withoutSecrets<T extends Record<string, unknown>>(business: T | null | undefined) {
  if (!business) return null;
  const { nicPassword, nicSessionToken, nicTokenExpiresAt, ...rest } = business as T & { nicPassword?: unknown; nicSessionToken?: unknown; nicTokenExpiresAt?: unknown };
  return { ...rest, nicConfigured: !!nicPassword } as Omit<T, 'nicPassword' | 'nicSessionToken' | 'nicTokenExpiresAt'> & { nicConfigured: boolean };
}
