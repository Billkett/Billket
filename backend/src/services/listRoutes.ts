import type { FastifyInstance, FastifyReply, FastifyRequest } from 'fastify';
import { z } from 'zod';
import { invoiceItems, logChangesFor, tableData } from './reportData.js';

/**
 * Settings records that live only in the change log and that every page may need (app lock PIN hash,
 * bill design, business profile). Kept to this list on purpose: staff records carry PINs and are not served here.
 */
export const SETTINGS_ENTITIES = ['txn_app_lock', 'txn_invoice_settings', 'business', 'businesses'] as const;
import { invoiceBalances } from '../reportlib/ledger.js';
import { filterInvoices, summarizeInvoices } from '../reportlib/invoiceView.js';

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

  // Every invoice number (for the next-number suggestion and the duplicate check), without the bills.
  app.get('/api/v1/lists/invoice-numbers', async (request, reply) => {
    const businessId = await authorize(request, reply);
    if (!businessId) return;
    const data = await tableData(businessId);
    reply.header('Cache-Control', 'private, no-store');
    return { numbers: data.invoices.map((invoice) => ({ id: invoice.id, number: invoice.number })) };
  });
}
