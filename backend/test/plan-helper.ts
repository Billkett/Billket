import { prisma } from '../src/services/db.js';

/** Puts a test business on an active plan (sync needs Silver+, backup Starter+). */
export async function givePlan(businessId: string, tier: 'starter' | 'silver' = 'silver') {
  await prisma.business.update({
    where: { id: businessId },
    data: { subscriptionTier: tier, subscriptionStatus: 'active', subscriptionExpiresAt: new Date(Date.now() + 200 * 86400000) },
  });
}
