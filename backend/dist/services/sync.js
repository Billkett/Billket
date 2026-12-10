import { randomUUID } from 'crypto';
import { prisma } from './db.js';
import { hashPassword, verifyPassword } from '../lib/crypto.js';
import { assertBusinessQuotaAvailable, getBusinessSubscriptionStatus, withBusinessQuotaLock, } from './subscriptionService.js';
import { isExemptAccount as isExemptBusiness } from './auth.js';
import { publish as publishLive } from './liveEvents.js';
export async function enqueueSync(input) {
    const normalizedOp = input.op === 'update' ? 'upsert' : input.op;
    let existing = null;
    let persistedIdempotencyKey = null;
    if (input.idempotencyKey) {
        // Backward compatibility: reuse legacy keys only for their owning business.
        const legacyRecord = await prisma.syncQueueItem.findUnique({
            where: { idempotencyKey: input.idempotencyKey },
        });
        if (legacyRecord?.businessId === input.businessId) {
            existing = legacyRecord;
            persistedIdempotencyKey = legacyRecord.idempotencyKey;
        }
        else {
            // New keys are namespaced by business.
            const baseKey = `billket:v1:${encodeURIComponent(input.businessId)}:` +
                encodeURIComponent(input.idempotencyKey);
            // Handle collisions with existing legacy or previously stored keys.
            for (let attempt = 0; attempt < 20; attempt++) {
                const candidate = attempt === 0
                    ? baseKey
                    : `${baseKey}:${attempt}`;
                const candidateRecord = await prisma.syncQueueItem.findUnique({
                    where: { idempotencyKey: candidate },
                });
                if (candidateRecord &&
                    candidateRecord.businessId !== input.businessId) {
                    continue;
                }
                persistedIdempotencyKey = candidate;
                existing = candidateRecord;
                break;
            }
            if (!persistedIdempotencyKey) {
                throw new Error('SYNC_IDEMPOTENCY_KEY_COLLISION');
            }
        }
    }
    if (existing) {
        // A change that is still being saved (the same request sent twice at once, or a
        // retry while the first is running): wait for it rather than saving it twice.
        if (existing.status === 'pending')
            existing = await settledQueueItem(existing);
        // The same key with different data is a different change: refuse it rather than
        // overwrite what was already saved under that key.
        if (existing.status === 'synced' && input.payload && !samePayload(input.payload, existing.payload)) {
            throw new Error('IDEMPOTENCY_KEY_REUSED');
        }
        // Only a change the server refused (or that never finished) is processed again;
        // a saved one is answered with its original result.
        if (existing.status === 'failed' || existing.status === 'pending') {
            await prisma.syncQueueItem.update({
                where: { id: existing.id },
                data: {
                    payload: input.payload ?? existing.payload,
                    op: normalizedOp,
                    status: 'pending',
                },
            });
            try {
                await processSyncItem(existing.id);
            }
            catch {
                // processSyncItem records the failure and retry information.
            }
        }
        return await prisma.syncQueueItem.findUnique({
            where: { id: existing.id },
        }) ?? existing;
    }
    let record;
    try {
        record = await prisma.syncQueueItem.create({
            data: {
                businessId: input.businessId,
                entity: input.entity,
                entityId: input.entityId,
                op: normalizedOp,
                payload: input.payload ?? null,
                idempotencyKey: persistedIdempotencyKey,
                status: 'pending',
            },
        });
    }
    catch (err) {
        // Two identical requests at the same moment: the other one created the entry.
        // Answer with its result instead of an error, and never save the change twice.
        if (err?.code !== 'P2002' || !persistedIdempotencyKey)
            throw err;
        const twin = await prisma.syncQueueItem.findUnique({ where: { idempotencyKey: persistedIdempotencyKey } });
        if (!twin)
            throw err;
        const settled = await settledQueueItem(twin);
        if (settled.status === 'synced' && input.payload && !samePayload(input.payload, settled.payload)) {
            throw new Error('IDEMPOTENCY_KEY_REUSED');
        }
        return settled;
    }
    try {
        await processSyncItem(record.id);
    }
    catch (err) {
        console.error(`Failed to materialize sync item ${record.id}:`, err);
    }
    const saved = await prisma.syncQueueItem.findUnique({
        where: { id: record.id },
    }) ?? record;
    if (saved.status === 'synced')
        publishLive(input.businessId, input.source ?? null);
    return saved;
}
/** Fields that change on every send of the same change, ignored when comparing. */
const VOLATILE_FIELDS = new Set(['updatedAt', 'updated_at', 'originDevice', 'origin_device']);
function canonical(value) {
    if (Array.isArray(value))
        return value.map(canonical);
    if (value && typeof value === 'object') {
        return Object.fromEntries(Object.keys(value).filter(k => !VOLATILE_FIELDS.has(k)).sort().map(k => [k, canonical(value[k])]));
    }
    return value;
}
/** True when two payloads describe the same change (apart from send-time stamps). */
export function samePayload(a, b) {
    if ((a ?? null) === (b ?? null))
        return true;
    try {
        return JSON.stringify(canonical(JSON.parse(a ?? 'null'))) === JSON.stringify(canonical(JSON.parse(b ?? 'null')));
    }
    catch {
        return false;
    }
}
/**
 * Waits (briefly) for a change that another request is saving right now. A change
 * left "pending" for longer than that was interrupted (its transaction rolled back),
 * so it is returned as is and the caller processes it again.
 */
async function settledQueueItem(item, waitMs = 8000) {
    const end = Date.now() + waitMs;
    let current = item;
    while (current?.status === 'pending' && Date.now() < end) {
        await new Promise(resolve => setTimeout(resolve, 100));
        current = await prisma.syncQueueItem.findUnique({ where: { id: item.id } }) ?? current;
    }
    return current;
}
/**
 * What became of a change sent with [idempotencyKey]: lets a client whose connection
 * dropped mid-save find out whether it was saved before trying again.
 */
export async function syncOperationStatus(businessId, idempotencyKey) {
    const namespaced = `billket:v1:${encodeURIComponent(businessId)}:${encodeURIComponent(idempotencyKey)}`;
    const item = await prisma.syncQueueItem.findFirst({
        where: { businessId, idempotencyKey: { in: [namespaced, idempotencyKey] } },
        select: { status: true, entity: true, entityId: true, lastError: true, syncedAt: true, payload: true },
    });
    if (!item)
        return { status: 'not_found' };
    let number = null;
    try {
        const stored = JSON.parse(item.payload ?? 'null');
        if (typeof stored?.number === 'string')
            number = stored.number;
    }
    catch { /* no number */ }
    return {
        status: item.status === 'synced' ? 'saved' : item.status === 'failed' ? 'refused' : 'in_progress',
        entity: item.entity,
        entityId: item.entityId,
        error: item.status === 'failed' ? item.lastError : null,
        number,
        savedAt: item.syncedAt,
    };
}
// Moving to the cloud: a phone that kept its bills on the device uploads all of them at
// once. Counting those by arrival time would fill a Free plan's yearly allowance with
// last year's bills and refuse the rest for good. During the move period, a bill dated
// before Billket went online-only is counted by its own date instead. The period ends,
// so back-dating can't be used to get round the allowance later.
const CLOUD_MOVE_BEFORE = new Date(process.env.CLOUD_MOVE_BEFORE ?? '2026-12-15T00:00:00+05:30');
const CLOUD_MOVE_UNTIL = new Date(process.env.CLOUD_MOVE_UNTIL ?? '2027-03-31T23:59:59+05:30');
/** The bill's own date when it is a bill moving to the cloud, otherwise null. */
export function cloudMoveDate(payload, now = new Date()) {
    if (now > CLOUD_MOVE_UNTIL)
        return null;
    const date = dateVal(payload, 'date', 'invoice_date', 'invoiceDate');
    if (!date || Number.isNaN(date.getTime()) || date >= CLOUD_MOVE_BEFORE || date > now)
        return null;
    return date;
}
async function enforceQuotaForNewSyncRecord(input, db = prisma) {
    if (input.op === 'delete')
        return null;
    const entity = input.entity.toLowerCase();
    const scopedId = toScopedId(input.businessId, input.entityId);
    const uid = payloadUid(input.payload, input.entityId);
    const ids = [...new Set([scopedId, input.entityId, ...(uid ? [toScopedId(input.businessId, uid)] : [])])];
    // A record counts as existing when either its global sync uid or its legacy id is already stored.
    const existsWhere = (extra = {}) => ({
        businessId: input.businessId,
        OR: [
            { id: { in: ids } },
            ...(uid ? [{ syncUid: uid }] : []),
            ...Object.entries(extra).map(([k, v]) => ({ [k]: v })),
        ],
    });
    if (['customer', 'customers'].includes(entity)) {
        const existing = await db.customer.findFirst({
            where: existsWhere(),
            select: { id: true },
        });
        if (!existing) {
            await assertBusinessQuotaAvailable(input.businessId, 'customers', db);
        }
        return null;
    }
    if (['supplier', 'suppliers'].includes(entity)) {
        const existing = await db.supplier.findFirst({
            where: existsWhere(),
            select: { id: true },
        });
        if (!existing) {
            await assertBusinessQuotaAvailable(input.businessId, 'suppliers', db);
        }
        return null;
    }
    if (['product', 'products'].includes(entity)) {
        const existing = await db.product.findFirst({
            where: existsWhere(),
            select: { id: true },
        });
        if (!existing) {
            await assertBusinessQuotaAvailable(input.businessId, 'products', db);
        }
        return null;
    }
    if (['invoice', 'invoices'].includes(entity)) {
        const number = String(input.payload.number ?? input.entityId);
        const existing = await db.invoice.findFirst({
            where: uid
                ? { businessId: input.businessId, OR: [{ syncUid: uid }, { number }] }
                : { businessId: input.businessId, number },
            select: { id: true },
        });
        if (existing)
            return null;
        const moved = cloudMoveDate(input.payload);
        if (!moved || await countsThisPeriod(input.businessId, 'invoices', moved, db)) {
            await assertBusinessQuotaAvailable(input.businessId, 'invoices', db);
        }
        return moved;
    }
    const isPurchase = ['purchase', 'purchases'].includes(entity) ||
        (['expense', 'expenses'].includes(entity) &&
            String(input.payload.category ?? '').trim().toLowerCase() === 'purchase');
    if (isPurchase) {
        const existing = await db.expense.findFirst({
            where: existsWhere(),
            select: { id: true },
        });
        if (existing)
            return null;
        const moved = cloudMoveDate(input.payload);
        if (!moved || await countsThisPeriod(input.businessId, 'purchases', moved, db)) {
            await assertBusinessQuotaAvailable(input.businessId, 'purchases', db);
        }
        return moved;
    }
    return null;
}
/** True when a moving bill's own date falls in the period its plan's allowance counts in. */
async function countsThisPeriod(businessId, resource, date, db) {
    const status = await getBusinessSubscriptionStatus(businessId, db, { only: resource });
    return date >= new Date(status.quotaWindowStart);
}
/** Puts a bill that just moved to the cloud at its own date, so it counts in its own year. */
async function placeMovedBill(db, businessId, entity, entityId, payload, date, createdSince) {
    const uid = payloadUid(payload, entityId);
    const ids = [...new Set([toScopedId(businessId, entityId), entityId, ...(uid ? [toScopedId(businessId, uid)] : [])])];
    // Only a row created by this upload is moved; an existing one keeps its place.
    const fresh = { createdAt: { gte: createdSince } };
    if (['invoice', 'invoices'].includes(entity)) {
        const number = String(payload.number ?? entityId);
        await db.invoice.updateMany({
            where: { businessId, ...fresh, OR: [...(uid ? [{ syncUid: uid }] : []), { number }] },
            data: { createdAt: date },
        });
        return;
    }
    await db.expense.updateMany({
        where: { businessId, ...fresh, OR: [{ id: { in: ids } }, ...(uid ? [{ syncUid: uid }] : [])] },
        data: { createdAt: date },
    });
}
export async function processSyncItem(queueItemId) {
    const item = await prisma.syncQueueItem.findUnique({ where: { id: queueItemId } });
    if (!item)
        return false;
    try {
        let payload = {};
        if (item.payload) {
            try {
                payload = JSON.parse(item.payload);
            }
            catch {
                payload = { raw: item.payload };
            }
        }
        const { businessId, entity, op } = item;
        const normalizedEntity = entity.toLowerCase();
        const isPurchaseExpense = ['expense', 'expenses'].includes(normalizedEntity) &&
            String(payload.category ?? '').trim().toLowerCase() === 'purchase';
        const quotaSensitive = op !== 'delete' &&
            ([
                'customer', 'customers',
                'supplier', 'suppliers',
                'product', 'products',
                'invoice', 'invoices',
                'purchase', 'purchases',
            ].includes(normalizedEntity) ||
                isPurchaseExpense);
        const materialize = async (tx) => {
            let adjustedPayload = null;
            if (op === 'delete') {
                await handleDelete(entity, item.entityId, businessId, payload, tx);
            }
            else {
                let movedDate = null;
                if (quotaSensitive) {
                    movedDate = await enforceQuotaForNewSyncRecord({
                        businessId,
                        entity,
                        entityId: item.entityId,
                        op,
                        payload,
                    }, tx);
                }
                const createdSince = new Date(Date.now() - 1000);
                const result = await handleUpsert(entity, item.entityId, businessId, payload, tx);
                adjustedPayload = result?.adjustedPayload ?? null;
                if (movedDate) {
                    await placeMovedBill(tx, businessId, normalizedEntity, item.entityId, payload, movedDate, createdSince);
                }
            }
            await tx.syncQueueItem.update({
                where: { id: queueItemId },
                data: {
                    status: 'synced',
                    syncedAt: new Date(),
                    lastError: null,
                },
            });
            // When the server had to change the record (a bill number already used by a different
            // bill, or two phones' copies of an old record merged), the corrected version is
            // appended to the change log as a new entry. Every phone, including the one that made
            // the change and any phone that already pulled the original, then applies it.
            if (adjustedPayload) {
                await tx.syncQueueItem.create({
                    data: {
                        businessId,
                        entity: item.entity,
                        entityId: String(adjustedPayload.uid ?? item.entityId),
                        op: item.op === 'create' ? 'upsert' : item.op,
                        payload: JSON.stringify(adjustedPayload),
                        status: 'synced',
                        syncedAt: new Date(),
                    },
                });
            }
            return true;
        };
        if (quotaSensitive) {
            return await withBusinessQuotaLock(businessId, materialize);
        }
        // Wait up to 10 s for a free connection instead of the default 2 s, so a
        // busy moment queues the upload instead of failing it (a failure makes
        // the phone retry, which adds even more load).
        return await prisma.$transaction(materialize, { maxWait: 10_000, timeout: 20_000 });
    }
    catch (error) {
        await prisma.syncQueueItem.update({
            where: { id: queueItemId },
            data: {
                status: 'failed',
                attempts: item.attempts + 1,
                lastError: error?.message ?? String(error),
            },
        });
        throw error;
    }
}
function toScopedId(businessId, entityId) {
    if (entityId.startsWith(`${businessId}_`))
        return entityId;
    return `${businessId}_${entityId}`;
}
function fromScopedId(businessId, id) {
    if (id.startsWith(`${businessId}_`)) {
        return id.substring(businessId.length + 1);
    }
    return id;
}
// ---------------------------------------------------------------------------
// Record identity
//
// Phones number their rows 1, 2, 3... in their own SQLite database, so the same
// local id means different records on different phones. Newer app versions send
// a device-generated global id (`uid`) with every change; it is stored in the
// `syncUid` column and is the primary way to find a record. Legacy changes
// (old app versions, no uid) fall back to the local id, but only when the stored
// row also looks like the same record (same name / number / amount ...).
// When unsure we create a new row instead of overwriting: a duplicate can be
// cleaned up, an overwritten bill is lost.
// ---------------------------------------------------------------------------
export function payloadUid(data, entityId) {
    const raw = data?.uid ?? data?.syncUid;
    if (raw !== undefined && raw !== null && String(raw).trim() !== '') {
        return String(raw).trim();
    }
    // New clients also send the uid as the entityId. Purely numeric ids are legacy local ids.
    if (entityId && !/^\d+$/.test(String(entityId).trim())) {
        return String(entityId).trim();
    }
    return null;
}
function val(data, ...keys) {
    for (const k of keys) {
        if (data[k] !== undefined && data[k] !== null)
            return data[k];
    }
    return undefined;
}
function intVal(data, ...keys) {
    const v = val(data, ...keys);
    if (v === undefined || v === '')
        return undefined;
    const n = Number(v);
    return Number.isFinite(n) ? Math.round(n) : undefined;
}
function floatVal(data, ...keys) {
    const v = val(data, ...keys);
    if (v === undefined || v === '')
        return undefined;
    const n = Number(v);
    return Number.isFinite(n) ? n : undefined;
}
function strVal(data, ...keys) {
    const v = val(data, ...keys);
    if (v === undefined)
        return undefined;
    return String(v);
}
function objectVal(data, ...keys) {
    const value = val(data, ...keys);
    if (value && typeof value === 'object' && !Array.isArray(value))
        return value;
    if (typeof value === 'string') {
        try {
            const parsed = JSON.parse(value);
            if (parsed && typeof parsed === 'object' && !Array.isArray(parsed))
                return parsed;
        }
        catch { /* Ignore malformed optional metadata and preserve core invoice data. */ }
    }
    return {};
}
/** Parses app dates. Plain `YYYY-MM-DD` values are stored as UTC midnight so the day never shifts. */
function dateVal(data, ...keys) {
    const v = val(data, ...keys);
    if (v === undefined || v === '')
        return undefined;
    const s = String(v).trim();
    const d = /^\d{4}-\d{2}-\d{2}$/.test(s) ? new Date(`${s}T00:00:00.000Z`) : new Date(s);
    return Number.isFinite(d.getTime()) ? d : undefined;
}
function dayOf(value) {
    if (value === undefined || value === null || value === '')
        return null;
    const s = value instanceof Date ? value.toISOString() : String(value);
    return /^\d{4}-\d{2}-\d{2}/.test(s) ? s.slice(0, 10) : null;
}
function norm(value) {
    return String(value ?? '').trim().toLowerCase().replace(/\s+/g, ' ');
}
/** Removes keys whose value is undefined so Prisma updates only touch fields the device sent. */
function defined(obj) {
    return Object.fromEntries(Object.entries(obj).filter(([, v]) => v !== undefined));
}
/**
 * Uids starting with `L-` were assigned by a phone to a record that existed before
 * uids were introduced. Two phones holding the same old record give it different
 * `L-` uids, so such records may still be matched by their natural key (number,
 * name, phone ...). Plain uids belong to records created after the upgrade and are
 * only ever matched exactly.
 */
export function isLegacyUid(uid) {
    return !uid || uid.startsWith('L-');
}
/**
 * Finds the stored row for an incoming change.
 * 1. by global uid (exact, safe)
 * 2. a plain uid that is a server row id (record created on the server, e.g. web dashboard)
 * 3. legacy records only: by the phone-local id (including rows created as `<biz>_<id>_<random>`
 *    after an id clash) or by natural key, and only when `looksSame(row)` confirms it and the row
 *    is not owned by a post-upgrade record. If the row already carries another phone's `L-` uid,
 *    that uid stays canonical and the incoming one is reported as its alias.
 */
async function findSyncTarget(delegate, businessId, entityId, uid, looksSame, naturalWhere) {
    if (uid) {
        const byUid = await delegate.findFirst({ where: { businessId, syncUid: uid } });
        if (byUid)
            return { row: byUid };
    }
    if (!isLegacyUid(uid)) {
        const byId = await delegate.findFirst({
            where: { businessId, syncUid: null, id: { in: [uid, toScopedId(businessId, uid)] } },
        });
        return byId ? { row: byId } : null;
    }
    const legacyIds = [...new Set([toScopedId(businessId, entityId), entityId])];
    const candidates = await delegate.findMany({
        where: {
            businessId,
            OR: [
                { id: { in: legacyIds } },
                { id: { startsWith: `${toScopedId(businessId, entityId)}_` } },
                ...(naturalWhere ? [naturalWhere] : []),
            ],
        },
        orderBy: { createdAt: 'asc' },
    });
    for (const row of candidates) {
        if (row.syncUid && !isLegacyUid(row.syncUid))
            continue; // a post-upgrade record: never merged
        if (!looksSame(row))
            continue;
        return { row, aliasOf: uid && row.syncUid && row.syncUid !== uid ? uid : undefined };
    }
    return null;
}
/** Builds an OR of the natural-key fields that were provided, for legacy matching. */
function naturalKey(fields) {
    const or = Object.entries(fields)
        .filter(([, v]) => v !== undefined && v !== null && String(v).trim() !== '')
        .map(([k, v]) => ({ [k]: v }));
    return or.length > 0 ? { OR: or } : null;
}
/** Picks a primary key for a new row that cannot collide with another device's record. */
async function newRowId(delegate, businessId, entityId, uid) {
    const preferred = toScopedId(businessId, uid ?? entityId);
    const clash = await delegate.findUnique({ where: { id: preferred }, select: { id: true } });
    if (!clash)
        return preferred;
    return `${toScopedId(businessId, entityId)}_${randomUUID()}`;
}
/** Payload sent back to every phone (including the sender) when the server changed the record identity. */
function aliasPayload(data, canonicalUid, aliasOf) {
    return { ...data, uid: canonicalUid, _uidAliasOf: aliasOf, _serverAdjusted: true };
}
async function upsertBySyncUid(delegate, businessId, entityId, uid, looksSame, createData, updateData, naturalWhere) {
    const target = await findSyncTarget(delegate, businessId, entityId, uid, looksSame, naturalWhere);
    if (target) {
        const row = await delegate.update({
            where: { id: target.row.id },
            data: defined({
                ...updateData,
                businessId,
                // Adopt the uid for legacy rows the first time an upgraded phone touches them.
                ...(uid && !target.row.syncUid ? { syncUid: uid } : {}),
            }),
        });
        return { row, aliasOf: target.aliasOf };
    }
    const id = await newRowId(delegate, businessId, entityId, uid);
    const row = await delegate.create({
        data: { ...defined(createData), id, businessId, syncUid: uid },
    });
    return { row };
}
/** Resolves a reference (customer, supplier, product, invoice, bank account) to its server id. */
async function resolveRef(delegate, businessId, refUid, legacyId, confirm) {
    if (refUid !== undefined && refUid !== null && String(refUid).trim() !== '') {
        const row = await delegate.findFirst({ where: { businessId, syncUid: String(refUid) }, select: { id: true } });
        if (row)
            return row.id;
        const direct = await delegate.findFirst({
            where: { businessId, id: { in: [String(refUid), toScopedId(businessId, String(refUid))] } },
            select: { id: true },
        });
        if (direct)
            return direct.id;
    }
    if (legacyId !== undefined && legacyId !== null && String(legacyId).trim() !== '' && String(legacyId) !== '0') {
        const raw = String(legacyId);
        const row = await delegate.findFirst({
            where: { businessId, id: { in: [raw, toScopedId(businessId, raw)] } },
        });
        // A bare local id from another phone may point at a different record: only trust it when confirmed.
        if (row && (!confirm || confirm(row)))
            return row.id;
    }
    return null;
}
function addQty(m, productId, q) {
    const n = Number(q);
    if (!productId || !Number.isFinite(n) || n === 0)
        return;
    m.set(productId, (m.get(productId) ?? 0) + n);
}
const isCancelledRow = (status, data) => String(status ?? '').toLowerCase() === 'cancelled' || data?.cancelled === true || data?.cancelled === 1;
/** Moves stock by (after - before) per product; sign -1 for sales, +1 for purchases. */
async function applyStockDelta(db, businessId, before, after, sign) {
    for (const pid of new Set([...before.keys(), ...after.keys()])) {
        const d = (after.get(pid) ?? 0) - (before.get(pid) ?? 0);
        if (Math.abs(d) < 1e-9)
            continue;
        await db.product.updateMany({ where: { id: pid, businessId }, data: { stock: { increment: sign * d } } });
    }
}
async function invoiceQty(db, invoiceId) {
    const m = new Map();
    for (const it of await db.invoiceItem.findMany({ where: { invoiceId }, select: { productId: true, quantity: true } })) {
        addQty(m, it.productId, it.quantity);
    }
    return m;
}
function purchaseItemsOf(description) {
    const m = /<!--ITEMS:([\s\S]*)-->/.exec(description ?? '');
    if (!m)
        return [];
    try {
        const v = JSON.parse(m[1]);
        return Array.isArray(v) ? v : [];
    }
    catch {
        return [];
    }
}
async function purchaseQty(db, businessId, items) {
    const m = new Map();
    for (const it of items) {
        if (!it || typeof it !== 'object')
            continue;
        const pid = await resolveRef(db.product, businessId, val(it, 'product_uid', 'productUid'), val(it, 'product_id', 'productId'));
        addQty(m, pid, floatVal(it, 'quantity', 'qty'));
    }
    return m;
}
const invoiceStatusFor = (total, paid) => paid <= 0 ? 'Unpaid' : paid >= total ? 'Paid' : 'Partially paid';
/** Adds (sign 1) or removes (sign -1) a payment's amounts on the bills it pays. */
async function applyPaymentToInvoices(db, businessId, data, fallbackInvoiceId, amount, sign) {
    const parts = [];
    if (Array.isArray(data.allocations) && data.allocations.length > 0) {
        for (const a of data.allocations) {
            if (!a || typeof a !== 'object')
                continue;
            const amt = intVal(a, 'amount') ?? 0;
            if (amt <= 0)
                continue;
            const num = val(a, 'invoice_number', 'invoiceNumber');
            const id = await resolveRef(db.invoice, businessId, val(a, 'invoice_uid', 'invoiceUid'), val(a, 'invoice_id', 'invoiceId'), (row) => !num || row.number === String(num));
            if (id)
                parts.push({ invoiceId: id, amount: amt });
        }
    }
    else if (fallbackInvoiceId && amount > 0) {
        parts.push({ invoiceId: fallbackInvoiceId, amount });
    }
    for (const p of parts) {
        const inv = await db.invoice.findFirst({ where: { id: p.invoiceId, businessId }, select: { total: true, amountPaid: true, status: true } });
        if (!inv)
            continue;
        const paid = Math.max(0, Math.min(inv.total, inv.amountPaid + sign * p.amount));
        const status = isCancelledRow(inv.status) ? inv.status : invoiceStatusFor(inv.total, paid);
        await db.invoice.update({ where: { id: p.invoiceId }, data: { amountPaid: paid, status } });
    }
    return parts.length > 0;
}
async function handleDelete(entity, entityId, businessId, data = {}, db = prisma) {
    const uid = payloadUid(data, entityId);
    const delegates = {
        customer: db.customer, customers: db.customer,
        supplier: db.supplier, suppliers: db.supplier,
        product: db.product, products: db.product,
        invoice: db.invoice, invoices: db.invoice,
        payment: db.payment, payments: db.payment,
        expense: db.expense, expenses: db.expense,
        purchase: db.expense, purchases: db.expense,
        quotation: db.quotation, quotations: db.quotation,
        order: db.salesOrder, orders: db.salesOrder,
        sales_order: db.salesOrder, sales_orders: db.salesOrder,
        purchase_order: db.purchaseOrder, purchase_orders: db.purchaseOrder,
        delivery_challan: db.deliveryChallan, delivery_challans: db.deliveryChallan,
        bank_account: db.bankAccount, bank_accounts: db.bankAccount,
        cheque: db.cheque, cheques: db.cheque,
        return: db.return, returns: db.return,
    };
    const lowerEntity = entity.toLowerCase();
    if (lowerEntity === 'staff' || lowerEntity === 'staff_member' || lowerEntity === 'staff_members') {
        // Removed staff can no longer sign in; their open sessions end.
        await deactivateStaffAccount(businessId, entityId, uid, data, db);
        return;
    }
    const delegate = delegates[lowerEntity];
    if (!delegate)
        return; // business: nothing stored server-side to delete
    const hasSyncUid = ['customer', 'customers', 'supplier', 'suppliers', 'product', 'products',
        'invoice', 'invoices', 'payment', 'payments', 'expense', 'expenses', 'purchase', 'purchases',
        'bank_account', 'bank_accounts', 'cheque', 'cheques'].includes(entity.toLowerCase());
    if (uid && hasSyncUid) {
        await reverseEffectsBeforeDelete(lowerEntity, businessId, uid, db);
        const deleted = await delegate.deleteMany({ where: { businessId, syncUid: uid } });
        if (deleted.count > 0)
            return;
    }
    // Not found by uid. A legacy delete (old app version, or an old record) only carries a
    // phone-local id, which on the server may belong to a different phone's record. Deleting
    // it could destroy data the user never deleted, so the server copy is kept; phones still
    // apply the delete from the change log, and the server copy is not streamed again.
}
/** A bill, purchase or payment removed or cancelled by delete: undo what it applied. */
async function reverseEffectsBeforeDelete(entity, businessId, uid, db) {
    if (entity === 'invoice' || entity === 'invoices') {
        const inv = await db.invoice.findFirst({ where: { businessId, syncUid: uid }, select: { id: true, status: true, stockApplied: true } });
        if (inv?.stockApplied && !isCancelledRow(inv.status)) {
            await applyStockDelta(db, businessId, await invoiceQty(db, inv.id), new Map(), -1);
            await db.invoice.update({ where: { id: inv.id }, data: { stockApplied: false } });
        }
    }
    else if (entity === 'purchase' || entity === 'purchases' || entity === 'expense' || entity === 'expenses') {
        const ex = await db.expense.findFirst({ where: { businessId, syncUid: uid }, select: { id: true, description: true, stockApplied: true } });
        if (ex?.stockApplied) {
            await applyStockDelta(db, businessId, await purchaseQty(db, businessId, purchaseItemsOf(ex.description)), new Map(), 1);
            await db.expense.update({ where: { id: ex.id }, data: { stockApplied: false } });
        }
    }
    else if (entity === 'payment' || entity === 'payments') {
        const pay = await db.payment.findFirst({ where: { businessId, syncUid: uid } });
        if (pay?.invoicesApplied) {
            const snap = await latestPayloadFor(db, businessId, 'payment', uid);
            await applyPaymentToInvoices(db, businessId, snap, pay.invoiceId, pay.amount, -1);
            await db.payment.update({ where: { id: pay.id }, data: { invoicesApplied: false } });
        }
    }
}
/** The payload a record was created with (its allocations live only there). */
async function latestPayloadFor(db, businessId, entity, uid) {
    const rows = await db.syncQueueItem.findMany({
        where: { businessId, entity: { in: [entity, `${entity}s`] }, op: { not: 'delete' } },
        orderBy: { createdAt: 'desc' }, take: 200, select: { payload: true },
    });
    for (const r of rows) {
        try {
            const p = typeof r.payload === 'string' ? JSON.parse(r.payload) : r.payload;
            if (p && (p.uid === uid || p.syncUid === uid) && Array.isArray(p.allocations))
                return p;
        }
        catch { /* not JSON: skip */ }
    }
    return {};
}
async function handleUpsert(entity, entityId, businessId, data, db = prisma) {
    const scopedId = toScopedId(businessId, entityId);
    const uid = payloadUid(data, entityId);
    switch (entity.toLowerCase()) {
        case 'business':
        case 'businesses': {
            const updateData = {};
            if (data.name)
                updateData.name = data.name;
            if (data.owner_name ?? data.ownerName)
                updateData.ownerName = data.owner_name ?? data.ownerName;
            if (data.phone)
                updateData.phone = data.phone;
            if (data.email)
                updateData.email = data.email;
            if (data.address)
                updateData.address = data.address;
            if (data.state)
                updateData.state = data.state;
            if (data.city)
                updateData.city = data.city;
            if (data.pin ?? data.pin_code ?? data.pinCode)
                updateData.pinCode = data.pin ?? data.pin_code ?? data.pinCode;
            if (data.gstin)
                updateData.gstin = data.gstin;
            if (data.pan)
                updateData.pan = data.pan;
            if (data.currency)
                updateData.currency = data.currency;
            if (data.invoice_prefix ?? data.invoicePrefix)
                updateData.invoicePrefix = data.invoice_prefix ?? data.invoicePrefix;
            if (data.invoice_sequence !== undefined || data.invoiceSequence !== undefined) {
                // Never move the shared sequence backwards when phones report different values.
                const incoming = Math.round(Number(data.invoice_sequence ?? data.invoiceSequence ?? 0));
                const current = await db.business.findUnique({ where: { id: businessId }, select: { invoiceSequence: true } });
                updateData.invoiceSequence = Math.max(incoming, Number(current?.invoiceSequence ?? 0));
            }
            if (Object.keys(updateData).length > 0) {
                await db.business.updateMany({
                    where: { id: businessId },
                    data: updateData,
                });
            }
            break;
        }
        case 'staff':
        case 'staff_member':
        case 'staff_members': {
            // Kept so staff can sign in on their own phone (mobile + PIN).
            await upsertStaffAccount(businessId, entityId, uid, data, db);
            break;
        }
        case 'customer':
        case 'customers': {
            const name = strVal(data, 'name');
            const phone = strVal(data, 'phone');
            const fields = {
                name,
                phone,
                whatsapp: strVal(data, 'whatsapp'),
                email: strVal(data, 'email'),
                billingAddress: strVal(data, 'billing_address', 'billingAddress'),
                shippingAddress: strVal(data, 'shipping_address', 'shippingAddress'),
                gstin: strVal(data, 'gstin'),
                pan: strVal(data, 'pan'),
                state: strVal(data, 'state'),
                city: strVal(data, 'city'),
                pin: strVal(data, 'pin', 'pin_code', 'pinCode'),
                openingBalance: intVal(data, 'opening_balance', 'openingBalance'),
                creditLimit: intVal(data, 'credit_limit', 'creditLimit'),
                customerType: strVal(data, 'customer_type', 'customerType'),
                notes: strVal(data, 'notes'),
            };
            const res = await upsertBySyncUid(db.customer, businessId, entityId, uid, (row) => (name !== undefined && norm(row.name) === norm(name)) ||
                (!!phone && !!row.phone && norm(row.phone) === norm(phone)), {
                ...fields,
                name: name ?? 'Unknown Customer',
                openingBalance: fields.openingBalance ?? 0,
                creditLimit: fields.creditLimit ?? 0,
                customerType: fields.customerType ?? 'Retail',
            }, fields, naturalKey({ phone: phone || undefined, name }));
            if (res.aliasOf)
                return { adjustedPayload: aliasPayload(data, res.row.syncUid, res.aliasOf) };
            break;
        }
        case 'supplier':
        case 'suppliers': {
            const name = strVal(data, 'name');
            const phone = strVal(data, 'phone');
            const fields = {
                name,
                phone,
                whatsapp: strVal(data, 'whatsapp'),
                email: strVal(data, 'email'),
                address: strVal(data, 'address'),
                gstin: strVal(data, 'gstin'),
                pan: strVal(data, 'pan'),
                state: strVal(data, 'state'),
                openingBalance: intVal(data, 'opening_balance', 'openingBalance'),
                creditPeriod: intVal(data, 'credit_period', 'creditPeriod'),
                notes: strVal(data, 'notes'),
            };
            const res = await upsertBySyncUid(db.supplier, businessId, entityId, uid, (row) => (name !== undefined && norm(row.name) === norm(name)) ||
                (!!phone && !!row.phone && norm(row.phone) === norm(phone)), {
                ...fields,
                name: name ?? 'Unknown Supplier',
                openingBalance: fields.openingBalance ?? 0,
                creditPeriod: fields.creditPeriod ?? 0,
            }, fields, naturalKey({ phone: phone || undefined, name }));
            if (res.aliasOf)
                return { adjustedPayload: aliasPayload(data, res.row.syncUid, res.aliasOf) };
            break;
        }
        case 'product':
        case 'products': {
            const name = strVal(data, 'name');
            const sku = strVal(data, 'sku');
            const barcode = strVal(data, 'barcode');
            const rawBarcodeEnabled = val(data, 'barcode_enabled', 'barcodeEnabled');
            const fields = {
                name,
                sku,
                itemCode: strVal(data, 'item_code', 'itemCode'),
                category: strVal(data, 'category'),
                brand: strVal(data, 'brand'),
                hsn: strVal(data, 'hsn'),
                barcode,
                barcodeEnabled: rawBarcodeEnabled !== undefined
                    ? Boolean(rawBarcodeEnabled === 1 || rawBarcodeEnabled === true || rawBarcodeEnabled === '1')
                    : undefined,
                unit: strVal(data, 'unit'),
                gstRate: intVal(data, 'gst_rate', 'gstRate'),
                purchasePrice: intVal(data, 'purchase_price', 'purchasePrice'),
                salePrice: intVal(data, 'sale_price', 'salePrice'),
                mrp: intVal(data, 'mrp'),
                stock: floatVal(data, 'stock'),
                costAverage: intVal(data, 'cost_average', 'costAverage'),
                lowStockThreshold: intVal(data, 'low_stock_threshold', 'lowStockThreshold'),
                description: strVal(data, 'description'),
            };
            const res = await upsertBySyncUid(db.product, businessId, entityId, uid, (row) => (name !== undefined && norm(row.name) === norm(name)) ||
                (!!sku && !!row.sku && norm(row.sku) === norm(sku)) ||
                (!!barcode && !!row.barcode && norm(row.barcode) === norm(barcode)), {
                ...fields,
                name: name ?? 'Item',
                barcodeEnabled: fields.barcodeEnabled ?? Boolean(barcode && barcode.trim().length > 0),
                unit: fields.unit ?? 'pc',
                gstRate: fields.gstRate ?? 0,
                purchasePrice: fields.purchasePrice ?? 0,
                salePrice: fields.salePrice ?? 0,
                mrp: fields.mrp ?? 0,
                stock: fields.stock ?? 0,
                costAverage: fields.costAverage ?? 0,
                lowStockThreshold: fields.lowStockThreshold ?? 5,
            }, fields, naturalKey({ sku: sku || undefined, barcode: barcode || undefined, name }));
            if (res.aliasOf)
                return { adjustedPayload: aliasPayload(data, res.row.syncUid, res.aliasOf) };
            break;
        }
        case 'invoice':
        case 'invoices':
            return await upsertInvoice(entityId, businessId, uid, data, db);
        case 'payment':
        case 'payments': {
            const amount = intVal(data, 'amount');
            const date = dateVal(data, 'date');
            const partyType = strVal(data, 'party_type', 'partyType');
            const invoiceRef = await resolveRef(db.invoice, businessId, val(data, 'invoice_uid', 'invoiceUid'), val(data, 'invoice_id', 'invoiceId'), (row) => !val(data, 'invoice_number', 'invoiceNumber') || row.number === String(val(data, 'invoice_number', 'invoiceNumber')));
            const fields = {
                partyType,
                partyId: strVal(data, 'party_uid', 'partyUid', 'party_id', 'partyId'),
                partyName: strVal(data, 'party_name', 'partyName'),
                invoiceId: invoiceRef ?? undefined,
                invoiceNumber: strVal(data, 'invoice_number', 'invoiceNumber'),
                amount,
                mode: strVal(data, 'mode'),
                date,
                reference: strVal(data, 'reference'),
                type: strVal(data, 'type'),
                notes: strVal(data, 'notes'),
            };
            const payBefore = uid ? await db.payment.findFirst({ where: { businessId, syncUid: uid }, select: { id: true } }) : null;
            const res = await upsertBySyncUid(db.payment, businessId, entityId, uid, (row) => amount !== undefined && row.amount === amount && dayOf(row.date) === dayOf(date), {
                ...fields,
                partyType: partyType ?? 'customer',
                amount: amount ?? 0,
                mode: fields.mode ?? 'Cash',
                date: date ?? new Date(),
                type: fields.type ?? 'in',
            }, fields, amount !== undefined && date ? { amount, date } : null);
            if (res.aliasOf)
                return { adjustedPayload: aliasPayload(data, res.row.syncUid, res.aliasOf) };
            // A new payment adds to the paid amount of the bills it pays, once.
            if (!payBefore && res.row && !res.row.invoicesApplied && !isCancelledRow(null, data) &&
                (partyType ?? 'customer') === 'customer') {
                if (await applyPaymentToInvoices(db, businessId, data, invoiceRef ?? null, amount ?? 0, 1)) {
                    await db.payment.update({ where: { id: res.row.id }, data: { invoicesApplied: true } });
                }
            }
            break;
        }
        case 'expense':
        case 'expenses':
        case 'purchase':
        case 'purchases': {
            const isPurchaseEntity = entity.toLowerCase().startsWith('purchase');
            let desc = strVal(data, 'description');
            if (Array.isArray(data.items) && data.items.length > 0) {
                const itemJson = JSON.stringify(data.items);
                const base = (desc ?? '').split('<!--ITEMS:')[0].trim();
                desc = base ? `${base}<!--ITEMS:${itemJson}-->` : `<!--ITEMS:${itemJson}-->`;
            }
            const category = strVal(data, 'category') ?? (isPurchaseEntity ? 'Purchase' : undefined);
            const exBefore = uid ? await db.expense.findFirst({ where: { businessId, syncUid: uid }, select: { id: true, description: true, stockApplied: true } }) : null;
            const date = dateVal(data, 'date');
            const amount = intVal(data, 'amount');
            const vendor = strVal(data, 'vendor', 'supplier_name', 'supplierName');
            const fields = {
                category,
                amount,
                mode: strVal(data, 'mode'),
                date,
                description: desc,
                vendor,
            };
            const res = await upsertBySyncUid(db.expense, businessId, entityId, uid, (row) => (category === undefined || norm(row.category) === norm(category)) &&
                ((date !== undefined && dayOf(row.date) === dayOf(date)) ||
                    (!!vendor && norm(row.vendor) === norm(vendor)) ||
                    (amount !== undefined && row.amount === amount)), {
                ...fields,
                category: category ?? 'General',
                amount: amount ?? 0,
                mode: fields.mode ?? (isPurchaseEntity ? 'Credit' : 'Cash'),
                date: date ?? new Date(),
            }, fields, date && category ? { category, date } : null);
            if (res.aliasOf)
                return { adjustedPayload: aliasPayload(data, res.row.syncUid, res.aliasOf) };
            // Purchases add stock: new ones fully, edits by the difference, cancelled ones not at all.
            if (res.row && norm(res.row.category) === 'purchase' && (!exBefore || exBefore.stockApplied)) {
                const before = exBefore?.stockApplied ? await purchaseQty(db, businessId, purchaseItemsOf(exBefore.description)) : new Map();
                const after = isCancelledRow(null, data) ? new Map() : await purchaseQty(db, businessId, purchaseItemsOf(res.row.description));
                await applyStockDelta(db, businessId, before, after, 1);
                await db.expense.update({ where: { id: res.row.id }, data: { stockApplied: !isCancelledRow(null, data) } });
            }
            break;
        }
        case 'bank_account':
        case 'bank_accounts': {
            const bankName = strVal(data, 'bank_name', 'bankName');
            const accountNumber = strVal(data, 'account_number', 'accountNumber');
            const fields = {
                bankName,
                accountName: strVal(data, 'account_name', 'accountName'),
                accountNumber,
                openingBalance: intVal(data, 'opening_balance', 'openingBalance'),
            };
            const res = await upsertBySyncUid(db.bankAccount, businessId, entityId, uid, (row) => (!!accountNumber && norm(row.accountNumber) === norm(accountNumber)) ||
                (!accountNumber && bankName !== undefined && norm(row.bankName) === norm(bankName)), { ...fields, bankName: bankName ?? 'Bank', openingBalance: fields.openingBalance ?? 0 }, fields, naturalKey({ accountNumber: accountNumber || undefined }));
            if (res.aliasOf)
                return { adjustedPayload: aliasPayload(data, res.row.syncUid, res.aliasOf) };
            break;
        }
        case 'cheque':
        case 'cheques': {
            const chequeNumber = strVal(data, 'cheque_number', 'chequeNumber');
            const bankAccountId = await resolveRef(db.bankAccount, businessId, val(data, 'bank_account_uid', 'bankAccountUid'), val(data, 'bank_account_id', 'bankAccountId'), (row) => !val(data, 'bank_name', 'bankName') || norm(row.bankName) === norm(val(data, 'bank_name', 'bankName')));
            const fields = {
                chequeNumber,
                bankName: strVal(data, 'bank_name', 'bankName'),
                bankAccountId: bankAccountId ?? undefined,
                partyType: strVal(data, 'party_type', 'partyType'),
                partyId: strVal(data, 'party_uid', 'partyUid', 'party_id', 'partyId'),
                partyName: strVal(data, 'party_name', 'partyName'),
                amount: intVal(data, 'amount'),
                date: dateVal(data, 'date'),
                clearingDate: dateVal(data, 'clearing_date', 'clearingDate'),
                type: strVal(data, 'type'),
                status: strVal(data, 'status'),
                bounceReason: strVal(data, 'bounce_reason', 'bounceReason'),
                notes: strVal(data, 'notes'),
            };
            const res = await upsertBySyncUid(db.cheque, businessId, entityId, uid, (row) => chequeNumber !== undefined && norm(row.chequeNumber) === norm(chequeNumber), {
                ...fields,
                chequeNumber: chequeNumber ?? 'CHQ',
                amount: fields.amount ?? 0,
                date: fields.date ?? new Date(),
                type: fields.type ?? 'in',
                status: fields.status ?? 'Pending',
            }, fields, naturalKey({ chequeNumber }));
            if (res.aliasOf)
                return { adjustedPayload: aliasPayload(data, res.row.syncUid, res.aliasOf) };
            break;
        }
        case 'stock_move':
        case 'stock_moves': {
            // Stock moves are append-only events: apply each one exactly once.
            if (uid) {
                const seen = await db.stockMove.findFirst({ where: { businessId, syncUid: uid }, select: { id: true } });
                if (seen)
                    break;
            }
            const productId = await resolveRef(db.product, businessId, val(data, 'product_uid', 'productUid'), val(data, 'product_id', 'productId'));
            if (!productId)
                break;
            const changeQty = floatVal(data, 'change_qty', 'changeQty') ?? 0;
            await db.stockMove.create({
                data: {
                    id: await newRowId(db.stockMove, businessId, entityId, uid),
                    businessId,
                    productId,
                    changeQty,
                    qtyAfter: floatVal(data, 'qty_after', 'qtyAfter') ?? 0,
                    moveType: strVal(data, 'move_type', 'moveType') ?? 'adjustment',
                    refType: strVal(data, 'ref_type', 'refType') ?? null,
                    refId: strVal(data, 'ref_id', 'refId') ?? null,
                    date: dateVal(data, 'date') ?? new Date(),
                    syncUid: uid,
                },
            });
            await db.product.update({
                where: { id: productId },
                data: { stock: { increment: changeQty } },
            });
            break;
        }
        case 'quotation':
        case 'quotations': {
            const number = String(data.number ?? entityId);
            const existing = await db.quotation.findFirst({
                where: { businessId, number },
            });
            let verifiedCustomerId = null;
            const rawCustId = data.customer_id ? String(data.customer_id) : (data.customerId ? String(data.customerId) : null);
            if (rawCustId) {
                const scopedCustId = toScopedId(businessId, rawCustId);
                const cust = await db.customer.findFirst({
                    where: { OR: [{ id: scopedCustId }, { id: rawCustId, businessId }] },
                });
                if (cust)
                    verifiedCustomerId = cust.id;
            }
            const quotationData = {
                businessId,
                number,
                customerId: verifiedCustomerId,
                customerName: data.customer_name ?? data.customerName ?? null,
                date: data.date ? new Date(data.date) : new Date(),
                expiryDate: data.expiry_date ? new Date(data.expiry_date) : (data.expiryDate ? new Date(data.expiryDate) : null),
                gstType: data.gst_type ?? data.gstType ?? 'gst',
                subtotal: Number(data.subtotal ?? 0),
                discount: Number(data.discount ?? 0),
                taxable: Number(data.taxable ?? 0),
                cgst: Number(data.cgst ?? 0),
                sgst: Number(data.sgst ?? 0),
                igst: Number(data.igst ?? 0),
                total: Number(data.total ?? 0),
                status: data.status ?? 'Open',
                notes: data.notes ?? null,
                isProforma: Boolean(data.is_proforma ?? data.isProforma ?? false),
            };
            const qId = existing ? existing.id : scopedId;
            if (existing) {
                await db.quotation.update({ where: { id: existing.id }, data: quotationData });
            }
            else {
                await db.quotation.create({ data: { id: scopedId, ...quotationData } });
            }
            if (Array.isArray(data.items) && data.items.length > 0) {
                await db.quotationItem.deleteMany({ where: { quotationId: qId } });
                for (let idx = 0; idx < data.items.length; idx++) {
                    const it = data.items[idx];
                    const rawItemId = it.id ? String(it.id) : `qitem_${idx}_${Date.now()}`;
                    const scopedItemId = toScopedId(businessId, `${qId}_${rawItemId}`);
                    await db.quotationItem.create({
                        data: {
                            id: scopedItemId,
                            quotationId: qId,
                            name: it.name ?? 'Item',
                            hsn: it.hsn ?? null,
                            gstRate: Number(it.gst_rate ?? it.gstRate ?? 0),
                            quantity: Number(it.quantity ?? 1),
                            price: Number(it.price ?? 0),
                            discount: Number(it.discount ?? 0),
                            taxable: Number(it.taxable ?? 0),
                            tax: Number(it.tax ?? 0),
                        },
                    });
                }
            }
            break;
        }
        case 'order':
        case 'orders':
        case 'sales_order':
        case 'sales_orders': {
            const number = String(data.number ?? entityId);
            const existing = await db.salesOrder.findFirst({
                where: { businessId, number },
            });
            let verifiedCustomerId = null;
            const rawCustId = data.customer_id ? String(data.customer_id) : (data.customerId ? String(data.customerId) : null);
            if (rawCustId) {
                const scopedCustId = toScopedId(businessId, rawCustId);
                const cust = await db.customer.findFirst({
                    where: { OR: [{ id: scopedCustId }, { id: rawCustId, businessId }] },
                });
                if (cust)
                    verifiedCustomerId = cust.id;
            }
            const orderData = {
                businessId,
                number,
                customerId: verifiedCustomerId,
                customerName: data.customer_name ?? data.customerName ?? null,
                date: data.date ? new Date(data.date) : new Date(),
                dueDate: data.due_date ? new Date(data.due_date) : (data.dueDate ? new Date(data.dueDate) : null),
                status: data.status ?? 'Pending',
                total: Number(data.total ?? 0),
                notes: data.notes ?? null,
            };
            const oId = existing ? existing.id : scopedId;
            if (existing) {
                await db.salesOrder.update({ where: { id: existing.id }, data: orderData });
            }
            else {
                await db.salesOrder.create({ data: { id: scopedId, ...orderData } });
            }
            if (Array.isArray(data.items) && data.items.length > 0) {
                await db.salesOrderItem.deleteMany({ where: { orderId: oId } });
                for (let idx = 0; idx < data.items.length; idx++) {
                    const it = data.items[idx];
                    const rawItemId = it.id ? String(it.id) : `soitem_${idx}_${Date.now()}`;
                    const scopedItemId = toScopedId(businessId, `${oId}_${rawItemId}`);
                    await db.salesOrderItem.create({
                        data: {
                            id: scopedItemId,
                            orderId: oId,
                            name: it.name ?? 'Item',
                            quantity: Number(it.quantity ?? 1),
                            price: Number(it.price ?? 0),
                        },
                    });
                }
            }
            break;
        }
        case 'purchase_order':
        case 'purchase_orders': {
            const number = String(data.number ?? entityId);
            const existing = await db.purchaseOrder.findFirst({
                where: { businessId, number },
            });
            let verifiedSupplierId = null;
            const rawSuppId = data.supplier_id ? String(data.supplier_id) : (data.supplierId ? String(data.supplierId) : null);
            if (rawSuppId) {
                const scopedSuppId = toScopedId(businessId, rawSuppId);
                const supp = await db.supplier.findFirst({
                    where: { OR: [{ id: scopedSuppId }, { id: rawSuppId, businessId }] },
                });
                if (supp)
                    verifiedSupplierId = supp.id;
            }
            const poData = {
                businessId,
                number,
                supplierId: verifiedSupplierId,
                supplierName: data.supplier_name ?? data.supplierName ?? null,
                date: data.date ? new Date(data.date) : new Date(),
                expectedDate: data.expected_date ? new Date(data.expected_date) : (data.expectedDate ? new Date(data.expectedDate) : null),
                status: data.status ?? 'Draft',
                total: Number(data.total ?? 0),
                notes: data.notes ?? null,
            };
            const poId = existing ? existing.id : scopedId;
            if (existing) {
                await db.purchaseOrder.update({ where: { id: existing.id }, data: poData });
            }
            else {
                await db.purchaseOrder.create({ data: { id: scopedId, ...poData } });
            }
            if (Array.isArray(data.items) && data.items.length > 0) {
                await db.purchaseOrderItem.deleteMany({ where: { orderId: poId } });
                for (let idx = 0; idx < data.items.length; idx++) {
                    const it = data.items[idx];
                    const rawItemId = it.id ? String(it.id) : `poitem_${idx}_${Date.now()}`;
                    const scopedItemId = toScopedId(businessId, `${poId}_${rawItemId}`);
                    await db.purchaseOrderItem.create({
                        data: {
                            id: scopedItemId,
                            orderId: poId,
                            name: it.name ?? 'Item',
                            quantity: Number(it.quantity ?? 1),
                            price: Number(it.price ?? 0),
                        },
                    });
                }
            }
            break;
        }
        case 'delivery_challan':
        case 'delivery_challans': {
            const number = String(data.number ?? entityId);
            const existing = await db.deliveryChallan.findFirst({
                where: { businessId, number },
            });
            let verifiedCustomerId = null;
            const rawCustId = data.customer_id ? String(data.customer_id) : (data.customerId ? String(data.customerId) : null);
            if (rawCustId) {
                const scopedCustId = toScopedId(businessId, rawCustId);
                const cust = await db.customer.findFirst({
                    where: { OR: [{ id: scopedCustId }, { id: rawCustId, businessId }] },
                });
                if (cust)
                    verifiedCustomerId = cust.id;
            }
            const dcData = {
                businessId,
                number,
                customerId: verifiedCustomerId,
                customerName: data.customer_name ?? data.customerName ?? null,
                date: data.date ? new Date(data.date) : new Date(),
                address: data.address ?? null,
                transportDetails: data.transport_details ?? data.transportDetails ?? null,
                status: data.status ?? 'Pending',
            };
            const dcId = existing ? existing.id : scopedId;
            if (existing) {
                await db.deliveryChallan.update({ where: { id: existing.id }, data: dcData });
            }
            else {
                await db.deliveryChallan.create({ data: { id: scopedId, ...dcData } });
            }
            if (Array.isArray(data.items) && data.items.length > 0) {
                await db.deliveryChallanItem.deleteMany({ where: { challanId: dcId } });
                for (let idx = 0; idx < data.items.length; idx++) {
                    const it = data.items[idx];
                    const rawItemId = it.id ? String(it.id) : `dcitem_${idx}_${Date.now()}`;
                    const scopedItemId = toScopedId(businessId, `${dcId}_${rawItemId}`);
                    await db.deliveryChallanItem.create({
                        data: {
                            id: scopedItemId,
                            challanId: dcId,
                            name: it.name ?? 'Item',
                            quantity: Number(it.quantity ?? 1),
                        },
                    });
                }
            }
            break;
        }
        case 'return':
        case 'returns': {
            const number = String(data.number ?? entityId);
            const existing = await db.return.findFirst({
                where: { businessId, number },
            });
            const retData = {
                businessId,
                number,
                invoiceId: data.invoice_id ? String(data.invoice_id) : (data.invoiceId ? String(data.invoiceId) : null),
                partyId: data.party_id ? String(data.party_id) : (data.partyId ? String(data.partyId) : null),
                partyName: data.party_name ?? data.partyName ?? null,
                partyType: data.party_type ?? data.partyType ?? 'customer',
                date: data.date ? new Date(data.date) : new Date(),
                subtotal: Number(data.subtotal ?? 0),
                taxable: Number(data.taxable ?? 0),
                tax: Number(data.tax ?? 0),
                total: Number(data.total ?? 0),
                reason: data.reason ?? null,
                status: data.status ?? 'Finalized',
            };
            const retId = existing ? existing.id : scopedId;
            if (existing) {
                await db.return.update({ where: { id: existing.id }, data: retData });
            }
            else {
                await db.return.create({ data: { id: scopedId, ...retData } });
            }
            if (Array.isArray(data.items) && data.items.length > 0) {
                await db.returnItem.deleteMany({ where: { returnId: retId } });
                for (let idx = 0; idx < data.items.length; idx++) {
                    const it = data.items[idx];
                    const rawItemId = it.id ? String(it.id) : `retitem_${idx}_${Date.now()}`;
                    const scopedItemId = toScopedId(businessId, `${retId}_${rawItemId}`);
                    await db.returnItem.create({
                        data: {
                            id: scopedItemId,
                            returnId: retId,
                            name: it.name ?? 'Item',
                            hsn: it.hsn ?? null,
                            gstRate: Number(it.gst_rate ?? it.gstRate ?? 0),
                            quantity: Number(it.quantity ?? 1),
                            price: Number(it.price ?? 0),
                            taxable: Number(it.taxable ?? 0),
                            tax: Number(it.tax ?? 0),
                        },
                    });
                }
            }
            break;
        }
        default:
            console.log(`Sync handler for entity '${entity}' not specifically mapped; stored in sync queue.`);
    }
}
async function nextFreeInvoiceNumber(db, businessId, base) {
    for (let n = 2; n < 1000; n++) {
        const candidate = `${base}-${n}`;
        const taken = await db.invoice.findFirst({ where: { businessId, number: candidate }, select: { id: true } });
        if (!taken)
            return candidate;
    }
    return `${base}-${randomUUID().slice(0, 6)}`;
}
/**
 * Bills are matched by uid first. Legacy bills (stored before uids existed) are matched by bill
 * number, as before. If a *different* bill already owns the number (two phones issued the same
 * number while offline), both bills are kept: the later one gets the next free suffix
 * (INV-0012 -> INV-0012-2) and the change log is rewritten so every phone shows the same number.
 */
async function upsertInvoice(entityId, businessId, uid, data, db) {
    const requestedNumber = strVal(data, 'number')?.trim() || undefined;
    const customerName = strVal(data, 'customer_name', 'customerName');
    const date = dateVal(data, 'date');
    let target = uid ? await db.invoice.findFirst({ where: { businessId, syncUid: uid } }) : null;
    let aliasOf;
    if (!target && uid && !isLegacyUid(uid)) {
        // A plain uid may be the id of a bill created on the server (web dashboard).
        target = await db.invoice.findFirst({
            where: { businessId, syncUid: null, id: { in: [uid, toScopedId(businessId, uid)] } },
        });
    }
    // Bills created before uids existed are identified by their number, as before.
    // A post-upgrade bill (plain uid) is always a new bill, even if its number is taken.
    if (!target && requestedNumber && isLegacyUid(uid)) {
        const byNumber = await db.invoice.findFirst({ where: { businessId, number: requestedNumber } });
        if (byNumber && isLegacyUid(byNumber.syncUid)) {
            const sameBill = !uid || // old app version: number is the only identity it has (previous behaviour)
                byNumber.id === toScopedId(businessId, entityId) ||
                (customerName !== undefined && norm(byNumber.customerName) === norm(customerName)) ||
                (date !== undefined && dayOf(byNumber.date) === dayOf(date));
            if (sameBill) {
                target = byNumber;
                if (uid && byNumber.syncUid && byNumber.syncUid !== uid)
                    aliasOf = uid;
            }
        }
    }
    if (!target && !requestedNumber) {
        throw new Error('INVOICE_NUMBER_MISSING: cannot create a bill without a number');
    }
    let finalNumber = requestedNumber ?? target?.number;
    let adjusted = false;
    if (finalNumber && (!target || target.number !== finalNumber)) {
        const clash = await db.invoice.findFirst({
            where: { businessId, number: finalNumber, ...(target ? { NOT: { id: target.id } } : {}) },
            select: { id: true },
        });
        if (clash) {
            finalNumber = await nextFreeInvoiceNumber(db, businessId, finalNumber);
            adjusted = true;
        }
    }
    const hasCustomerInfo = val(data, 'customer_uid', 'customerUid', 'customer_id', 'customerId', 'customer_name', 'customerName') !== undefined;
    const customerId = hasCustomerInfo
        ? await resolveRef(db.customer, businessId, val(data, 'customer_uid', 'customerUid'), val(data, 'customer_id', 'customerId'), (row) => customerName === undefined || norm(row.name) === norm(customerName))
        : undefined;
    const complianceMeta = objectVal(data, 'custom_fields_json', 'customFieldsJson');
    const fields = {
        number: finalNumber,
        customerId,
        customerName,
        date,
        dueDate: dateVal(data, 'due_date', 'dueDate'),
        gstType: strVal(data, 'gst_type', 'gstType'),
        subtotal: intVal(data, 'subtotal'),
        discount: intVal(data, 'discount'),
        taxable: intVal(data, 'taxable'),
        cgst: intVal(data, 'cgst'),
        sgst: intVal(data, 'sgst'),
        igst: intVal(data, 'igst'),
        cess: intVal(data, 'cess'),
        roundOff: intVal(data, 'round_off', 'roundOff'),
        total: intVal(data, 'total'),
        amountPaid: intVal(data, 'amount_paid', 'amountPaid'),
        paymentMode: strVal(data, 'payment_mode', 'paymentMode'),
        status: strVal(data, 'status'),
        notes: strVal(data, 'notes'),
        irn: strVal(data, 'irn'),
        ackNo: strVal(data, 'ack_no', 'ackNo') ?? strVal(complianceMeta, 'ack_no'),
        ackDate: strVal(data, 'ack_date', 'ackDate') ?? strVal(complianceMeta, 'ack_date'),
        signedQrCode: strVal(data, 'signed_qr_code', 'signedQrCode') ?? strVal(complianceMeta, 'signed_qr_code'),
        einvoiceStatus: strVal(data, 'einvoice_status', 'einvoiceStatus') ?? strVal(complianceMeta, 'einvoice_status'),
        einvoiceCancelledAt: dateVal(data, 'einvoice_cancel_date', 'einvoiceCancelledAt') ?? dateVal(complianceMeta, 'einvoice_cancel_date'),
        einvoiceCancelReason: strVal(data, 'einvoice_cancel_reason', 'einvoiceCancelReason') ?? strVal(complianceMeta, 'einvoice_cancel_reason'),
        einvoiceCancelRemarks: strVal(data, 'einvoice_cancel_remarks', 'einvoiceCancelRemarks') ?? strVal(complianceMeta, 'einvoice_cancel_remarks'),
        ewbNo: strVal(data, 'eway_bill_number', 'ewbNo'),
        ewbStatus: strVal(data, 'ewb_status', 'ewbStatus') ?? strVal(complianceMeta, 'ewb_status'),
        ewbDate: strVal(data, 'ewb_date', 'ewbDate') ?? strVal(complianceMeta, 'ewb_date'),
        ewbValidUntil: strVal(data, 'ewb_valid_until', 'ewbValidUntil') ?? strVal(complianceMeta, 'ewb_valid_until'),
        ewbCancelledAt: dateVal(data, 'ewb_cancel_date', 'ewbCancelledAt') ?? dateVal(complianceMeta, 'ewb_cancel_date'),
        ewbCancelReason: strVal(data, 'ewb_cancel_reason', 'ewbCancelReason') ?? strVal(complianceMeta, 'ewb_cancel_reason'),
        ewbCancelRemarks: strVal(data, 'ewb_cancel_remarks', 'ewbCancelRemarks') ?? strVal(complianceMeta, 'ewb_cancel_remarks'),
        vehicleNumber: strVal(data, 'vehicle_number', 'vehicleNumber') ?? strVal(complianceMeta, 'vehicle_number'),
        ewbDistanceKm: intVal(data, 'distance_km', 'ewbDistanceKm') ?? intVal(complianceMeta, 'distance_km'),
        ewbTransportMode: strVal(data, 'transport_mode', 'ewbTransportMode') ?? strVal(complianceMeta, 'transport_mode'),
        transporterName: strVal(data, 'transporter_name', 'transporterName') ?? strVal(complianceMeta, 'transporter_name'),
        transporterId: strVal(data, 'transporter_id', 'transporterId') ?? strVal(complianceMeta, 'transporter_id'),
        transDocNo: strVal(data, 'trans_doc_no', 'transDocNo') ?? strVal(complianceMeta, 'trans_doc_no'),
    };
    // Bills synced before this change never reduced server stock: leave them alone.
    const stockTracked = !target || target.stockApplied === true;
    const qtyBefore = target?.stockApplied && !isCancelledRow(target.status) ? await invoiceQty(db, target.id) : new Map();
    let invId;
    if (target) {
        invId = target.id;
        await db.invoice.update({
            where: { id: target.id },
            data: defined({ ...fields, ...(uid && !target.syncUid ? { syncUid: uid } : {}) }),
        });
    }
    else {
        invId = await newRowId(db.invoice, businessId, entityId, uid);
        await db.invoice.create({
            data: {
                ...defined(fields),
                id: invId,
                businessId,
                number: finalNumber,
                customerName: customerName ?? 'Walk-in Customer',
                date: date ?? new Date(),
                syncUid: uid,
            },
        });
    }
    if (Array.isArray(data.items) && data.items.length > 0) {
        await db.invoiceItem.deleteMany({ where: { invoiceId: invId } });
        for (let idx = 0; idx < data.items.length; idx++) {
            const it = data.items[idx] ?? {};
            const itemName = strVal(it, 'name') ?? 'Item';
            const productId = await resolveRef(db.product, businessId, val(it, 'product_uid', 'productUid'), val(it, 'product_id', 'productId'), (row) => norm(row.name) === norm(itemName));
            await db.invoiceItem.create({
                data: {
                    id: `${invId}_i${idx}_${randomUUID()}`,
                    invoiceId: invId,
                    productId,
                    name: itemName,
                    hsn: strVal(it, 'hsn') ?? null,
                    gstRate: intVal(it, 'gst_rate', 'gstRate') ?? 0,
                    quantity: floatVal(it, 'quantity') ?? 1,
                    price: intVal(it, 'price') ?? 0,
                    discount: intVal(it, 'discount') ?? 0,
                    discountPercent: floatVal(it, 'discount_percent', 'discountPercent') ?? 0,
                    taxable: intVal(it, 'taxable') ?? 0,
                    tax: intVal(it, 'tax') ?? 0,
                    unit: strVal(it, 'unit') ?? null,
                },
            });
        }
    }
    if (stockTracked && !aliasOf) {
        const now = await db.invoice.findUnique({ where: { id: invId }, select: { status: true } });
        const cancelled = isCancelledRow(now?.status, data);
        await applyStockDelta(db, businessId, qtyBefore, cancelled ? new Map() : await invoiceQty(db, invId), -1);
        await db.invoice.update({ where: { id: invId }, data: { stockApplied: !cancelled } });
    }
    if (adjusted || aliasOf) {
        return {
            adjustedPayload: {
                ...data,
                number: finalNumber,
                ...(aliasOf ? { uid: target.syncUid, _uidAliasOf: aliasOf } : uid ? { uid } : {}),
                _serverAdjusted: true,
                ...(adjusted ? { _numberAdjustedFrom: requestedNumber } : {}),
            },
        };
    }
}
function decodeSyncPullCursor(raw) {
    if (!raw)
        return null;
    if (!raw.startsWith('c1.')) {
        const legacyDate = new Date(raw);
        if (!Number.isFinite(legacyDate.getTime())) {
            throw new Error('Invalid sync cursor');
        }
        // Legacy cursors keep their original strict timestamp semantics for the
        // first upgraded request. New responses always use the composite cursor.
        return {
            version: 1,
            timestamp: legacyDate.toISOString(),
            // Sort after every source at this timestamp to retain legacy strict-gt behavior.
            source: '\uffff',
            sourceId: '',
        };
    }
    try {
        const parsed = JSON.parse(Buffer.from(raw.slice(3), 'base64url').toString('utf8'));
        const date = new Date(parsed.timestamp);
        if (parsed.version !== 1 ||
            !Number.isFinite(date.getTime()) ||
            typeof parsed.source !== 'string' ||
            typeof parsed.sourceId !== 'string') {
            throw new Error('Invalid cursor fields');
        }
        return {
            version: 1,
            timestamp: date.toISOString(),
            source: parsed.source,
            sourceId: parsed.sourceId,
        };
    }
    catch {
        throw new Error('Invalid sync cursor');
    }
}
function encodeSyncPullCursor(cursor) {
    return `c1.${Buffer.from(JSON.stringify(cursor)).toString('base64url')}`;
}
const PULL_TABLES = [
    ['customer', 'Customer'], ['supplier', 'Supplier'], ['product', 'Product'], ['invoice', 'Invoice'],
    ['quotation', 'Quotation'], ['sales_order', 'SalesOrder'], ['purchase_order', 'PurchaseOrder'],
    ['delivery_challan', 'DeliveryChallan'], ['return', 'Return'], ['payment', 'Payment'],
    ['expense', 'Expense'], ['bank_account', 'BankAccount'], ['cheque', 'Cheque'],
];
/** Sources whose table has a row for this business created at/after `since`. */
async function tablesWithRowsSince(businessId, since) {
    // Only on PostgreSQL (production). Tests use SQLite: scan every table.
    if (!String(process.env.DATABASE_URL ?? '').startsWith('postgres')) {
        return new Set(PULL_TABLES.map(([src]) => src));
    }
    try {
        const sql = PULL_TABLES.map(([src, table]) => `SELECT '${src}' AS s WHERE EXISTS (SELECT 1 FROM "${table}" WHERE "businessId" = $1 AND "createdAt" >= $2)`).join(' UNION ALL ');
        const rows = await prisma.$queryRawUnsafe(sql, businessId, since);
        return new Set(rows.map((r) => r.s));
    }
    catch {
        // If the check fails, fall back to scanning every table (old behaviour).
        return new Set(PULL_TABLES.map(([src]) => src));
    }
}
export async function pullSyncChanges(businessId, since, requestedLimit = 100) {
    const limit = Math.max(1, Math.min(500, Math.trunc(Number(requestedLimit) || 100)));
    const cursor = decodeSyncPullCursor(since);
    const sinceDate = cursor ? new Date(cursor.timestamp) : new Date(0);
    // Each table is an independent ordered stream. The opaque cursor contains
    // (timestamp, source table, source row id), so rows sharing one timestamp
    // cannot disappear at a page boundary.
    const whereAfter = (source) => {
        if (!cursor)
            return { businessId, createdAt: { gt: new Date(0) } };
        const alternatives = [{ createdAt: { gt: sinceDate } }];
        if (source > cursor.source) {
            alternatives.push({ createdAt: sinceDate });
        }
        else if (source === cursor.source) {
            alternatives.push({ createdAt: sinceDate, id: { gt: cursor.sourceId } });
        }
        return { businessId, OR: alternatives };
    };
    // Server tables are only streamed for rows that never came through the change log
    // (e.g. created from the web dashboard or seed data). Rows that phones pushed are
    // delivered from the change log itself, which carries the device's full record and
    // its global uid; streaming both used to replay stale or collided server rows.
    // Stock moves are not streamed: each phone derives stock from bills and purchases.
    const tables = [
        { source: 'customer', delegate: prisma.customer, logEntities: ['customer', 'customers'], entityFor: () => 'customer' },
        { source: 'supplier', delegate: prisma.supplier, logEntities: ['supplier', 'suppliers'], entityFor: () => 'supplier' },
        { source: 'product', delegate: prisma.product, logEntities: ['product', 'products'], entityFor: () => 'product' },
        { source: 'invoice', delegate: prisma.invoice, include: { items: true }, logEntities: ['invoice', 'invoices'], entityFor: () => 'invoice' },
        { source: 'quotation', delegate: prisma.quotation, include: { items: true }, logEntities: ['quotation', 'quotations'], entityFor: () => 'quotation' },
        { source: 'sales_order', delegate: prisma.salesOrder, include: { items: true }, logEntities: ['order', 'orders', 'sales_order', 'sales_orders'], entityFor: () => 'sales_order' },
        { source: 'purchase_order', delegate: prisma.purchaseOrder, include: { items: true }, logEntities: ['purchase_order', 'purchase_orders'], entityFor: () => 'purchase_order' },
        { source: 'delivery_challan', delegate: prisma.deliveryChallan, include: { items: true }, logEntities: ['delivery_challan', 'delivery_challans'], entityFor: () => 'delivery_challan' },
        { source: 'return', delegate: prisma.return, include: { items: true }, logEntities: ['return', 'returns'], entityFor: () => 'return' },
        { source: 'payment', delegate: prisma.payment, logEntities: ['payment', 'payments'], entityFor: () => 'payment' },
        { source: 'expense', delegate: prisma.expense, logEntities: ['expense', 'expenses', 'purchase', 'purchases'], entityFor: (row) => (row.category === 'Purchase' ? 'purchase' : 'expense') },
        { source: 'bank_account', delegate: prisma.bankAccount, logEntities: ['bank_account', 'bank_accounts'], entityFor: () => 'bank_account' },
        { source: 'cheque', delegate: prisma.cheque, logEntities: ['cheque', 'cheques'], entityFor: () => 'cheque' },
    ];
    const orderBy = [{ createdAt: 'asc' }, { id: 'asc' }];
    // One cheap query first: which tables have any row at or after the cursor?
    // Usually none, so a normal sync no longer runs 13 table scans (each holding
    // a database connection). Tables with rows still get the exact query below.
    const active = await tablesWithRowsSince(businessId, cursor ? sinceDate : new Date(0));
    const [tableRows, logRows] = await Promise.all([
        Promise.all(tables.map((t) => !active.has(t.source) ? Promise.resolve([]) : t.delegate.findMany({
            where: whereAfter(t.source),
            ...(t.include ? { include: t.include } : {}),
            take: limit + 1,
            orderBy,
        }))),
        prisma.syncQueueItem.findMany({
            // 'superseded' = an old failed change that newer data replaced (see
            // scripts/repair-sync-failures.ts); never hand stale data to phones.
            where: { ...whereAfter('sync_queue'), status: { not: 'superseded' } },
            take: limit + 1,
            orderBy: orderBy,
        }),
    ]);
    const candidates = [];
    for (let t = 0; t < tables.length; t++) {
        const table = tables[t];
        const rows = tableRows[t];
        if (rows.length === 0)
            continue;
        // Legacy rows (no syncUid) that phones pushed are identified by their phone-local id in the log.
        const legacyIds = rows.filter((r) => !r.syncUid).map((r) => fromScopedId(businessId, r.id));
        const logged = new Set();
        if (legacyIds.length > 0) {
            const hits = await prisma.syncQueueItem.findMany({
                where: { businessId, entity: { in: table.logEntities }, entityId: { in: legacyIds } },
                select: { entityId: true },
                distinct: ['entityId'],
            });
            for (const h of hits)
                logged.add(h.entityId);
        }
        for (const row of rows) {
            const covered = !!row.syncUid || logged.has(fromScopedId(businessId, row.id));
            const uid = row.syncUid ?? fromScopedId(businessId, row.id);
            let payloadObj = { ...row, uid, _serverRow: true };
            if (table.source === 'expense' && row.category === 'Purchase' && row.description && row.description.includes('<!--ITEMS:')) {
                try {
                    const parts = row.description.split('<!--ITEMS:');
                    payloadObj.description = parts[0].trim() || null;
                    payloadObj.items = JSON.parse(parts[1].replace('-->', '').trim());
                }
                catch {
                    // Preserve the original description if legacy item metadata is malformed.
                }
            }
            candidates.push({
                entity: table.entityFor(row),
                entityId: uid,
                op: 'upsert',
                payload: JSON.stringify(payloadObj),
                timestamp: row.createdAt.toISOString(),
                _source: table.source,
                _sourceId: String(row.id),
                _skip: covered,
            });
        }
    }
    for (const row of logRows) {
        let parsed = null;
        if (row.payload) {
            try {
                parsed = JSON.parse(row.payload);
            }
            catch {
                parsed = null;
            }
        }
        const uid = payloadUid(parsed, row.entityId);
        candidates.push({
            entity: row.entity,
            entityId: uid ?? fromScopedId(businessId, row.entityId),
            op: row.op,
            payload: row.payload ?? JSON.stringify({ id: row.entityId }),
            timestamp: row.createdAt.toISOString(),
            _source: 'sync_queue',
            _sourceId: String(row.id),
        });
    }
    const compare = (a, b) => a.timestamp.localeCompare(b.timestamp) ||
        a._source.localeCompare(b._source) ||
        a._sourceId.localeCompare(b._sourceId);
    candidates.sort(compare);
    // Each stream fetched limit+1 rows after the cursor, so the first `limit` of the merged
    // list are exactly the next `limit` changes overall. The cursor moves to the last of them.
    const page = candidates.slice(0, limit);
    const hasMore = candidates.length > limit;
    const last = page[page.length - 1];
    const nextCursor = last
        ? encodeSyncPullCursor({ version: 1, timestamp: last.timestamp, source: last._source, sourceId: last._sourceId })
        : (since ?? encodeSyncPullCursor({ version: 1, timestamp: new Date(0).toISOString(), source: '', sourceId: '' }));
    // Coalesce several versions of the same record inside this page (keyed by the global uid,
    // so two different records that share a phone-local id are never merged), keeping the
    // newest payload and preserving line items when a later partial update omitted them.
    const canonicalEntity = (e) => {
        const lower = e.toLowerCase();
        const map = {
            customers: 'customer', suppliers: 'supplier', products: 'product', invoices: 'invoice',
            payments: 'payment', expenses: 'expense', purchases: 'purchase', quotations: 'quotation',
            orders: 'sales_order', order: 'sales_order', sales_orders: 'sales_order',
            purchase_orders: 'purchase_order', delivery_challans: 'delivery_challan', returns: 'return',
            bank_accounts: 'bank_account', cheques: 'cheque', staff_members: 'staff', staff_member: 'staff',
            businesses: 'business',
        };
        return map[lower] ?? lower;
    };
    const deduped = new Map();
    for (const change of page) {
        if (change._skip)
            continue;
        const key = `${canonicalEntity(change.entity)}:${change.entityId}`;
        const previous = deduped.get(key);
        if (previous && previous.payload && change.payload && change.op !== 'delete') {
            try {
                const previousPayload = JSON.parse(previous.payload);
                const currentPayload = JSON.parse(change.payload);
                if (Array.isArray(previousPayload.items) && (!Array.isArray(currentPayload.items) || currentPayload.items.length === 0)) {
                    currentPayload.items = previousPayload.items;
                    change.payload = JSON.stringify(currentPayload);
                }
            }
            catch {
                // Leave payloads unchanged if either is not valid JSON.
            }
        }
        deduped.delete(key); // re-insert so the record sorts at its newest position
        deduped.set(key, change);
    }
    return {
        changes: Array.from(deduped.values()).map(({ _source, _sourceId, _skip, ...change }) => change),
        serverTime: nextCursor,
        hasMore,
    };
}
// ---------------------------------------------------------------------------
// Staff accounts (release 1.0.18)
// ---------------------------------------------------------------------------
/** Last 10 digits of a phone number. */
export function staffPhoneKey(raw) {
    const digits = String(raw ?? '').replace(/\D/g, '');
    return digits.length > 10 ? digits.slice(-10) : digits;
}
async function findStaffAccount(db, businessId, entityId, uid, phone, forDelete = false) {
    if (uid) {
        const byUid = await db.staffAccount.findFirst({ where: { businessId, syncUid: uid } });
        if (byUid)
            return byUid;
    }
    // Fallbacks may only pick a row that is not known as a different record:
    // a late delete of an old staff entry must not switch off the same person
    // re-added later (new uid), and phone-local ids differ between phones.
    // (A save is the newest truth for that phone number, so it takes the row over.)
    const sameRecord = (row) => row && (!forDelete || !uid || !row.syncUid || row.syncUid === uid) ? row : null;
    if (phone) {
        const byPhone = sameRecord(await db.staffAccount.findFirst({ where: { businessId, phone } }));
        if (byPhone)
            return byPhone;
    }
    const localId = Number.parseInt(String(entityId), 10);
    if (!phone && Number.isFinite(localId) && localId > 0) {
        return sameRecord(await db.staffAccount.findFirst({ where: { businessId, localId, syncUid: null } }));
    }
    return null;
}
export async function upsertStaffAccount(businessId, entityId, uid, data, db = prisma, opts = {}) {
    const phone = staffPhoneKey(data.phone);
    if (phone.length < 10)
        return;
    const pin = data.pin == null ? '' : String(data.pin).trim();
    const isActive = !(data.is_active === 0 || data.is_active === false || data.isActive === false || data.inactive === 1);
    const role = String(data.role ?? 'cashier');
    const roleTitle = data.role_title ?? data.roleTitle ?? null;
    const rawPerms = data.permissions;
    const permissions = rawPerms == null || rawPerms === ''
        ? null
        : (typeof rawPerms === 'string' ? rawPerms : JSON.stringify(rawPerms));
    const localId = Number.parseInt(String(entityId), 10);
    const existing = await findStaffAccount(db, businessId, entityId, uid, phone);
    const pinChanged = existing
        ? (pin ? !(existing.pinHash && await verifyPassword(pin, existing.pinHash)) : !!existing.pinHash)
        : false;
    // Removing access, changing the PIN, the role or the permissions signs the
    // staff member out of their other phones.
    const revoke = !!existing && (pinChanged ||
        existing.isActive !== isActive ||
        existing.role !== role ||
        (existing.permissions ?? null) !== permissions);
    const fields = {
        name: String(data.name ?? existing?.name ?? 'Staff'),
        phone,
        role,
        roleTitle: roleTitle == null ? null : String(roleTitle),
        permissions,
        isActive,
        ...(Number.isFinite(localId) && localId > 0 ? { localId } : {}),
        ...(uid ? { syncUid: uid } : {}),
        ...(existing && !pinChanged ? {} : { pinHash: pin ? await hashPassword(pin) : null }),
    };
    // Plan limit: the owner counts as one user, so a plan for N users allows
    // N - 1 active staff (the app checks the same). Checked by the server too,
    // so a changed phone cannot add more. Removing staff is always allowed.
    if (opts.enforcePlanLimit !== false && isActive && (!existing || !existing.isActive)) {
        await assertStaffSeatAvailable(businessId, existing?.id ?? null, db);
    }
    if (existing) {
        // Another row of this business may already hold the new phone number.
        if (existing.phone !== phone) {
            await db.staffAccount.deleteMany({ where: { businessId, phone, NOT: { id: existing.id } } });
        }
        await db.staffAccount.update({
            where: { id: existing.id },
            data: { ...fields, ...(revoke ? { tokenVersion: { increment: 1 } } : {}) },
        });
    }
    else {
        await db.staffAccount.create({ data: { businessId, ...fields } });
    }
}
export class StaffLimitReachedError extends Error {
    limit;
    tier;
    code = 'SUBSCRIPTION_LIMIT_REACHED';
    statusCode = 403;
    constructor(limit, tier) {
        super(`Your ${tier} plan allows ${limit} user${limit === 1 ? '' : 's'} including the owner. ` +
            'Remove a staff member or upgrade to add more.');
        this.limit = limit;
        this.tier = tier;
        this.name = 'StaffLimitReachedError';
    }
}
async function assertStaffSeatAvailable(businessId, exceptId, db) {
    const business = await db.business.findUnique({
        where: { id: businessId },
        select: { name: true, phone: true, email: true, owner: { select: { email: true, role: true } } },
    });
    if (!business)
        return;
    if (isExemptBusiness(business.owner ?? {}, business))
        return;
    const status = await getBusinessSubscriptionStatus(businessId, db, { planOnly: true });
    const limit = status.plan.limits.staffUsers;
    if (limit === -1)
        return;
    const activeStaff = await db.staffAccount.count({
        where: { businessId, isActive: true, ...(exceptId ? { NOT: { id: exceptId } } : {}) },
    });
    if (activeStaff + 1 /* owner */ + 1 /* this one */ > limit) {
        throw new StaffLimitReachedError(limit, status.planName ?? status.tier);
    }
}
async function deactivateStaffAccount(businessId, entityId, uid, data, db = prisma) {
    const existing = await findStaffAccount(db, businessId, entityId, uid, staffPhoneKey(data.phone), true);
    if (!existing || !existing.isActive)
        return; // already removed: nothing to end
    await db.staffAccount.update({
        where: { id: existing.id },
        // The PIN is a sign-in secret: a removed staff member no longer needs one kept.
        data: { isActive: false, pinHash: null, tokenVersion: { increment: 1 } },
    });
}
/**
 * Staff added before staff sign-in existed (or while the server was older)
 * have no sign-in record yet. Their details are already in the sync history
 * the owner's phones sent; replaying it in order gives each person their
 * latest state (added, changed, removed). Safe to run again: it only fills
 * in or updates sign-in records, never touches any other data.
 */
export async function backfillStaffAccounts(db = prisma, businessId) {
    const items = await db.syncQueueItem.findMany({
        where: {
            entity: { in: ['staff', 'staff_member', 'staff_members'] },
            status: { not: 'superseded' },
            ...(businessId ? { businessId } : {}),
        },
        orderBy: [{ createdAt: 'asc' }, { id: 'asc' }],
        select: { businessId: true, entityId: true, op: true, payload: true },
    });
    // Latest entry per person (by uid, else by phone).
    const latest = new Map();
    for (const item of items) {
        let data;
        try {
            data = typeof item.payload === 'string' ? JSON.parse(item.payload) : (item.payload ?? {});
        }
        catch {
            continue;
        }
        const uid = payloadUid(data, item.entityId);
        const phone = staffPhoneKey(data.phone);
        const key = `${item.businessId}|${uid ?? `p:${phone}`}`;
        const prev = latest.get(key);
        // A delete payload may lack the phone: keep the one we knew.
        if (prev && !data.phone && prev.data.phone)
            data = { ...data, phone: prev.data.phone };
        latest.set(key, { businessId: item.businessId, entityId: item.entityId, op: String(item.op).toLowerCase(), data, uid });
    }
    let created = 0;
    for (const e of latest.values()) {
        if (e.op === 'delete' || e.data.is_active === 0 || e.data.is_active === false)
            continue;
        const phone = staffPhoneKey(e.data.phone);
        if (phone.length < 10)
            continue;
        // Records the live sync already keeps are left exactly as they are.
        const exists = await db.staffAccount.findFirst({
            where: { businessId: e.businessId, OR: [...(e.uid ? [{ syncUid: e.uid }] : []), { phone }] },
            select: { id: true },
        });
        if (exists)
            continue;
        // Restoring sign-ins for staff that already exist: never blocked by the plan limit.
        await upsertStaffAccount(e.businessId, e.entityId, e.uid, e.data, db, { enforcePlanLimit: false });
        created++;
    }
    return { items: items.length, people: latest.size, created };
}
/** Staff sign-in: the active staff accounts with this phone whose PIN matches. */
export async function findStaffForLogin(phoneRaw, pin, businessId) {
    const phone = staffPhoneKey(phoneRaw);
    if (phone.length < 10 || !/^\d{4,6}$/.test(pin))
        return null;
    const candidates = await prisma.staffAccount.findMany({
        where: { phone, isActive: true, ...(businessId ? { businessId } : {}) },
        orderBy: { updatedAt: 'desc' },
    });
    for (const c of candidates) {
        if (c.pinHash && await verifyPassword(pin, c.pinHash))
            return c;
    }
    return null;
}
