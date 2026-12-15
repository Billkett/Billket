import type { FastifyInstance, FastifyReply, FastifyRequest } from 'fastify';
import { z } from 'zod';
import { prisma } from './db.js';
import { logRecordsFor, reportData, tableData } from './reportData.js';
import { invalidateEverywhere } from './liveEvents.js';
import { buildDueAlerts } from '../reportlib/dueAlerts.js';
import { homeCustom, homePeriods, homeSnapshot, monthlyInvoiceTotals, payablesSummary, receivablesSummary, snapshotTotals, summarizeDashboard, TIMEFRAMES } from '../reportlib/dashboard.js';
import {
  balanceSheet, billWiseProfit, cashFlow, dayBook, gstr1, gstr2b, gstSummary, hsnSummary, partyStatement,
  profitAndLoss, salesSummary, stockSummary, type Range,
} from '../reportlib/reports.js';
import { buildTallyXml } from '../reportlib/tally.js';
import { cashBankBalances, transfersFromLog } from '../reportlib/banking.js';

export const REPORT_IDS = ['pl', 'balance', 'cashflow', 'sales', 'billprofit', 'daybook', 'party', 'stock', 'gstr1', 'gstr3b', 'gstr2b', 'hsn', 'tally', 'cashbank'] as const;
export type ReportId = typeof REPORT_IDS[number];

const day = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const flag = z.enum(['0', '1']).optional();
const querySchema = z.object({
  from: day.optional(),
  to: day.optional(),
  partyType: z.enum(['customer', 'supplier']).optional(),
  partyId: z.string().max(200).optional(),
  masters: flag, sales: flag, purchases: flag, receipts: flag, payments: flag,
});

type Authorize = (request: FastifyRequest, reply: FastifyReply) => Promise<string | null>;

/** The global uid phones know a record by (mirrors refUid in web/src/lib/sync.ts). */
function refUid(businessId: string, row: { id: string; syncUid?: string | null }) {
  if (row.syncUid) return row.syncUid;
  return row.id.startsWith(`${businessId}_`) ? row.id.slice(businessId.length + 1) : row.id;
}

/**
 * GET /api/v1/reports/:id — reports built on the server, so the browser no longer downloads every
 * bill, payment and change-log entry to add them up. Figures come from the same code the web used.
 */
export function registerReportRoutes(app: FastifyInstance, authorize: Authorize) {
  // Any successful write drops that business's cached report data, so the next read is fresh.
  app.addHook('onResponse', async (request, reply) => {
    if (request.method === 'GET' || request.method === 'HEAD' || request.method === 'OPTIONS' || reply.statusCode >= 400) return;
    // Bill maths for the web's forms stores nothing, so it keeps the cache.
    if (request.url.startsWith('/api/v1/calc')) return;
    const user = (request as unknown as { user?: { businessId?: string } }).user;
    const header = request.headers['x-business-id'];
    for (const id of [user?.businessId, typeof header === 'string' ? header : undefined]) if (id) invalidateEverywhere(id);
  });

  // Reminders bell (every page): bills due or overdue, expiring stock, stock below zero.
  app.get('/api/v1/reports/reminders', async (request, reply) => {
    const parsed = z.object({ today: day, expiry: flag }).safeParse(request.query ?? {});
    if (!parsed.success) return reply.code(400).send({ error: 'Invalid reminder options' });
    const businessId = await authorize(request, reply);
    if (!businessId) return;
    const data = await tableData(businessId);
    const withExpiry = parsed.data.expiry === '1';
    const records = withExpiry ? await logRecordsFor(businessId, ['product', 'products']) : [];
    const items = buildDueAlerts({ businessId, products: withExpiry ? data.products : [], invoices: data.invoices, payments: data.payments, records, today: parsed.data.today });
    const invoiceById = new Map(data.invoices.map((invoice) => [invoice.id, invoice]));
    const customerById = new Map(data.customers.map((customer) => [customer.id, customer]));
    reply.header('Cache-Control', 'private, no-store');
    return {
      items: items.map((item) => {
        const invoice = item.invoiceId ? invoiceById.get(item.invoiceId) : undefined;
        const customer = invoice?.customerId ? customerById.get(invoice.customerId) : undefined;
        return invoice
          ? { ...item, invoice: { number: invoice.number, dueDate: invoice.dueDate ?? null, customerName: invoice.customerName }, customer: customer ? { name: customer.name, whatsapp: customer.whatsapp ?? null, phone: customer.phone ?? null } : null }
          : item;
      }),
      belowZero: data.products.filter((product) => !product.inactive && product.stock < 0).map(({ id, name, stock, unit }) => ({ id, name, stock, unit })),
    };
  });

  // Home dashboard: a few numbers and the latest rows instead of every record.
  app.get('/api/v1/reports/dashboard', async (request, reply) => {
    // Optional custom range for the snapshot (the app's "Custom Range"): up to 10 years, not ending before it starts.
    const range = z.object({ from: day, to: day }).safeParse(request.query ?? {});
    const hasRange = !!(request.query && ((request.query as Record<string, unknown>).from || (request.query as Record<string, unknown>).to));
    if (hasRange && (!range.success || range.data.from > range.data.to || (Date.parse(range.data.to) - Date.parse(range.data.from)) / 86_400_000 > 3660)) {
      return reply.code(400).send({ error: 'Choose a valid date range' });
    }
    const customRange = hasRange && range.success ? range.data : null;
    const businessId = await authorize(request, reply);
    if (!businessId) return;
    // The full data (purchases, credit/debit notes, bill lines) so the figures match the phone app's Home.
    const data = await reportData(businessId);
    const now = new Date();
    const summary = summarizeDashboard(data.invoices, data.products, now);
    const home = { ...data, partyUid: (party: { id: string; syncUid?: string | null }) => refUid(businessId, party) };
    const today = homePeriods('today', now).today;
    reply.header('Cache-Control', 'private, no-store');
    return {
      home: Object.fromEntries(TIMEFRAMES.map(({ value }) => [value, homeSnapshot(home, value, now)])),
      ...(customRange ? { custom: homeCustom(home, customRange.from, customRange.to) } : {}),
      toCollect: receivablesSummary(home, today),
      toPay: payablesSummary(home),
      snapshots: Object.fromEntries(TIMEFRAMES.map(({ value }) => [value, snapshotTotals(data.invoices, data.payments, data.expenses, value, now)])),
      months: monthlyInvoiceTotals(data.invoices, now),
      monthInvoices: summary.monthInvoices.length,
      monthTotal: summary.monthTotal,
      activeProducts: summary.activeProducts.length,
      lowStock: summary.lowStock.length,
      latestInvoices: summary.latestInvoices,
      latestStock: summary.latestStock,
      customers: data.customers.length,
      suppliers: data.suppliers.length,
      at: now.toISOString(),
    };
  });

  app.get('/api/v1/reports/:id', async (request, reply) => {
    const id = (request.params as { id: string }).id as ReportId;
    if (!REPORT_IDS.includes(id)) return reply.code(404).send({ error: 'Unknown report' });
    const parsed = querySchema.safeParse(request.query ?? {});
    if (!parsed.success) return reply.code(400).send({ error: 'Invalid report options' });
    const q = parsed.data;
    const dated = !['balance', 'stock', 'cashbank'].includes(id);
    if (dated && (!q.from || !q.to || q.from > q.to)) return reply.code(400).send({ error: 'Choose a period (from and to dates)' });
    const range: Range = { from: q.from ?? '', to: q.to ?? '' };

    const businessId = await authorize(request, reply);
    if (!businessId) return;
    const data = await reportData(businessId);
    const creditNotes = data.notes.filter((note) => note.kind === 'credit_note');
    reply.header('Cache-Control', 'private, no-store');

    switch (id) {
      case 'pl': return profitAndLoss({ invoices: data.invoices, expenses: data.expenses, payments: data.payments, products: data.products, creditNotes, range });
      case 'balance': return balanceSheet({ invoices: data.invoices, payments: data.payments, expenses: data.expenses, purchases: data.purchases, products: data.products, customers: data.customers, suppliers: data.suppliers, notes: data.notes });
      case 'cashbank': {
        // Cash in hand and every bank account, from the same records the app's ledger uses.
        const [accounts, cheques, records] = await Promise.all([
          prisma.bankAccount.findMany({ where: { businessId } }),
          prisma.cheque.findMany({ where: { businessId } }),
          logRecordsFor(businessId, ['txn_transfer']),
        ]);
        return cashBankBalances({ businessId, accounts, cheques, payments: data.payments, expenses: data.expenses, transfers: transfersFromLog(records) });
      }
      case 'cashflow': return cashFlow({ payments: data.payments, expenses: data.expenses, range });
      case 'sales': return salesSummary(data.invoices, data.payments, range);
      case 'billprofit': return { rows: billWiseProfit(data.invoices, data.products, range) };
      case 'daybook': return { entries: dayBook({ invoices: data.invoices, payments: data.payments, expenses: data.expenses, purchases: data.purchases, docs: data.allDocs, range }) };
      case 'party': {
        const type = q.partyType ?? 'customer';
        const list = (type === 'customer' ? data.customers : data.suppliers).filter((party) => !party.inactive);
        const party = list.find((item) => item.id === q.partyId) ?? list[0];
        const statement = party ? partyStatement({ party, type, invoices: data.invoices, payments: data.payments, purchases: data.purchases, notes: data.notes, partyUid: refUid(businessId, party), range }) : null;
        return { parties: list.map((item) => ({ id: item.id, name: item.name })), party: party ? { id: party.id, name: party.name } : null, statement };
      }
      case 'stock': return stockSummary(data.products);
      case 'gstr1': return gstr1(data.invoices, data.customers, range);
      case 'gstr3b': return gstSummary({ invoices: data.invoices, customers: data.customers, purchases: data.purchases, creditNotes, range });
      case 'gstr2b': {
        const business = await prisma.business.findUnique({ where: { id: businessId }, select: { state: true } });
        return { rows: gstr2b(data.purchases, data.suppliers, business?.state, range) };
      }
      case 'hsn': return { rows: hsnSummary(data.invoices, range) };
      case 'tally': {
        const business = await prisma.business.findUnique({ where: { id: businessId }, select: { name: true } });
        const on = (value?: '0' | '1') => value !== '0';
        return buildTallyXml({ companyName: business?.name ?? 'Billket', customers: data.customers, suppliers: data.suppliers, invoices: data.invoices, purchases: data.purchases, expenses: data.expenses, payments: data.payments, filter: { from: range.from, to: range.to, masters: on(q.masters), sales: on(q.sales), purchases: on(q.purchases), receipts: on(q.receipts), payments: on(q.payments) } });
      }
    }
  });
}
