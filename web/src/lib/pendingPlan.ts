/**
 * A paid plan picked on the home page before signing in. It is kept through sign-in (and business setup
 * for a brand-new account) so checkout for that plan opens straight after, instead of the choice being lost.
 */
const KEY = 'billket.pending-plan'
const MAX_AGE_MS = 24 * 60 * 60 * 1000
export const PAID_TIERS = ['starter', 'silver', 'gold', 'business_pro'] as const

export function isPaidTier(tier: string | null | undefined): tier is (typeof PAID_TIERS)[number] {
  return !!tier && (PAID_TIERS as readonly string[]).includes(tier)
}

export function rememberPlan(tier: string | null | undefined, now = Date.now()) {
  if (!isPaidTier(tier)) return
  try { localStorage.setItem(KEY, JSON.stringify({ tier, at: now })) } catch { /* storage blocked: the choice is simply not kept */ }
}

/** The remembered plan, if any and not older than a day. */
export function pendingPlan(now = Date.now()): string | null {
  try {
    const raw = localStorage.getItem(KEY)
    if (!raw) return null
    const value = JSON.parse(raw) as { tier?: string; at?: number }
    if (!isPaidTier(value.tier) || typeof value.at !== 'number' || now - value.at > MAX_AGE_MS) { localStorage.removeItem(KEY); return null }
    return value.tier
  } catch { return null }
}

export function clearPendingPlan() {
  try { localStorage.removeItem(KEY) } catch { /* nothing to clear */ }
}
