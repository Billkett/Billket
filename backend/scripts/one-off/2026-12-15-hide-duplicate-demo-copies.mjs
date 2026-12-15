// Hides extra copies of items and customers (never deletes). Demo store: all extra copies.
// BALAJI ENTERPRISE: only extra copies that no bill uses. Keeper = oldest copy (with an id first).
import { prisma } from '/app/dist/services/db.js';
import { enqueueSync } from '/app/dist/services/sync.js';
const DRY = process.argv[2] !== 'apply';
const businesses = await prisma.business.findMany({ where: { name: { in: ['Billket Superstore', 'BALAJI ENTERPRISE'] } }, select: { id: true, name: true } });
const norm = (s) => String(s ?? '').trim().toLowerCase();
const order = (a, b) => (a.syncUid ? 0 : 1) - (b.syncUid ? 0 : 1) || a.createdAt - b.createdAt || (a.id < b.id ? -1 : 1);
let total = { product: 0, customer: 0, viaSync: 0, skippedUsed: 0 };
for (const biz of businesses) {
  const demo = biz.name === 'Billket Superstore';
  for (const kind of ['product', 'customer']) {
    const rows = kind === 'product'
      ? await prisma.product.findMany({ where: { businessId: biz.id, inactive: false } })
      : await prisma.customer.findMany({ where: { businessId: biz.id, inactive: false } });
    const groups = new Map();
    for (const r of rows) {
      const k = kind === 'product' ? norm(r.name) : `${norm(r.name)}|${String(r.phone ?? '').trim()}`;
      (groups.get(k) ?? groups.set(k, []).get(k)).push(r);
    }
    for (const [k, g] of groups) {
      if (g.length < 2) continue;
      g.sort(order);
      for (const extra of g.slice(1)) {
        const used = kind === 'product'
          ? await prisma.invoiceItem.count({ where: { productId: extra.id } })
          : await prisma.invoice.count({ where: { customerId: extra.id } });
        if (!demo && used > 0) { total.skippedUsed++; continue; }
        total[kind]++;
        if (extra.syncUid) total.viaSync++;
        if (DRY) continue;
        if (extra.syncUid) {
          await enqueueSync({ businessId: biz.id, entity: kind, entityId: extra.syncUid, op: 'upsert',
            payload: JSON.stringify({ uid: extra.syncUid, inactive: 1, originDevice: 'server-cleanup' }),
            idempotencyKey: `cleanup-dup-2026-12-15#${kind}#${extra.syncUid}`, source: 'server-cleanup' });
        }
        if (kind === 'product') await prisma.product.update({ where: { id: extra.id }, data: { inactive: true } });
        else await prisma.customer.update({ where: { id: extra.id }, data: { inactive: true } });
      }
    }
  }
}
console.log(DRY ? 'DRY RUN' : 'APPLIED', JSON.stringify(total));
await prisma.$disconnect();
