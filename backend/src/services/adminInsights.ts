import { prisma } from './db.js';
import { payStateOf } from './adminReports.js';

/** Numbers and lists behind the admin panel's Dashboard, Payments, Renewals, Referrals and shop profile pages. */

const DAY = 86_400_000;
const dayKey = (d: Date) => d.toISOString().slice(0, 10);

/** One bucket per day (or per week for long ranges) so a chart always has about 30-60 points. */
export function bucketKeys(from: Date, to: Date, days: number): { keys: string[]; keyOf: (d: Date) => string } {
  const weekly = days > 120;
  const startOfWeek = (d: Date) => { const x = new Date(Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate())); x.setUTCDate(x.getUTCDate() - ((x.getUTCDay() + 6) % 7)); return x; };
  const keyOf = (d: Date) => dayKey(weekly ? startOfWeek(d) : d);
  const keys: string[] = [];
  for (let t = (weekly ? startOfWeek(from) : from).getTime(); t <= to.getTime(); t += weekly ? 7 * DAY : DAY) {
    const k = dayKey(new Date(t));
    if (!keys.includes(k)) keys.push(k);
  }
  return { keys, keyOf };
}

const pct = (now: number, before: number) => (before === 0 ? (now > 0 ? 100 : 0) : Math.round(((now - before) / before) * 1000) / 10);

export async function dashboardInsights(daysRaw: number, now = new Date()) {
  const days = [7, 30, 90, 365].includes(daysRaw) ? daysRaw : 30;
  const since = new Date(now.getTime() - days * DAY);
  const before = new Date(since.getTime() - days * DAY);
  const [businesses, orders, devices] = await Promise.all([
    prisma.business.findMany({ select: { createdAt: true, subscriptionTier: true, subscriptionExpiresAt: true, state: true } }),
    prisma.subscriptionOrder.findMany({ where: { status: 'paid', paidAt: { gte: before } }, select: { paidAt: true, amount: true, tier: true, businessId: true } }),
    prisma.deviceSyncStatus.findMany({ where: { lastSeenAt: { gte: new Date(now.getTime() - 7 * DAY) } }, select: { businessId: true } }),
  ]);
  const { keys, keyOf } = bucketKeys(since, now, days);
  const signups = new Map(keys.map((k) => [k, 0])), revenue = new Map(keys.map((k) => [k, 0]));
  let signupsNow = 0, signupsBefore = 0, revenueNow = 0, revenueBefore = 0, paidNow = 0, paidBefore = 0;
  for (const b of businesses) {
    if (b.createdAt >= since) { signupsNow++; const k = keyOf(b.createdAt); signups.set(k, (signups.get(k) ?? 0) + 1); }
    else if (b.createdAt >= before) signupsBefore++;
  }
  for (const o of orders) {
    if (!o.paidAt) continue;
    if (o.paidAt >= since) { revenueNow += o.amount; paidNow++; const k = keyOf(o.paidAt); revenue.set(k, (revenue.get(k) ?? 0) + o.amount); }
    else { revenueBefore += o.amount; paidBefore++; }
  }
  const tiers = new Map<string, number>(), states = new Map<string, number>();
  let paidActive = 0, expired = 0, free = 0, renewalsDue30 = 0;
  for (const b of businesses) {
    tiers.set(b.subscriptionTier, (tiers.get(b.subscriptionTier) ?? 0) + 1);
    const st = payStateOf(b.subscriptionTier, b.subscriptionExpiresAt, now);
    if (st === 'paid') { paidActive++; if (b.subscriptionExpiresAt!.getTime() < now.getTime() + 30 * DAY) renewalsDue30++; }
    else if (st === 'expired') expired++; else free++;
    const state = (b.state ?? '').trim();
    if (state) states.set(state, (states.get(state) ?? 0) + 1);
  }
  const total = businesses.length;
  return {
    days,
    kpis: {
      totalSubscribers: total, paidActive, expired, free, renewalsDue30,
      signups: { value: signupsNow, changePct: pct(signupsNow, signupsBefore) },
      revenueInPaise: { value: revenueNow, changePct: pct(revenueNow, revenueBefore) },
      paidOrders: { value: paidNow, changePct: pct(paidNow, paidBefore) },
      activeShops7d: new Set(devices.map((d) => d.businessId)).size,
      conversionPct: total ? Math.round(((paidActive + expired) / total) * 1000) / 10 : 0,
    },
    series: keys.map((date) => ({ date, signups: signups.get(date) ?? 0, revenueInPaise: revenue.get(date) ?? 0 })),
    planMix: [...tiers.entries()].map(([tier, count]) => ({ tier, count })).sort((a, b) => b.count - a.count),
    topStates: [...states.entries()].map(([state, count]) => ({ state, count })).sort((a, b) => b.count - a.count).slice(0, 8),
  };
}

export async function listPayments(filter: { status?: string; q?: string; limit?: number; offset?: number }) {
  const and: any[] = [];
  if (filter.status) and.push({ status: filter.status });
  if (filter.q?.trim()) {
    const q = filter.q.trim();
    and.push({ OR: [{ orderId: { contains: q } }, { paymentId: { contains: q } }, { customerGstin: { contains: q } }, { referredBy: { contains: q } }, { business: { name: { contains: q } } }] });
  }
  const where: any = and.length ? { AND: and } : {};
  const [total, rows, agg] = await Promise.all([
    prisma.subscriptionOrder.count({ where }),
    prisma.subscriptionOrder.findMany({
      where, orderBy: { createdAt: 'desc' }, take: Math.min(Math.max(filter.limit ?? 25, 1), 200), skip: filter.offset ?? 0,
      include: { business: { select: { id: true, name: true, phone: true } }, invoice: { select: { id: true, number: true, emailStatus: true } } },
    }),
    prisma.subscriptionOrder.groupBy({ by: ['status'], _count: { id: true }, _sum: { amount: true } }),
  ]);
  return {
    total,
    summary: agg.map((a) => ({ status: a.status, count: a._count.id, amountInPaise: a._sum.amount ?? 0 })),
    rows: rows.map((o) => ({
      id: o.id, orderId: o.orderId, paymentId: o.paymentId, status: o.status, tier: o.tier, amountInPaise: o.amount, createdAt: o.createdAt, paidAt: o.paidAt,
      businessId: o.business.id, businessName: o.business.name, phone: o.business.phone, customerGstin: o.customerGstin, referredBy: o.referredBy,
      invoiceId: o.invoice?.id ?? null, invoiceNumber: o.invoice?.number ?? null, invoiceEmail: o.invoice?.emailStatus ?? null,
    })),
  };
}

/** Paid plans that end within `days` (or ended in the last 30 days): who to call about renewing. */
export async function listRenewals(daysRaw: number, now = new Date()) {
  const days = [7, 30, 60, 90].includes(daysRaw) ? daysRaw : 30;
  const businesses = await prisma.business.findMany({
    where: { subscriptionTier: { not: 'free' }, subscriptionExpiresAt: { gte: new Date(now.getTime() - 30 * DAY), lte: new Date(now.getTime() + days * DAY) } },
    orderBy: { subscriptionExpiresAt: 'asc' },
    include: { owner: { select: { email: true } }, subscriptionOrders: { where: { status: 'paid' }, orderBy: { paidAt: 'desc' }, take: 1, select: { amount: true, paidAt: true } } },
  });
  const rows = businesses.map((b) => {
    const left = Math.ceil((b.subscriptionExpiresAt!.getTime() - now.getTime()) / DAY);
    return {
      businessId: b.id, businessName: b.name, ownerName: b.ownerName, phone: b.phone,
      email: b.email || (b.owner?.email && !/@phone\.billapp\.in$/i.test(b.owner.email) ? b.owner.email : null),
      tier: b.subscriptionTier, expiresAt: b.subscriptionExpiresAt!.toISOString(), daysLeft: left, overdue: left < 0,
      lastPaidInPaise: b.subscriptionOrders[0]?.amount ?? null, lastPaidAt: b.subscriptionOrders[0]?.paidAt?.toISOString() ?? null,
    };
  });
  return { days, overdue: rows.filter((r) => r.overdue).length, upcoming: rows.filter((r) => !r.overdue).length, rows };
}

export async function referralReport() {
  const businesses = await prisma.business.findMany({
    where: { referredBy: { not: null } },
    select: { id: true, name: true, referredBy: true, subscriptionTier: true, subscriptionExpiresAt: true, createdAt: true },
  });
  const paid = await prisma.subscriptionOrder.groupBy({ by: ['businessId'], where: { status: 'paid', businessId: { in: businesses.map((b) => b.id) } }, _sum: { amount: true } });
  const spent = new Map(paid.map((p) => [p.businessId, p._sum.amount ?? 0]));
  const groups = new Map<string, { name: string; shops: { id: string; name: string; tier: string; joinedAt: string; paidInPaise: number }[] }>();
  for (const b of businesses) {
    const name = (b.referredBy ?? '').trim();
    if (!name) continue;
    const key = name.toLowerCase();
    const group = groups.get(key) ?? { name, shops: [] };
    group.shops.push({ id: b.id, name: b.name, tier: b.subscriptionTier, joinedAt: b.createdAt.toISOString(), paidInPaise: spent.get(b.id) ?? 0 });
    groups.set(key, group);
  }
  const rows = [...groups.values()].map((g) => ({
    referrer: g.name, shops: g.shops.length, paying: g.shops.filter((s) => s.paidInPaise > 0).length,
    revenueInPaise: g.shops.reduce((sum, s) => sum + s.paidInPaise, 0), brought: g.shops,
  })).sort((a, b) => b.revenueInPaise - a.revenueInPaise || b.shops - a.shops);
  return { totalReferred: businesses.length, referrers: rows.length, rows };
}

/** Everything the team needs to help one shop. */
export async function shopProfile(businessId: string, now = new Date()) {
  const business = await prisma.business.findUnique({
    where: { id: businessId },
    include: {
      owner: { select: { id: true, name: true, email: true, role: true, createdAt: true } },
      subscriptionOrders: { orderBy: { createdAt: 'desc' }, take: 30, include: { invoice: { select: { id: true, number: true, emailStatus: true } } } },
      _count: { select: { invoices: true, customers: true, products: true, suppliers: true, payments: true, expenses: true, syncQueue: true } },
    },
  });
  if (!business) return null;
  const [devices, notes, activity, failedSync, lastInvoice, staff] = await Promise.all([
    prisma.deviceSyncStatus.findMany({ where: { businessId }, orderBy: { lastSeenAt: 'desc' }, take: 20 }),
    prisma.adminNote.findMany({ where: { businessId }, orderBy: { createdAt: 'desc' }, take: 50 }),
    prisma.auditLog.findMany({ where: { businessId }, orderBy: { createdAt: 'desc' }, take: 15, include: { actor: { select: { name: true, email: true } } } }),
    prisma.syncQueueItem.count({ where: { businessId, status: 'failed' } }),
    prisma.invoice.findFirst({ where: { businessId }, orderBy: { createdAt: 'desc' }, select: { createdAt: true, number: true } }),
    prisma.staffAccount.count({ where: { businessId } }),
  ]);
  const { nicPassword: _a, nicSessionToken: _b, nicTokenExpiresAt: _c, ewbPassword: _d, ewbSessionToken: _e, ewbTokenExpiresAt: _f, ...safe } = business as any;
  return {
    business: { ...safe, subscriptionOrders: undefined, owner: undefined },
    owner: business.owner,
    payState: payStateOf(business.subscriptionTier, business.subscriptionExpiresAt, now),
    orders: business.subscriptionOrders.map((o) => ({ id: o.id, orderId: o.orderId, paymentId: o.paymentId, status: o.status, tier: o.tier, amountInPaise: o.amount, createdAt: o.createdAt, paidAt: o.paidAt,
      customerGstin: o.customerGstin, referredBy: o.referredBy, invoiceId: o.invoice?.id ?? null, invoiceNumber: o.invoice?.number ?? null, invoiceEmail: o.invoice?.emailStatus ?? null })),
    counts: { ...business._count, staff, failedSync },
    devices, notes, activity, lastBillAt: lastInvoice?.createdAt ?? null,
  };
}

export async function addNote(businessId: string, author: { id: string | null; name: string }, text: string) {
  const clean = text.trim().slice(0, 2000);
  if (!clean) throw new Error('EMPTY_NOTE');
  const exists = await prisma.business.findUnique({ where: { id: businessId }, select: { id: true } });
  if (!exists) throw new Error('BUSINESS_NOT_FOUND');
  return prisma.adminNote.create({ data: { businessId, authorId: author.id, authorName: author.name, text: clean } });
}
