import test from 'node:test';
import assert from 'node:assert/strict';
import { app } from '../src/server.js';

test('/health/ready answers ready when the database is reachable, without login', async () => {
  const res = await app.inject({ method: 'GET', url: '/health/ready' });
  assert.equal(res.statusCode, 200);
  assert.deepEqual(res.json(), { ready: true });
});
