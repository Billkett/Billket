import { prisma } from './db.js';
import { buildXlsx, type Cell } from '../lib/xlsx.js';

/**
 * Admin panel numbers: who subscribes, to what, whether they have paid, their GST numbers and who referred them.
 * "Paid" = a paid plan that has not run out. "Expired" = had a paid plan that ran out (an unpaid renewal).
 */

export type PayState = 'free' | 'paid' | 'expired';
const PAID_TIERS = (tier: string) => tier !== 'free';

export function payStateOf(tier: string, expiresAt: Date | null, now = new Date()): PayState {
  if (!PAID_TIERS(tier)) return 'free';
  return expiresAt && expiresAt.getTime() > now.getTime() ? 'paid' : 'expired';
}

export async function subscriberStats() {
  const now = new Date();
  const [businesses, orders, invoices] = await Promise.all([
    prisma.business.findMany({ select: { subscriptionTier: true, subscriptionExpiresAt: true, gstin: true, referredBy: true } }),
    prisma.subscriptionOrder.groupBy({ by: ['status'], _count: { id: true }, _sum: { amount: true } }),
    prisma.subscriptionInvoice.groupBy({ by: ['emailStatus'], _count: { id: true } }),
  ]);
  const byTier = new Map<string, number>();
  const pay = { free: 0, paid: 0, expired: 0 };
  let withGst = 0, referred = 0;
  for (const b of businesses) {
    byTier.set(b.subscriptionTier, (byTier.get(b.subscriptionTier) ?? 0) + 1);
    pay[payStateOf(b.subscriptionTier, b.subscriptionExpiresAt, now)]++;
    if (b.gstin) withGst++;
    if (b.referredBy) referred++;
  }
  const orderCounts: Record<string, number> = {};
  let revenueInPaise = 0;
  for (const row of orders) {
    orderCounts[row.status] = row._count.id;
    if (row.status === 'paid') revenueInPaise += row._sum.amount ?? 0;
  }
  const mail: Record<string, number> = {};
  for (const row of invoices) mail[row.emailStatus] = row._count.id;
  return {
    totalSubscribers: businesses.length,
    freeUsers: pay.free,
    paidActive: pay.paid,
    paidExpired: pay.expired,
    withGstNumber: withGst,
    referred,
    byTier: [...byTier.entries()].map(([tier, count]) => ({ tier, count })).sort((a, b) => b.count - a.count),
    payments: { paid: orderCounts.paid ?? 0, created: orderCounts.created ?? 0, failed: orderCounts.failed ?? 0, revenueInPaise },
    invoiceEmails: mail,
  };
}

export type SubscriberRow = {
  businessId: string; businessName: string; ownerName: string | null; phone: string | null; email: string | null;
  city: string | null; state: string | null; tier: string; payState: PayState; expiresAt: string | null;
  gstin: string | null; subscriptionGstin: string | null; referredBy: string | null;
  lastPaymentStatus: string | null; lastPaymentAt: string | null; lastPaymentPaise: number | null; invoiceNumber: string | null; invoiceEmail: string | null;
  createdAt: string;
};

export type SubscriberFilter = { q?: string; tier?: string; pay?: string; hasGst?: boolean; limit?: number; offset?: number };

export async function listSubscribers(filter: SubscriberFilter = {}): Promise<{ total: number; rows: SubscriberRow[] }> {
  const now = new Date();
  const and: any[] = [];
  if (filter.q?.trim()) {
    const q = filter.q.trim();
    and.push({ OR: ['name', 'ownerName', 'phone', 'email', 'gstin', 'referredBy', 'city'].map((field) => ({ [field]: { contains: q } })) });
  }
  if (filter.tier) and.push({ subscriptionTier: filter.tier });
  if (filter.pay === 'free') and.push({ subscriptionTier: 'free' });
  if (filter.pay === 'paid') and.push({ subscriptionTier: { not: 'free' } }, { subscriptionExpiresAt: { gt: now } });
  if (filter.pay === 'expired') and.push({ subscriptionTier: { not: 'free' } }, { OR: [{ subscriptionExpiresAt: null }, { subscriptionExpiresAt: { lte: now } }] });
  if (filter.hasGst) and.push({ gstin: { not: null } });
  const where: any = and.length ? { AND: and } : {};
  const take = Math.min(Math.max(filter.limit ?? 50, 1), 50000);
  const [total, businesses] = await Promise.all([
    prisma.business.count({ where }),
    prisma.business.findMany({
      where, orderBy: { createdAt: 'desc' }, take, skip: filter.offset ?? 0,
      include: {
        owner: { select: { email: true } },
        subscriptionOrders: { orderBy: { createdAt: 'desc' }, take: 8, include: { invoice: { select: { number: true, emailStatus: true } } } },
      },
    }),
  ]);
  const rows = businesses.map((b): SubscriberRow => {
    const latest = b.subscriptionOrders[0];
    const order = b.subscriptionOrders.find((o) => o.status === 'paid') ?? latest; // money and invoice come from the last paid order
    const ownerEmail = b.owner?.email && !/@phone\.billapp\.in$/i.test(b.owner.email) ? b.owner.email : null;
    return {
      businessId: b.id, businessName: b.name, ownerName: b.ownerName, phone: b.phone, email: b.email || ownerEmail,
      city: b.city, state: b.state, tier: b.subscriptionTier, payState: payStateOf(b.subscriptionTier, b.subscriptionExpiresAt, now),
      expiresAt: b.subscriptionExpiresAt?.toISOString() ?? null, gstin: b.gstin, subscriptionGstin: order?.customerGstin ?? null,
      referredBy: b.referredBy ?? order?.referredBy ?? null, lastPaymentStatus: latest?.status ?? null,
      lastPaymentAt: order?.paidAt?.toISOString() ?? null, lastPaymentPaise: order?.status === 'paid' ? order.amount : null,
      invoiceNumber: order?.invoice?.number ?? null, invoiceEmail: order?.invoice?.emailStatus ?? null, createdAt: b.createdAt.toISOString(),
    };
  });
  return { total, rows };
}

const PAY_LABEL: Record<PayState, string> = { free: 'Free plan', paid: 'Paid', expired: 'Expired / unpaid' };
const day = (iso: string | null) => (iso ? iso.slice(0, 10) : '');

/** The whole subscriber list as an Excel file. */
export async function exportSubscribersXlsx(filter: SubscriberFilter = {}): Promise<Uint8Array> {
  const { rows } = await listSubscribers({ ...filter, limit: 50000, offset: 0 });
  const header = ['Business', 'Owner', 'Phone', 'Email', 'City', 'State', 'Plan', 'Payment status', 'Plan valid till', 'GST number (business)', 'GST number (given at checkout)',
    'Referred by', 'Last payment', 'Last payment date', 'Last payment amount (₹)', 'Invoice number', 'Invoice email', 'Joined'];
  const data: Cell[][] = rows.map((r) => [r.businessName, r.ownerName, r.phone, r.email, r.city, r.state, r.tier, PAY_LABEL[r.payState], day(r.expiresAt), r.gstin,
    r.subscriptionGstin, r.referredBy, r.lastPaymentStatus, day(r.lastPaymentAt), r.lastPaymentPaise == null ? null : r.lastPaymentPaise / 100, r.invoiceNumber, r.invoiceEmail, day(r.createdAt)]);
  return buildXlsx('Subscribers', header, data);
}
