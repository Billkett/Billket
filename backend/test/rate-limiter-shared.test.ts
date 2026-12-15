import { test } from 'node:test';
import assert from 'node:assert/strict';
import { LoginRateLimiter, pruneRateLimits } from '../src/lib/rate_limiter.js';
import { prisma } from '../src/services/db.js';

test('lockouts are kept in the database: shared by two servers and kept after a restart', async () => {
  // Two limiter objects with the same name = two API servers (or one before and after a restart).
  const serverA = new LoginRateLimiter({ name: 'shared-test', maxAttempts: 3, windowMs: 60_000, lockoutMs: 60_000 });
  const serverB = new LoginRateLimiter({ name: 'shared-test', maxAttempts: 3, windowMs: 60_000, lockoutMs: 60_000 });
  await serverA.reset();
  assert.equal((await serverA.recordFailure('phone:9000000001')).remainingAttempts, 2);
  assert.equal((await serverB.recordFailure('phone:9000000001')).remainingAttempts, 1);
  const third = await serverA.recordFailure('phone:9000000001');
  assert.equal(third.blocked, true);
  assert.equal((await serverB.isBlocked('phone:9000000001')).blocked, true, 'server B sees the lock');
  const restarted = new LoginRateLimiter({ name: 'shared-test', maxAttempts: 3, windowMs: 60_000, lockoutMs: 60_000 });
  assert.equal((await restarted.isBlocked('phone:9000000001')).blocked, true, 'restart keeps the lock');
  // Parallel failures from both servers are all counted.
  await serverA.reset();
  await Promise.all([serverA.recordFailure('phone:9000000002'), serverB.recordFailure('phone:9000000002')]);
  const row = await prisma.rateLimitBucket.findUnique({ where: { key: 'shared-test:phone:9000000002' } });
  assert.equal(row?.count, 2);
  // A correct login clears the count.
  await serverB.recordSuccess('phone:9000000002');
  assert.equal(await prisma.rateLimitBucket.count({ where: { key: 'shared-test:phone:9000000002' } }), 0);
});

test('cleanup removes only finished, unlocked counters', async () => {
  const old = new Date(Date.now() - 2 * 24 * 60 * 60 * 1000);
  await prisma.rateLimitBucket.createMany({ data: [
    { key: 'prune:done', count: 1, firstAttempt: old },
    { key: 'prune:locked', count: 3, firstAttempt: old, blockedUntil: new Date(Date.now() + 60_000) },
    { key: 'prune:fresh', count: 1, firstAttempt: new Date() },
  ] });
  await pruneRateLimits();
  const left = (await prisma.rateLimitBucket.findMany({ where: { key: { startsWith: 'prune:' } } })).map((r) => r.key).sort();
  assert.deepEqual(left, ['prune:fresh', 'prune:locked']);
});
