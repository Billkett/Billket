import type { FastifyInstance, FastifyReply, FastifyRequest } from 'fastify';
import { z } from 'zod';
import { prisma } from './db.js';
import { formatInvoiceNumber } from '../reportlib/billing.js';

/**
 * Bill numbers are handed out by the server, one business-wide series
 * (INV-0001, INV-0002, ...) shared by every phone and the web.
 *
 * Each number comes from one atomic step on the business row
 * (invoiceSequence = invoiceSequence + 1), so two devices asking at the same
 * moment always get different numbers. Before this, each phone and the web
 * picked "the next number" from what they had last downloaded, two of them
 * could pick the same one, and the server then renamed the later bill
 * INV-0012-2. That renaming stays in sync.ts only as a last-resort safety net.
 */

type Authorize = (request: FastifyRequest, reply: FastifyReply) => Promise<string | null>;

export function cleanPrefix(prefix: string | null | undefined): string {
  const clean = (prefix ?? '').trim().toUpperCase();
  return clean || 'INV';
}

const escapeRegExp = (value: string) => value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

/** Highest number already used in the plain series (PREFIX-0042 -> 42). */
async function highestUsedSequence(db: any, businessId: string, prefix: string): Promise<number> {
  const own = new RegExp(`^${escapeRegExp(prefix)}-?(\\d+)$`, 'i');
  const rows: { number: string }[] = await db.invoice.findMany({
    where: { businessId, number: { startsWith: prefix } },
    select: { number: true },
  });
  let highest = 0;
  for (const row of rows) {
    const match = own.exec((row.number ?? '').trim());
    const seq = match ? Number(match[1]) : NaN;
    if (Number.isFinite(seq) && seq > highest) highest = seq;
  }
  return highest;
}

async function isTaken(db: any, businessId: string, number: string): Promise<boolean> {
  const row = await db.invoice.findFirst({ where: { businessId, number }, select: { id: true } });
  return !!row;
}

/** Reserves and returns the next free bill number. Safe when many devices ask at once. */
export async function allocateInvoiceNumber(
  businessId: string,
  requestedPrefix?: string | null,
  db: any = prisma,
): Promise<{ number: string; sequence: number }> {
  const business = await db.business.findUnique({ where: { id: businessId }, select: { invoicePrefix: true } });
  if (!business) throw new Error('BUSINESS_NOT_FOUND');
  const prefix = cleanPrefix(requestedPrefix ?? business.invoicePrefix);
  let caughtUp = false;
  for (let attempt = 0; attempt < 25; attempt++) {
    const row = await db.business.update({
      where: { id: businessId },
      data: { invoiceSequence: { increment: 1 } },
      select: { invoiceSequence: true },
    });
    const number = formatInvoiceNumber(prefix, row.invoiceSequence);
    if (!(await isTaken(db, businessId, number))) return { number, sequence: row.invoiceSequence };
    if (!caughtUp) {
      // The counter is behind the bills that exist (bills made before the
      // server handed out numbers). Move it past them once, never backwards.
      caughtUp = true;
      const highest = await highestUsedSequence(db, businessId, prefix);
      await db.business.updateMany({
        where: { id: businessId, invoiceSequence: { lt: highest } },
        data: { invoiceSequence: highest },
      });
    }
  }
  throw new Error('INVOICE_NUMBER_UNAVAILABLE');
}

/** The number the next bill will most likely get (nothing is reserved). */
export async function peekInvoiceNumber(businessId: string, requestedPrefix?: string | null, db: any = prisma): Promise<string> {
  const business = await db.business.findUnique({
    where: { id: businessId },
    select: { invoicePrefix: true, invoiceSequence: true },
  });
  if (!business) throw new Error('BUSINESS_NOT_FOUND');
  const prefix = cleanPrefix(requestedPrefix ?? business.invoicePrefix);
  let seq = Number(business.invoiceSequence ?? 0) + 1;
  let number = formatInvoiceNumber(prefix, seq);
  if (await isTaken(db, businessId, number)) {
    seq = Math.max(seq, (await highestUsedSequence(db, businessId, prefix)) + 1);
    number = formatInvoiceNumber(prefix, seq);
    for (let i = 0; i < 25 && (await isTaken(db, businessId, number)); i++) number = formatInvoiceNumber(prefix, ++seq);
  }
  return number;
}

const prefixSchema = z.object({ prefix: z.string().trim().max(20).optional().nullable() });
const checkSchema = z.object({ number: z.string().trim().min(1).max(40), excludeUid: z.string().max(80).optional() });

export function registerInvoiceNumberRoutes(app: FastifyInstance, authorize: Authorize) {
  // Reserve the next number. Called when a new bill is saved.
  app.post('/api/v1/invoice-numbers/next', async (request, reply) => {
    const parsed = prefixSchema.safeParse(request.body ?? {});
    if (!parsed.success) return reply.code(400).send({ error: 'Invalid prefix' });
    const businessId = await authorize(request, reply);
    if (!businessId) return;
    return allocateInvoiceNumber(businessId, parsed.data.prefix);
  });

  // Preview of the next number, shown while a bill is being made.
  app.get('/api/v1/invoice-numbers/peek', async (request, reply) => {
    const parsed = prefixSchema.safeParse(request.query ?? {});
    if (!parsed.success) return reply.code(400).send({ error: 'Invalid prefix' });
    const businessId = await authorize(request, reply);
    if (!businessId) return;
    return { number: await peekInvoiceNumber(businessId, parsed.data.prefix) };
  });

  // Is a number someone typed by hand still free on every device?
  app.get('/api/v1/invoice-numbers/check', async (request, reply) => {
    const parsed = checkSchema.safeParse(request.query ?? {});
    if (!parsed.success) return reply.code(400).send({ error: 'Invalid number' });
    const businessId = await authorize(request, reply);
    if (!businessId) return;
    const owner = await prisma.invoice.findFirst({
      where: { businessId, number: parsed.data.number },
      select: { id: true, syncUid: true },
    });
    const sameBill = !!owner && !!parsed.data.excludeUid &&
      (owner.syncUid === parsed.data.excludeUid || owner.id === parsed.data.excludeUid || owner.id === `${businessId}_${parsed.data.excludeUid}`);
    return { available: !owner || sameBill };
  });
}
