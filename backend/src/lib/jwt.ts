import { randomUUID } from 'node:crypto';
import crypto from 'node:crypto';
import jwt from 'jsonwebtoken';
import { config } from '../config.js';

// The HMAC key is built once. Passing the secret as a plain string made the
// jsonwebtoken library try (and fail) to parse it as a public key on every
// request: the load test showed that alone used ~32% of the server's CPU.
let hmacKey: crypto.KeyObject | null = null;
let hmacKeyFor = '';
function key(): crypto.KeyObject {
  if (!hmacKey || hmacKeyFor !== config.jwtSecret) {
    hmacKey = crypto.createSecretKey(Buffer.from(config.jwtSecret, 'utf8'));
    hmacKeyFor = config.jwtSecret;
  }
  return hmacKey;
}

export function signAccessToken(payload: Record<string, unknown>): string {
  // Mobile business apps require long-lived sessions (90 days).
  // tokenVersion is checked against the database on protected requests.
  // sid: a fresh id for every sign-in, so each phone is told apart (request limits)
  // even when two phones sign in within the same second.
  const claims = 'sid' in payload ? payload : { ...payload, sid: randomUUID() };
  return jwt.sign(claims, key(), { expiresIn: '90d', algorithm: 'HS256' });
}

export function verifyAccessToken(token: string): Record<string, unknown> {
  return jwt.verify(token, key(), { algorithms: ['HS256'] }) as Record<string, unknown>;
}

export function verifyExpiredToken(token: string): Record<string, unknown> {
  return jwt.verify(token, key(), { ignoreExpiration: true, algorithms: ['HS256'] }) as Record<string, unknown>;
}
