/**
 * Short cache of "does this business's plan allow cloud sync/backup?".
 * Every upload asks; the answer needs 2-3 database reads. Entries live 30 s
 * and are cleared at once when a plan is bought or changed.
 */
const cache = new Map<string, { ok: boolean; at: number }>();
export const PLAN_CACHE_MS = 30_000;

export function getCachedPlan(key: string): boolean | undefined {
  if (process.env.NODE_ENV === 'test') return undefined;
  const hit = cache.get(key);
  return hit && Date.now() - hit.at < PLAN_CACHE_MS ? hit.ok : undefined;
}

export function setCachedPlan(key: string, ok: boolean): void {
  if (cache.size > 50_000) cache.clear();
  cache.set(key, { ok, at: Date.now() });
}

export function clearPlanCache(businessId?: string): void {
  if (!businessId) return cache.clear();
  cache.delete(`${businessId}:sync`);
  cache.delete(`${businessId}:backup`);
}
