import test from 'node:test';
import assert from 'node:assert/strict';
import type { AddressInfo } from 'node:net';
import { app } from '../src/server.js';
import { givePlan } from './plan-helper.js';

// Live updates: a change saved by one device reaches the other devices of the same
// business at once (as a "changes" signal), never another business.

async function owner(label: string, ip: string) {
  const reg = await app.inject({
    method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': ip },
    payload: { name: label, email: `${label}-${Date.now()}@example.com`, password: 'owner-password-1', businessName: `${label} Shop` },
  });
  assert.equal(reg.statusCode, 201, reg.body);
  const token = reg.json().token as string;
  const id = (await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: { authorization: `Bearer ${token}` } })).json()[0].id as string;
  await givePlan(id, 'silver');
  return { id, token };
}

type Listener = { events: any[]; ready: Promise<void>; stop: () => void; waitFor: (n: number, ms?: number) => Promise<void> };

function listen(base: string, o: { id: string; token: string }, client: string): Listener {
  const ac = new AbortController();
  const events: any[] = [];
  let resolveReady!: () => void;
  const ready = new Promise<void>((r) => { resolveReady = r; });
  (async () => {
    const res = await fetch(`${base}/api/v1/sync/live`, {
      headers: { authorization: `Bearer ${o.token}`, 'x-business-id': o.id, 'x-live-client': client },
      signal: ac.signal,
    });
    assert.equal(res.status, 200);
    assert.match(res.headers.get('content-type') ?? '', /text\/event-stream/);
    const reader = res.body!.getReader();
    const dec = new TextDecoder();
    let buf = '';
    for (;;) {
      const { value, done } = await reader.read();
      if (done) break;
      buf += dec.decode(value, { stream: true });
      let i;
      while ((i = buf.indexOf('\n\n')) >= 0) {
        const block = buf.slice(0, i);
        buf = buf.slice(i + 2);
        const name = /^event: (.+)$/m.exec(block)?.[1];
        const data = /^data: (.+)$/m.exec(block)?.[1];
        if (name === 'ready') resolveReady();
        if (name === 'changes' && data) events.push(JSON.parse(data));
      }
    }
  })().catch(() => { /* aborted */ });
  const waitFor = async (n: number, ms = 3000) => {
    const end = Date.now() + ms;
    while (events.length < n && Date.now() < end) await new Promise((r) => setTimeout(r, 25));
  };
  return { events, ready, stop: () => ac.abort(), waitFor };
}

function push(o: { id: string; token: string }, client: string, names: string[]) {
  return app.inject({
    method: 'POST', url: '/api/v1/sync/push',
    headers: { authorization: `Bearer ${o.token}`, 'x-business-id': o.id, 'x-live-client': client },
    payload: { items: names.map((n) => ({ businessId: o.id, entity: 'customer', entityId: `c-${n}`, op: 'create', payload: JSON.stringify({ uid: `c-${n}`, name: n }) })) },
  });
}

test('Live updates between devices', async (t) => {
  await app.listen({ port: 0, host: '127.0.0.1' });
  const base = `http://127.0.0.1:${(app.server.address() as AddressInfo).port}`;
  t.after(() => app.close());

  const shop = await owner('live-shop', '10.71.0.1');
  const other = await owner('live-other', '10.71.0.2');

  await t.test('a change on one device reaches the other device once, naming who made it', async () => {
    const phoneA = listen(base, shop, 'phone-A-123');
    const stranger = listen(base, other, 'phone-X-123');
    await Promise.all([phoneA.ready, stranger.ready]);

    const r = await push(shop, 'web-tab-B-123', ['Asha', 'Bala', 'Chitra']);
    assert.equal(r.statusCode, 202, r.body);
    await phoneA.waitFor(1);
    await new Promise((res) => setTimeout(res, 400));
    assert.equal(phoneA.events.length, 1, 'three records in one upload are one signal');
    assert.equal(phoneA.events[0].type, 'changes');
    assert.equal(phoneA.events[0].source, 'web-tab-B-123', 'the sender can ignore its own change');
    assert.equal(stranger.events.length, 0, 'another business hears nothing');
    phoneA.stop();
    stranger.stop();
  });

  await t.test('the signal carries no business data', async () => {
    const phoneA = listen(base, shop, 'phone-A-456');
    await phoneA.ready;
    await push(shop, 'phone-C-456', ['Secret Customer']);
    await phoneA.waitFor(1);
    assert.equal(phoneA.events.length, 1);
    assert.doesNotMatch(JSON.stringify(phoneA.events[0]), /Secret/);
    assert.deepEqual(Object.keys(phoneA.events[0]).sort(), ['at', 'source', 'type']);
    phoneA.stop();
  });

  await t.test('signing in is required, and only for your own business', async () => {
    const noAuth = await fetch(`${base}/api/v1/sync/live`, { headers: { 'x-business-id': shop.id } });
    assert.equal(noAuth.status, 401);
    await noAuth.body?.cancel();
    const wrong = await fetch(`${base}/api/v1/sync/live`, { headers: { authorization: `Bearer ${other.token}`, 'x-business-id': shop.id } });
    assert.equal(wrong.status, 400);
    await wrong.body?.cancel();
  });
});
