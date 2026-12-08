import test from 'node:test';
import assert from 'node:assert/strict';
import { Writable } from 'node:stream';
import Fastify from 'fastify';
import { loggerOptions } from '../src/lib/logger.js';

test('production logs are JSON and never contain passwords, tokens or query strings', async () => {
  const lines: string[] = [];
  const stream = new Writable({
    write(chunk, _enc, cb) {
      lines.push(chunk.toString());
      cb();
    },
  });
  const opts = loggerOptions('production') as Record<string, unknown>;
  const app = Fastify({ logger: { ...opts, stream } as any });
  app.post('/login', async (request) => {
    request.log.info({ body: request.body, user: { password: 'hunter2', pin: '1234' } }, 'login attempt');
    return { ok: true };
  });
  await app.inject({
    method: 'POST',
    url: '/login?token=SECRET-IN-QUERY',
    headers: { authorization: 'Bearer SECRET-JWT', 'x-real-ip': '1.2.3.4' },
    payload: { phone: '9876543210', password: 'hunter2', otp: '908172', gstPassword: 'gst-secret' },
  });
  await app.close();

  const all = lines.join('');
  for (const secret of ['hunter2', 'SECRET-JWT', 'SECRET-IN-QUERY', '908172', 'gst-secret', '"pin":"1234"']) {
    assert.ok(!all.includes(secret), `log leaked ${secret}`);
  }
  assert.ok(all.includes('[hidden]'));
  for (const line of lines) JSON.parse(line); // every line is JSON
  const reqLine = lines.map((l) => JSON.parse(l)).find((l) => l.req);
  assert.equal(reqLine.req.url, '/login');
  assert.equal(reqLine.req.ip, '1.2.3.4');
  assert.equal(reqLine.level, 'info');
});
