import type { FastifyInstance, FastifyReply, FastifyRequest } from 'fastify';
import { z } from 'zod';
import { calculateQuote, isSameState, resolveInvoiceStatus } from '../reportlib/billing.js';
import { computeDoc, itemsPayload, type DocKind } from '../reportlib/documents.js';
import { purchaseTotals } from '../reportlib/purchases.js';
import { allocate } from '../reportlib/ledger.js';

type Authorize = (request: FastifyRequest, reply: FastifyReply) => Promise<string | null>;

/**
 * Bill maths for the web's forms. The browser sends what has been typed and shows (and saves) the
 * figures the server returns, so the web never has its own copy of the GST and rounding rules.
 * Money is integer paise in and out. Nothing is stored.
 */
const paise = z.number().int().min(0).max(1e13);
const qty = z.number().positive().max(1e9);
const rate = z.number().min(0).max(100);
const state = z.string().max(80).nullable().optional();
const MAX_LINES = 500;

const invoiceSchema = z.object({
  op: z.literal('invoice'),
  lines: z.array(z.object({ quantity: qty, price: paise, discountPercent: rate.default(0), gstRate: rate.default(0), taxIncluded: z.boolean().default(false) })).min(1).max(MAX_LINES),
  invoiceDiscount: z.object({ type: z.enum(['', 'percent', 'flat']), value: z.number().min(0).max(1e13) }).default({ type: '', value: 0 }),
  gstEnabled: z.boolean().default(true),
  businessTaxRegistered: z.boolean().default(true),
  businessState: state,
  customerState: state,
  intraStateOverride: z.boolean().nullable().optional(),
  amountPaid: paise.default(0),
});

const DOC_KINDS = ['quotation', 'sales_order', 'challan', 'purchase_order', 'credit_note', 'debit_note'] as const;
const documentSchema = z.object({
  op: z.literal('document'),
  kind: z.enum(DOC_KINDS),
  gst: z.boolean(),
  businessState: state,
  partyState: state,
  lines: z.array(z.object({
    productUid: z.string().max(200).nullable(), name: z.string().max(500), hsn: z.string().max(40).nullable().optional(), unit: z.string().max(40).nullable().optional(),
    quantity: qty, price: paise, gstRate: rate, discountPercent: rate,
  })).max(MAX_LINES),
});

const purchaseSchema = z.object({
  op: z.literal('purchase'),
  lines: z.array(z.object({ quantity: qty, price: paise, gstRate: rate })).max(MAX_LINES),
  amountPaid: paise.default(0),
});

const allocateSchema = z.object({
  op: z.literal('allocate'),
  amount: paise,
  bills: z.array(z.object({ id: z.string().max(200), outstanding: paise })).max(5000),
});

const calcSchema = z.discriminatedUnion('op', [invoiceSchema, documentSchema, purchaseSchema, allocateSchema]);
export type CalcRequest = z.infer<typeof calcSchema>;

/** The figures for one request (exported for tests). */
export function runCalc(input: CalcRequest) {
  switch (input.op) {
    case 'invoice': {
      const { amountPaid, op: _op, ...quoteInput } = input;
      const quote = calculateQuote(quoteInput);
      return { quote, status: resolveInvoiceStatus(quote.total, amountPaid), balance: quote.total - amountPaid, sameState: isSameState(input.businessState, input.customerState) };
    }
    case 'document': {
      const totals = computeDoc(input.lines.map((line) => ({ ...line, hsn: line.hsn ?? null, unit: line.unit ?? null })), { gst: input.gst, businessState: input.businessState, partyState: input.partyState });
      return { totals, items: itemsPayload(input.kind as DocKind, totals.lines) };
    }
    case 'purchase': {
      const totals = purchaseTotals(input.lines);
      return { totals, lines: input.lines.map((line) => purchaseTotals([line]).total), balance: totals.total - input.amountPaid };
    }
    case 'allocate':
      return allocate(input.amount, input.bills);
  }
}

export function registerCalcRoutes(app: FastifyInstance, authorize: Authorize) {
  app.post('/api/v1/calc', async (request, reply) => {
    const parsed = calcSchema.safeParse(request.body ?? {});
    if (!parsed.success) return reply.code(400).send({ error: 'Check the amounts and try again.' });
    // Signed-in businesses only, like every other route that works with bills.
    const businessId = await authorize(request, reply);
    if (!businessId) return;
    reply.header('Cache-Control', 'private, no-store');
    return runCalc(parsed.data);
  });
}
