import { test } from 'node:test';
import assert from 'node:assert/strict';
import { PgLiveRelay, pgUrl } from '../src/services/liveRelayPg.js';
import type { LiveEvent } from '../src/services/liveEvents.js';

// Needs a real PostgreSQL (LISTEN/NOTIFY); CI and the deploy check set PG_RELAY_TEST_URL.
const url = process.env.PG_RELAY_TEST_URL;

test('pgUrl drops Prisma-only options', () => {
  assert.equal(
    pgUrl('postgresql://u:p@db:5432/x?schema=public&connection_limit=20&pool_timeout=20&sslmode=require'),
    'postgresql://u:p@db:5432/x?sslmode=require',
  );
});

test('a change on server 2 reaches devices and clears cache on server 1', { skip: !url }, async () => {
  const s1 = new PgLiveRelay(url!);
  const s2 = new PgLiveRelay(url!);
  const got1: Array<[string, LiveEvent]> = [];
  const got2: Array<[string, LiveEvent]> = [];
  const inval1: string[] = [];
  s1.onRemote((b, e) => got1.push([b, e]));
  s2.onRemote((b, e) => got2.push([b, e]));
  s1.onRemoteInvalidate((b) => inval1.push(b));
  await s1.start();
  await s2.start();
  try {
    const ev: LiveEvent = { type: 'changes', at: new Date().toISOString(), source: 'staff-phone' };
    s2.publish('biz-1', ev);
    s2.publishInvalidate('biz-2');
    const until = Date.now() + 5000;
    while ((got1.length < 1 || inval1.length < 1) && Date.now() < until) await new Promise((r) => setTimeout(r, 50));
    assert.deepEqual(got1, [['biz-1', ev]], 'server 1 receives the change');
    assert.deepEqual(inval1, ['biz-2'], 'server 1 drops its cache');
    assert.equal(got2.length, 0, 'a server ignores its own signal');
  } finally {
    await s1.stop();
    await s2.stop();
  }
});
