// Live updates: tells every open phone and web tab of a business, within a moment,
// that something changed, so they fetch it straight away instead of waiting for
// their next scheduled refresh.
//
// Only a "something changed" signal is sent, never data: each device then pulls the
// changes through the normal authenticated sync, so nothing here can leak a record.
//
// The hub is in memory, which is right for one API server. With several servers
// behind a load balancer, server.ts starts the PostgreSQL relay (liveRelayPg.ts)
// when API_INSTANCES > 1 or LIVE_RELAY=postgres, so a change on one server
// reaches devices connected to another and clears every server's report cache.

export type LiveEvent = {
  type: 'changes';
  /** Server time of the change, ISO. */
  at: string;
  /** The device that made the change (it already has it), or null when unknown/mixed. */
  source: string | null;
};

type Listener = (event: LiveEvent) => void;

export interface LiveRelay {
  publish(businessId: string, event: LiveEvent): void;
  /** Called once; the relay delivers events published on other servers. */
  onRemote(deliver: (businessId: string, event: LiveEvent) => void): void;
  /** Optional: tells the other servers to drop cached data for a business. */
  publishInvalidate?(businessId: string): void;
  onRemoteInvalidate?(cb: (businessId: string) => void): void;
}

/** Most connections one business may hold open (phones + web tabs). */
export const MAX_PER_BUSINESS = 25;
/** Most connections this server holds open in total. */
export const MAX_TOTAL = 20_000;
/** Changes inside this window are sent as one signal (a 50-record upload = 1 signal). */
export const COALESCE_MS = 250;

const listeners = new Map<string, Set<Listener>>();
const pending = new Map<string, { timer: NodeJS.Timeout; sources: Set<string | null> }>();
let total = 0;
let relay: LiveRelay | null = null;

export function setLiveRelay(r: LiveRelay | null): void {
  relay = r;
  // A change saved on another server: drop this server's cached figures too,
  // then tell this server's devices.
  r?.onRemote((businessId, event) => { runHooks(businessId); deliverLocal(businessId, event); });
  r?.onRemoteInvalidate?.((businessId) => runHooks(businessId));
}

function runHooks(businessId: string): void {
  for (const hook of changeHooks) { try { hook(businessId); } catch { /* never block a save */ } }
}

/**
 * Drops cached data for a business on this server and every other server
 * (used after writes that don't go through sync, e.g. web forms).
 */
export function invalidateEverywhere(businessId: string): void {
  if (!businessId) return;
  runHooks(businessId);
  relay?.publishInvalidate?.(businessId);
}

export function liveConnectionCount(businessId?: string): number {
  return businessId ? listeners.get(businessId)?.size ?? 0 : total;
}

/**
 * Registers a connection. Returns null when this server is full; when the business
 * is at its own limit, its oldest connection is told to close to make room.
 */
export function subscribe(
  businessId: string,
  listener: Listener,
  onEvicted?: () => void,
): (() => void) | null {
  if (total >= MAX_TOTAL) return null;
  let set = listeners.get(businessId);
  if (!set) {
    set = new Set();
    listeners.set(businessId, set);
  }
  if (set.size >= MAX_PER_BUSINESS) {
    const oldest = set.values().next().value as Listener | undefined;
    if (oldest) {
      set.delete(oldest);
      total--;
      evictors.get(oldest)?.();
      evictors.delete(oldest);
    }
  }
  set.add(listener);
  total++;
  if (onEvicted) evictors.set(listener, onEvicted);

  let active = true;
  return () => {
    if (!active) return;
    active = false;
    evictors.delete(listener);
    const s = listeners.get(businessId);
    if (s?.delete(listener)) total--;
    if (s && s.size === 0) listeners.delete(businessId);
  };
}

const evictors = new Map<Listener, () => void>();

const changeHooks = new Set<(businessId: string) => void>();

/** In-process hook run on every change (used to drop cached report data). */
export function onBusinessChanged(hook: (businessId: string) => void): () => void {
  changeHooks.add(hook);
  return () => changeHooks.delete(hook);
}

/** Signals that the business's data changed. Cheap: safe to call for every record. */
export function publish(businessId: string, source: string | null = null): void {
  if (!businessId) return;
  runHooks(businessId);
  const p = pending.get(businessId);
  if (p) {
    p.sources.add(source);
    return;
  }
  const sources = new Set<string | null>([source]);
  const timer = setTimeout(() => {
    pending.delete(businessId);
    const only = sources.size === 1 ? [...sources][0] : null;
    const event: LiveEvent = { type: 'changes', at: new Date().toISOString(), source: only };
    deliverLocal(businessId, event);
    relay?.publish(businessId, event);
  }, COALESCE_MS);
  timer.unref?.();
  pending.set(businessId, { timer, sources });
}

function deliverLocal(businessId: string, event: LiveEvent): void {
  const set = listeners.get(businessId);
  if (!set) return;
  for (const l of [...set]) {
    try {
      l(event);
    } catch {
      // A broken connection is cleaned up by its own close handler.
    }
  }
}

/** Test helper: drops every connection and pending signal. */
export function resetLiveEventsForTest(): void {
  for (const p of pending.values()) clearTimeout(p.timer);
  pending.clear();
  listeners.clear();
  evictors.clear();
  total = 0;
}
