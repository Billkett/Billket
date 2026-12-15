import { prisma } from './db.js';
import { payloadUid, pullSyncChanges } from './sync.js';
import { onBusinessChanged } from './liveEvents.js';
import { applyLogChanges, type LogRecord } from '../reportlib/logRecords.js';
import { docsOf, type Doc } from '../reportlib/documents.js';
import { purchaseLinesFromLog, purchasePaidFromLog, purchasesOf, type PurchaseBill } from '../reportlib/purchases.js';
import { withPaidAtBilling, withPaymentsAtBilling } from '../reportlib/reports.js';
import type { Expense, Invoice, Party, Payment, Product } from '../reportlib/model.js';
import { refUid } from '../reportlib/ids.js';

/**
 * Everything the reports read for one business, assembled exactly as the web app used to do in the
 * browser (ReportsPage): the REST tables as JSON plus a replay of the change log for records that
 * only live there (purchase lines, credit/debit notes, estimates, challans…).
 */
/** Tables as the REST API returns them, except invoices come without their item lines (loaded only when needed). */
export type TableData = {
  invoices: Invoice[]; payments: Payment[]; expenses: Expense[]; products: Product[]; customers: Party[]; suppliers: Party[];
};
export type ReportData = {
  invoices: Invoice[]; payments: Payment[]; expenses: Expense[]; products: Product[];
  customers: Party[]; suppliers: Party[]; purchases: PurchaseBill[]; notes: Doc[]; allDocs: Doc[];
  loadedAt: number;
};

/** Plain JSON copy, so dates are ISO strings as the browser received them. */
const json = <T>(rows: unknown): T => JSON.parse(JSON.stringify(rows)) as T;

async function replayLog(businessId: string): Promise<LogRecord[]> {
  const records = new Map<string, LogRecord>();
  let cursor: string | undefined;
  for (let page = 0; page < 1000; page += 1) {
    const result = await pullSyncChanges(businessId, cursor, 500);
    applyLogChanges(records, result.changes as { entity: string; entityId: string; op: string; payload: string; timestamp: string }[]);
    cursor = result.serverTime ?? cursor;
    if (!result.hasMore) break;
  }
  return [...records.values()];
}

/**
 * Current records of a few change-log-only entities, in the form /sync/pull sends them, replayed on the
 * server without reading the whole log. Entity names are matched as phones send them (any case).
 */
export async function logChangesFor(businessId: string, entities: string[]) {
  const names = [...new Set(entities.flatMap((e) => [e, e.toLowerCase(), e[0].toUpperCase() + e.slice(1)]))];
  const rows = await prisma.syncQueueItem.findMany({
    where: { businessId, entity: { in: names }, status: { not: 'superseded' } },
    orderBy: [{ createdAt: 'asc' }, { id: 'asc' }],
  });
  return rows.map((row) => {
    let parsed: Record<string, unknown> | null = null;
    try { parsed = row.payload ? JSON.parse(row.payload) : null; } catch { parsed = null; }
    const scoped = row.entityId.startsWith(`${businessId}_`) ? row.entityId.slice(businessId.length + 1) : row.entityId;
    return { entity: row.entity, entityId: payloadUid(parsed, row.entityId) ?? scoped, op: row.op, payload: row.payload ?? JSON.stringify({ id: row.entityId }), timestamp: row.createdAt.toISOString() };
  });
}

export async function logRecordsFor(businessId: string, entities: string[]): Promise<LogRecord[]> {
  return [...applyLogChanges(new Map<string, LogRecord>(), await logChangesFor(businessId, entities)).values()];
}

const flagOn = (value: unknown) => value === 1 || value === true || value === '1' || value === 'true';

/**
 * Customers and suppliers a phone deleted or marked inactive. Phones record that in the change log; the
 * table row stays (old bills still point at it), so lists and totals must leave these parties out, as the
 * app does.
 */
export async function hiddenPartyUids(businessId: string): Promise<Set<string>> {
  const deleted = new Map<string, LogRecord>();
  const records = applyLogChanges(new Map<string, LogRecord>(), await logChangesFor(businessId, ['customer', 'customers', 'supplier', 'suppliers']), deleted);
  const hidden = new Set<string>();
  for (const record of records.values()) if (flagOn(record.data.inactive) || record.data.is_active === 0 || record.data.is_active === false) hidden.add(record.uid);
  for (const record of deleted.values()) hidden.add(record.uid);
  return hidden;
}

/**
 * Purchase bills and expenses a phone cancelled (or an older phone deleted). The server keeps the row
 * (it never erases data) but phones leave these out of every total, so the web must too: before this,
 * a cancelled purchase still counted in the web's "This month" purchases.
 */
export async function removedExpenseUids(businessId: string): Promise<Set<string>> {
  const removed = new Set<string>();
  for (const change of await logChangesFor(businessId, ['expense', 'expenses', 'purchase', 'purchases'])) {
    let uid = change.entityId;
    try { const data = JSON.parse(change.payload || '{}'); if (data && data.uid) uid = String(data.uid); } catch { /* keep entityId */ }
    if (change.op === 'delete') removed.add(uid); else removed.delete(uid);
  }
  return removed;
}

/** Marks parties hidden on phones as inactive. */
export function markHidden<T extends { id: string; syncUid?: string | null; inactive?: boolean }>(businessId: string, rows: T[], hidden: Set<string>): T[] {
  return rows.map((row) => (row.inactive || !hidden.has(refUid(businessId, row)) ? row : { ...row, inactive: true }));
}

async function loadTables(businessId: string): Promise<TableData> {
  const where = { businessId };
  const [invoices, payments, expenses, products, customers, suppliers, hidden, removedExpenses] = await Promise.all([
    prisma.invoice.findMany({ where }),
    prisma.payment.findMany({ where }),
    prisma.expense.findMany({ where }),
    prisma.product.findMany({ where }),
    prisma.customer.findMany({ where }),
    prisma.supplier.findMany({ where }),
    hiddenPartyUids(businessId),
    removedExpenseUids(businessId),
  ]);
  const liveExpenses = expenses.filter((row) => !removedExpenses.has(refUid(businessId, row)));
  return {
    invoices: json<Invoice[]>(invoices), payments: json<Payment[]>(payments), expenses: json<Expense[]>(liveExpenses),
    products: json<Product[]>(products),
    customers: markHidden(businessId, json<Party[]>(customers), hidden), suppliers: markHidden(businessId, json<Party[]>(suppliers), hidden),
  };
}

/** Item lines for the given bills (all of the business's bills when ids is omitted), grouped by bill. */
export async function invoiceItems(businessId: string, ids?: string[]) {
  const rows = await prisma.invoiceItem.findMany({ where: ids ? { invoiceId: { in: ids } } : { invoice: { businessId } } });
  const byInvoice = new Map<string, Invoice['items']>();
  for (const item of json<(Invoice['items'][number] & { invoiceId: string })[]>(rows)) {
    const list = byInvoice.get(item.invoiceId);
    if (list) list.push(item); else byInvoice.set(item.invoiceId, [item]);
  }
  return byInvoice;
}

async function loadFull(tablesPromise: Promise<TableData>, businessId: string): Promise<ReportData> {
  const [tables, log, items] = await Promise.all([tablesPromise, replayLog(businessId), invoiceItems(businessId)]);
  const paymentLog = log.filter((record) => record.entity === 'payment' || record.entity === 'payments');
  const inv = withPaidAtBilling(businessId, tables.invoices.map((invoice) => ({ ...invoice, items: items.get(invoice.id) ?? [] })), tables.payments, paymentLog);
  const { payments: pay, expenses: exp } = tables;
  const purchases = purchasesOf(exp, pay, purchasePaidFromLog(log), purchaseLinesFromLog(log));
  const notes = [...docsOf(log, 'credit_note'), ...docsOf(log, 'debit_note')];
  const allDocs = (['quotation', 'sales_order', 'challan', 'purchase_order', 'credit_note', 'debit_note'] as const).flatMap((kind) => docsOf(log, kind));
  return { ...tables, invoices: inv, payments: withPaymentsAtBilling(inv, purchases, pay), purchases, notes, allDocs, loadedAt: Date.now() };
}

// Small in-memory cache: switching between reports, periods or list pages doesn't reload the business.
// Every saved change drops the business's entry (sync pushes announce themselves; other writes are caught
// by forgetBusiness from an onResponse hook), so the TTL is only a safety net.
const TTL_MS = 5 * 60_000;
const MAX_BUSINESSES = 20;
type Entry = { at: number; tables: Promise<TableData>; full?: Promise<ReportData> };
const cache = new Map<string, Entry>();
onBusinessChanged((businessId) => { cache.delete(businessId); });

function entry(businessId: string): Entry {
  const hit = cache.get(businessId);
  if (hit && Date.now() - hit.at < TTL_MS) return hit;
  const tables = loadTables(businessId);
  const fresh: Entry = { at: Date.now(), tables };
  cache.delete(businessId);
  cache.set(businessId, fresh);
  tables.catch(() => { if (cache.get(businessId) === fresh) cache.delete(businessId); });
  while (cache.size > MAX_BUSINESSES) cache.delete(cache.keys().next().value as string);
  return fresh;
}

/** Just the tables (Home dashboard): no change-log replay. */
export function tableData(businessId: string): Promise<TableData> { return entry(businessId).tables; }

/** Tables plus the change-log replay (reports). */
export function reportData(businessId: string): Promise<ReportData> {
  const e = entry(businessId);
  if (!e.full) {
    e.full = loadFull(e.tables, businessId);
    e.full.catch(() => { if (cache.get(businessId) === e) cache.delete(businessId); });
  }
  return e.full;
}

export function forgetBusiness(businessId: string) { cache.delete(businessId); }

export function clearReportCache() { cache.clear(); }
