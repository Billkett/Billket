// Live-update relay between API servers, using PostgreSQL LISTEN/NOTIFY.
//
// With one API server this is not needed (and not started). With several
// servers behind a load balancer, a change saved on server 2 must reach the
// phones and web tabs connected to server 1, and server 1 must drop its cached
// report figures. Every server LISTENs on one channel; each signal carries only
// the business id and "something changed" — never records — and devices then
// pull the data through the normal signed-in sync.
//
// Uses the database the servers already share, so there is no extra service to
// run. Signals are best-effort: if one is missed, the devices' regular refresh
// still picks the change up, and nothing is ever lost from the database.
import { randomUUID } from 'node:crypto';
import pg from 'pg';
import type { LiveEvent, LiveRelay } from './liveEvents.js';

const CHANNEL = 'billket_live';
/** Postgres limits a NOTIFY payload to 8000 bytes; ours are about 150. */
const MAX_PAYLOAD = 7900;

type Wire = { s: string; b: string; k: 'c' | 'i'; e?: LiveEvent };

/** Plain connection URL: Prisma-only options (pool size, schema…) are dropped. */
export function pgUrl(databaseUrl: string): string {
  const u = new URL(databaseUrl);
  for (const k of [...u.searchParams.keys()]) if (k !== 'sslmode') u.searchParams.delete(k);
  return u.toString();
}

export class PgLiveRelay implements LiveRelay {
  readonly serverId = randomUUID();
  private client: pg.Client | null = null;
  private deliver: ((businessId: string, event: LiveEvent) => void) | null = null;
  private invalidate: ((businessId: string) => void) | null = null;
  private stopped = false;
  private retryMs = 1000;

  constructor(private readonly url: string, private readonly log: (msg: string, err?: unknown) => void = () => {}) {}

  async start(): Promise<void> {
    this.stopped = false;
    await this.connect();
  }

  async stop(): Promise<void> {
    this.stopped = true;
    const c = this.client;
    this.client = null;
    await c?.end().catch(() => undefined);
  }

  private async connect(): Promise<void> {
    if (this.stopped) return;
    const c = new pg.Client({ connectionString: this.url });
    c.on('notification', (msg) => this.onMessage(msg.payload));
    c.on('error', (err) => this.reconnect(c, err));
    c.on('end', () => this.reconnect(c));
    try {
      await c.connect();
      await c.query(`LISTEN ${CHANNEL}`);
      this.client = c;
      this.retryMs = 1000;
    } catch (err) {
      this.reconnect(c, err);
    }
  }

  private reconnect(c: pg.Client, err?: unknown): void {
    if (this.client && this.client !== c) return;
    this.client = null;
    c.removeAllListeners();
    c.end().catch(() => undefined);
    if (this.stopped) return;
    this.log('live relay disconnected; reconnecting', err);
    const wait = this.retryMs;
    this.retryMs = Math.min(this.retryMs * 2, 30_000);
    setTimeout(() => { void this.connect(); }, wait).unref();
  }

  private onMessage(payload: string | undefined): void {
    if (!payload) return;
    let w: Wire;
    try { w = JSON.parse(payload) as Wire; } catch { return; }
    if (!w || w.s === this.serverId || typeof w.b !== 'string') return; // our own signal
    if (w.k === 'c' && w.e) this.deliver?.(w.b, w.e);
    else if (w.k === 'i') this.invalidate?.(w.b);
  }

  private send(w: Omit<Wire, 's'>): void {
    const c = this.client;
    if (!c) return; // reconnecting: devices fall back to their regular refresh
    const payload = JSON.stringify({ s: this.serverId, ...w });
    if (payload.length > MAX_PAYLOAD) return;
    c.query('SELECT pg_notify($1, $2)', [CHANNEL, payload]).catch((err) => this.log('live relay send failed', err));
  }

  publish(businessId: string, event: LiveEvent): void {
    this.send({ b: businessId, k: 'c', e: event });
  }

  onRemote(deliver: (businessId: string, event: LiveEvent) => void): void {
    this.deliver = deliver;
  }

  publishInvalidate(businessId: string): void {
    this.send({ b: businessId, k: 'i' });
  }

  onRemoteInvalidate(cb: (businessId: string) => void): void {
    this.invalidate = cb;
  }
}
