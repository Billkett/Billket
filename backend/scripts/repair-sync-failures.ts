/**
 * Re-processes sync changes that failed on the server (for example the
 * "Unique constraint failed on the fields: (id)" invoice failures caused by
 * phone-local ids colliding across devices) using the current, collision-safe
 * sync logic.
 *
 *   Dry run (default, read-only):  node --import tsx scripts/repair-sync-failures.ts
 *   Apply:                         node --import tsx scripts/repair-sync-failures.ts --apply
 *
 * Safety: never deletes anything. Each change is applied in its own transaction;
 * a change that still fails stays marked `failed` with the new error. Take a
 * database backup before running with --apply.
 */
import { prisma } from '../src/services/db.js';
import { isLegacyUid, payloadUid, processSyncItem } from '../src/services/sync.js';

/**
 * Identifies "the same record" across sync changes from different phones:
 * a real (non-legacy) uid when present, otherwise the business key
 * (bill number, party phone/name, product SKU/name), otherwise the local id.
 */
function recordKey(entity: string, entityId: string, payload: string | null): string {
  let p: any = null;
  try {
    p = payload ? JSON.parse(payload) : null;
  } catch {
    p = null;
  }
  const uid = payloadUid(p, entityId);
  if (uid && !isLegacyUid(uid)) return `uid:${uid}`;
  const lower = (v: unknown) => String(v ?? '').trim().toLowerCase();
  if (p) {
    if (['invoice', 'quotation', 'sales_order', 'purchase_order', 'delivery_challan'].includes(entity) && p.number) {
      return `num:${lower(p.number)}`;
    }
    if ((entity === 'customer' || entity === 'supplier') && (p.phone || p.name)) {
      return `party:${lower(p.phone) || lower(p.name)}`;
    }
    if (entity === 'product' && (p.sku || p.name)) return `product:${lower(p.sku) || lower(p.name)}`;
  }
  return `id:${entityId}`;
}

const apply = process.argv.includes('--apply');

function describe(payload: string | null): string {
  if (!payload) return '';
  try {
    const p = JSON.parse(payload);
    return [p.number && `number=${p.number}`, (p.customer_name ?? p.customerName ?? p.name) && `name=${p.customer_name ?? p.customerName ?? p.name}`, p.total !== undefined && `total=${p.total}`]
      .filter(Boolean)
      .join(' ');
  } catch {
    return '(unparseable payload)';
  }
}

async function main() {
  const failed = await prisma.syncQueueItem.findMany({
    where: { status: 'failed' },
    orderBy: [{ createdAt: 'asc' }, { id: 'asc' }],
  });

  console.log(`${failed.length} failed sync change(s). Mode: ${apply ? 'APPLY' : 'DRY RUN (no changes)'}`);
  let fixed = 0;
  let stillFailing = 0;
  let superseded = 0;

  // Newest successfully synced change per record. A failed change older than
  // that must NOT be replayed: it would overwrite newer data with stale data.
  const newestSynced = new Map<string, number>();
  const groups = new Set(failed.map((f) => `${f.businessId}\u0000${f.entity}`));
  for (const g of groups) {
    const [businessId, entity] = g.split('\u0000');
    const synced = await prisma.syncQueueItem.findMany({
      where: { businessId, entity, status: 'synced' },
      select: { entityId: true, payload: true, createdAt: true },
    });
    for (const s of synced) {
      const key = `${businessId}|${entity}|${recordKey(entity, s.entityId, s.payload)}`;
      const t = s.createdAt.getTime();
      if ((newestSynced.get(key) ?? 0) < t) newestSynced.set(key, t);
    }
  }

  for (const item of failed) {
    const label = `${item.createdAt.toISOString()} biz=${item.businessId} ${item.entity}#${item.entityId} op=${item.op} ${describe(item.payload)}`;
    const key = `${item.businessId}|${item.entity}|${recordKey(item.entity, item.entityId, item.payload)}`;
    const newer = newestSynced.get(key);
    if (newer !== undefined && newer > item.createdAt.getTime()) {
      superseded++;
      const note = `SUPERSEDED: newer change for this record already synced at ${new Date(newer).toISOString()}; not replayed so newer data is kept`;
      if (apply) {
        // Kept for audit (never deleted); just labelled so it is not retried.
        await prisma.syncQueueItem.update({
          where: { id: item.id },
          data: { status: 'superseded', lastError: `${note}. Original error: ${(item.lastError ?? '').slice(0, 500)}` },
        });
      }
      console.log(`  ${apply ? 'superseded' : 'would skip (superseded)'}: ${label}`);
      continue;
    }
    if (!apply) {
      console.log(`  would retry: ${label}\n      last error: ${(item.lastError ?? '').replace(/\s+/g, ' ').slice(0, 160)}`);
      continue;
    }
    try {
      await processSyncItem(item.id);
      // Phones' pull cursors are already past this change's original time, so
      // append a fresh copy to the change log; otherwise the recovered record
      // would reach the server but never the other phones. Append-only.
      const done = await prisma.syncQueueItem.findUnique({ where: { id: item.id } });
      if (done?.status === 'synced') {
        await prisma.syncQueueItem.upsert({
          where: { idempotencyKey: `repair-redeliver:${item.id}` },
          update: {},
          create: {
            businessId: item.businessId,
            entity: item.entity,
            entityId: item.entityId,
            op: item.op,
            payload: done.payload,
            idempotencyKey: `repair-redeliver:${item.id}`,
            status: 'synced',
            syncedAt: new Date(),
          },
        });
      }
      fixed++;
      console.log(`  fixed:       ${label}`);
    } catch (err: any) {
      stillFailing++;
      console.log(`  still fails: ${label}\n      error: ${String(err?.message ?? err).replace(/\s+/g, ' ').slice(0, 200)}`);
    }
  }

  console.log(`\n${apply ? 'Done' : 'Dry run'}. superseded(skipped, newer data kept)=${superseded}${apply ? ` fixed=${fixed} still_failing=${stillFailing}` : ''}`);
}

main()
  .catch((err) => {
    console.error(err);
    process.exitCode = 1;
  })
  .finally(() => prisma.$disconnect());
