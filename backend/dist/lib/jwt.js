import crypto from 'node:crypto';
import jwt from 'jsonwebtoken';
import { config } from '../config.js';
// The HMAC key is built once. Passing the secret as a plain string made the
// jsonwebtoken library try (and fail) to parse it as a public key on every
// request: the load test showed that alone used ~32% of the server's CPU.
let hmacKey = null;
let hmacKeyFor = '';
function key() {
    if (!hmacKey || hmacKeyFor !== config.jwtSecret) {
        hmacKey = crypto.createSecretKey(Buffer.from(config.jwtSecret, 'utf8'));
        hmacKeyFor = config.jwtSecret;
    }
    return hmacKey;
}
export function signAccessToken(payload) {
    // Mobile business apps require long-lived sessions (90 days).
    // tokenVersion is checked against the database on protected requests.
    return jwt.sign(payload, key(), { expiresIn: '90d', algorithm: 'HS256' });
}
export function verifyAccessToken(token) {
    return jwt.verify(token, key(), { algorithms: ['HS256'] });
}
export function verifyExpiredToken(token) {
    return jwt.verify(token, key(), { ignoreExpiration: true, algorithms: ['HS256'] });
}
