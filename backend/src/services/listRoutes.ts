import type { FastifyInstance, FastifyReply, FastifyRequest } from 'fastify';
import { z } from 'zod';
import { invoiceItems, logChangesFor, reportData, tableData } from './reportData.js';

/**
 * Settings records that live only in the change log and that every page may need (app lock PIN hash,
 * bill design, business profile). Kept to this list on purpose: staff records carry PINs and are not served here.
 */
export const SETTINGS_ENTITIES = ['txn_app_lock', 'txn_invoice_settings', 'business', 'businesses'] as const;
import { invoiceBalances } from '../reportlib/ledger.js';
import { filterInvoices, summarizeInvoices } from '../reportlib/invoiceView.js';
import { DOC_CONFIG, docToDraftLines, nextDocNumber } from '../reportlib/documents.js';
import { dartRound } from '../reportlib/billing.js';
import { nextPurchaseNumber, purchaseTotals } from '../reportlib/purchases.js';
import { partyStatement } from '../reportlib/reports.js';
import { refUid } from '../reportlib/ids.js';

type Authorize = (request: FastifyRequest, reply: FastifyReply) => Promise<string | null>;

export const PAGE_SIZE = 50;
const pageSchema = z.object({
  limit: z.coerce.number().int().min(1).max(200).default(PAGE_SIZE),
  offset: z.coerce.number().int().min(0).max(10_000_000).default(0),
  q: z.string().max(100).default(''),
  status: z.string().max(40).default('all'),
});

/**
 * Paged lists for the web: the browser gets 50 rows at a time plus the totals, instead of every record.
 * Rows are searched, sorted and totalled on the server with the same code the web used.
 */
export function registerListRoutes(app: FastifyInstance, authorize: Authorize) {
  // Sales list: newest first, with later receipts folded into each bill's paid amount and status.
  app.get('/api/v1/lists/invoices', async (request, reply) => {
    const parsed = pageSchema.safeParse(request.query ?? {});
    if (!parsed.success) return reply.code(400).send({ error: 'Invalid list options' });
    const { limit, offset, q, status } = parsed.data;
    const businessId = await authorize(request, reply);
    if (!businessId) return;
    const data = await tableData(businessId);
    const balances = invoiceBalances(data.invoices, data.payments);
    const rows = data.invoices.map((invoice) => {
      const balance = balances.get(invoice.id);
      return balance ? { ...invoice, amountPaid: balance.paid, status: balance.status } : invoice;
    });
    const filtered = filterInvoices(rows, q, status);
    const lines = await invoiceItems(businessId, filtered.slice(offset, offset + limit).map((invoice) => invoice.id));
    const page = filtered.slice(offset, offset + limit).map((invoice) => ({ ...invoice, items: lines.get(invoice.id) ?? [] }));
    const original = new Map(data.invoices.map((invoice) => [invoice.id, invoice]));
    reply.header('Cache-Control', 'private, no-store');
    return {
      items: page,
      // As saved, before later receipts were folded in (the edit form starts from these).
      saved: Object.fromEntries(page.map((invoice) => [invoice.id, { amountPaid: original.get(invoice.id)?.amountPaid ?? 0, status: original.get(invoice.id)?.status ?? '' }])),
      total: filtered.length,
      nextOffset: offset + page.length < filtered.length ? offset + page.length : null,
      summary: summarizeInvoices(rows),
    };
  });

  // Settings from the change log, in the same form /sync/pull sends them, without downloading the whole log.
  app.get('/api/v1/lists/settings-log', async (request, reply) => {
    const businessId = await authorize(request, reply);
    if (!businessId) return;
    reply.header('Cache-Control', 'private, no-store');
    return { changes: await logChangesFor(businessId, [...SETTINGS_ENTITIES]) };
  });

  // Purchase bills with their totals worked out here, plus the next PUR number.
  app.get('/api/v1/lists/purchases', async (request, reply) => {
    const businessId = await authorize(request, reply);
    if (!businessId) return;
    const data = await reportData(businessId);
    reply.header('Cache-Control', 'private, no-store');
    return {
      bills: data.purchases.map((bill) => ({ ...bill, totals: purchaseTotals(bill.lines), lineTotals: bill.lines.map((line) => purchaseTotals([line])) })),
      nextNumber: nextPurchaseNumber(data.expenses),
    };
  });

  // Money in and out, with what was paid at billing shown as payments (as the app lists them).
  app.get('/api/v1/lists/payments', async (request, reply) => {
    const businessId = await authorize(request, reply);
    if (!businessId) return;
    const data = await reportData(businessId);
    reply.header('Cache-Control', 'private, no-store');
    return { payments: data.payments };
  });

  // Estimates, orders, challans, purchase orders and notes of one kind, newest first, plus the next number.
  app.get('/api/v1/lists/documents', async (request, reply) => {
    const parsed = z.object({ kind: z.enum(['quotation', 'sales_order', 'challan', 'purchase_order', 'credit_note', 'debit_note']) }).safeParse(request.query ?? {});
    if (!parsed.success) return reply.code(400).send({ error: 'Unknown document type' });
    const businessId = await authorize(request, reply);
    if (!businessId) return;
    const data = await reportData(businessId);
    const docs = data.allDocs.filter((doc) => doc.kind === parsed.data.kind);
    const numbers = docs.map((doc) => doc.number);
    reply.header('Cache-Control', 'private, no-store');
    return {
      docs: docs.map((doc) => ({
        ...doc,
        draftLines: docToDraftLines(doc),
        // For the printed copy: each line's amount (goods value on a challan) and the taxable value.
        lineAmounts: doc.lines.map((line) => (doc.kind === 'challan' ? dartRound(line.price * line.quantity) : line.taxable + line.tax)),
        taxableValue: doc.taxable || doc.subtotal || doc.lines.reduce((sum, line) => sum + line.taxable, 0),
      })),
      numbers,
      nextNumber: nextDocNumber(DOC_CONFIG[parsed.data.kind].prefix, numbers),
      // How many of each type there are, for the tabs.
      counts: Object.fromEntries(Object.keys(DOC_CONFIG).map((kind) => [kind, data.allDocs.filter((doc) => doc.kind === kind).length])),
    };
  });

  // What is still owed on each bill (later receipts folded in).
  app.get('/api/v1/lists/invoice-balances', async (request, reply) => {
    const businessId = await authorize(request, reply);
    if (!businessId) return;
    const data = await tableData(businessId);
    reply.header('Cache-Control', 'private, no-store');
    return { balances: Object.fromEntries(invoiceBalances(data.invoices, data.payments)) };
  });

  // Customers or suppliers (deleted ones left out) with each one's balance.
  const partyType = z.object({ type: z.enum(['customer', 'supplier']) });
  app.get('/api/v1/lists/parties', async (request, reply) => {
    const parsed = partyType.safeParse(request.query ?? {});
    if (!parsed.success) return reply.code(400).send({ error: 'Choose customers or suppliers' });
    const businessId = await authorize(request, reply);
    if (!businessId) return;
    const data = await reportData(businessId);
    const type = parsed.data.type;
    const list = (type === 'customer' ? data.customers : data.suppliers).filter((party) => !party.inactive);
    reply.header('Cache-Control', 'private, no-store');
    return {
      balances: Object.fromEntries(list.map((party) => [party.id, partyStatement({ party, type, ...data, partyUid: refUid(businessId, party) }).closing])),
    };
  });

  // One party's full statement (every entry since the opening balance).
  app.get('/api/v1/lists/party-statement', async (request, reply) => {
    const parsed = partyType.extend({ partyId: z.string().min(1).max(200) }).safeParse(request.query ?? {});
    if (!parsed.success) return reply.code(400).send({ error: 'Choose a party' });
    const businessId = await authorize(request, reply);
    if (!businessId) return;
    const data = await reportData(businessId);
    const type = parsed.data.type;
    const party = (type === 'customer' ? data.customers : data.suppliers).find((item) => item.id === parsed.data.partyId);
    if (!party) return reply.code(404).send({ error: 'Party not found' });
    reply.header('Cache-Control', 'private, no-store');
    return partyStatement({ party, type, ...data, partyUid: refUid(businessId, party) });
  });

  // Every invoice number (for the next-number suggestion and the duplicate check), without the bills.
  app.get('/api/v1/lists/invoice-numbers', async (request, reply) => {
    const businessId = await authorize(request, reply);
    if (!businessId) return;
    const data = await tableData(businessId);
    reply.header('Cache-Control', 'private, no-store');
    return { numbers: data.invoices.map((invoice) => ({ id: invoice.id, number: invoice.number })) };
  });
}
