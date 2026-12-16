import nodemailer from 'nodemailer';
import { prisma } from './db.js';

/**
 * Subscription invoices: one record per paid order (purchase or renewal), emailed to the owner.
 * Created AFTER the payment commits, so a problem here can never undo or block a paid plan.
 * Safe to call again: it finds the invoice already made for the order.
 */

const GST_PATTERN = /^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$/;
export const normalizeGstin = (raw?: string | null): string | null => {
  const value = String(raw ?? '').trim().toUpperCase();
  return value ? value : null;
};
export const isValidGstin = (value: string) => GST_PATTERN.test(value);
export const cleanReferrer = (raw?: string | null): string | null => {
  const value = String(raw ?? '').replace(/\s+/g, ' ').trim().slice(0, 80);
  return value || null;
};

const seller = () => ({
  name: process.env.INVOICE_SELLER_NAME || 'Billket',
  gstin: process.env.INVOICE_SELLER_GSTIN || '',
  address: process.env.INVOICE_SELLER_ADDRESS || '',
  email: process.env.INVOICE_SUPPORT_EMAIL || 'support@billket.com',
});

/** Indian financial year label, e.g. 2026-27 for dates from 1 Apr 2026 to 31 Mar 2027. */
export function financialYear(date: Date): string {
  const year = date.getUTCFullYear(), month = date.getUTCMonth() + 1
  const start = month >= 4 ? year : year - 1;
  return `${start}-${String((start + 1) % 100).padStart(2, '0')}`;
}

async function nextNumber(issuedAt: Date): Promise<string> {
  const prefix = `BLK/${financialYear(issuedAt)}/`;
  const last = await prisma.subscriptionInvoice.findFirst({
    where: { number: { startsWith: prefix } }, orderBy: { number: 'desc' }, select: { number: true },
  });
  const serial = last ? Number(last.number.slice(prefix.length)) + 1 : 1;
  return `${prefix}${String(serial).padStart(5, '0')}`;
}

type PlanFacts = { planName?: string; baseInPaise?: number; gstInPaise?: number; gstRatePercent?: number };

export async function issueInvoiceForOrder(orderId: string) {
  const order = await prisma.subscriptionOrder.findUnique({ where: { orderId }, include: { business: true, invoice: true } });
  if (!order || order.status !== 'paid') return null;
  if (order.invoice) return order.invoice;

  let facts: PlanFacts = {};
  try { facts = JSON.parse(order.notes ?? '{}'); } catch { /* old orders have no notes */ }
  const rate = facts.gstRatePercent ?? 18;
  const total = order.amount;
  const base = facts.baseInPaise ?? Math.round(total / (1 + rate / 100));
  const gst = facts.gstInPaise ?? total - base;
  const owner = order.business.ownerId
    ? await prisma.user.findUnique({ where: { id: order.business.ownerId }, select: { email: true, name: true } })
    : null;
  const realEmail = owner?.email && !/@phone\.billapp\.in$/i.test(owner.email) ? owner.email : null;

  for (let attempt = 0; attempt < 5; attempt++) {
    const issuedAt = order.paidAt ?? new Date();
    try {
      const invoice = await prisma.subscriptionInvoice.create({
        data: {
          number: await nextNumber(issuedAt), orderId: order.id, businessId: order.businessId, paymentId: order.paymentId,
          tier: order.tier, planName: facts.planName ?? order.tier, baseInPaise: base, gstInPaise: gst, totalInPaise: total,
          gstRatePercent: rate, customerName: order.business.name, customerEmail: realEmail,
          customerGstin: order.customerGstin ?? null, issuedAt,
          emailStatus: realEmail ? 'pending' : 'no_email',
        },
      });
      return invoice;
    } catch (error: any) {
      if (error?.code === 'P2002') {
        const again = await prisma.subscriptionInvoice.findUnique({ where: { orderId: order.id } });
        if (again) return again; // another request made it first
        continue; // the number was taken a moment ago: take the next one
      }
      throw error;
    }
  }
  return null;
}

const rupees = (paise: number) => `₹${(paise / 100).toLocaleString('en-IN', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
const esc = (value: string) => value.replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]!));

export function invoiceHtml(invoice: { number: string; issuedAt: Date; planName: string; baseInPaise: number; gstInPaise: number; totalInPaise: number; gstRatePercent: number; customerName: string; customerGstin: string | null; paymentId: string | null }) {
  const s = seller();
  const row = (label: string, value: string, bold = false) => `<tr><td style="padding:6px 0;color:#5b6178">${label}</td><td style="padding:6px 0;text-align:right;${bold ? 'font-weight:700;color:#1b1f3b' : ''}">${value}</td></tr>`;
  return `<div style="font-family:Arial,sans-serif;max-width:560px;margin:auto;color:#1b1f3b">
<h2 style="margin:0 0 4px;color:#3730a3">Tax invoice ${esc(invoice.number)}</h2>
<p style="margin:0 0 16px;color:#5b6178">${invoice.issuedAt.toISOString().slice(0, 10)}</p>
<p style="margin:0 0 2px"><b>${esc(s.name)}</b>${s.gstin ? ` · GSTIN ${esc(s.gstin)}` : ''}</p>
${s.address ? `<p style="margin:0 0 16px;color:#5b6178">${esc(s.address)}</p>` : '<p style="margin:0 0 16px"></p>'}
<p style="margin:0 0 2px">Billed to: <b>${esc(invoice.customerName)}</b></p>
${invoice.customerGstin ? `<p style="margin:0 0 16px">GSTIN ${esc(invoice.customerGstin)}</p>` : '<p style="margin:0 0 16px"></p>'}
<table style="width:100%;border-collapse:collapse;border-top:1px solid #e3e5f0;border-bottom:1px solid #e3e5f0">
${row(`Billket ${esc(invoice.planName)} plan (1 year)`, rupees(invoice.baseInPaise))}
${row(`GST ${invoice.gstRatePercent}%`, rupees(invoice.gstInPaise))}
${row('Total paid', rupees(invoice.totalInPaise), true)}
</table>
${invoice.paymentId ? `<p style="color:#5b6178;font-size:12px">Payment reference: ${esc(invoice.paymentId)}</p>` : ''}
<p style="color:#5b6178;font-size:12px">Questions? Write to ${esc(s.email)}.</p></div>`;
}

let transport: nodemailer.Transporter | null | undefined;
const mailer = () => {
  if (transport !== undefined) return transport;
  const url = process.env.SMTP_URL?.trim();
  transport = url ? nodemailer.createTransport(url) : null;
  return transport;
};
export const resetMailerForTests = () => { transport = undefined; };

/** Email the invoice. Records the outcome on the invoice; never throws. */
export async function emailInvoice(invoiceId: string): Promise<'sent' | 'failed' | 'not_configured' | 'no_email'> {
  const invoice = await prisma.subscriptionInvoice.findUnique({ where: { id: invoiceId } });
  if (!invoice) return 'failed';
  const record = (emailStatus: string, emailError: string | null = null) => prisma.subscriptionInvoice.update({
    where: { id: invoiceId }, data: { emailStatus, emailError, ...(emailStatus === 'sent' ? { emailedAt: new Date() } : {}) },
  });
  if (!invoice.customerEmail) { await record('no_email'); return 'no_email'; }
  const smtp = mailer();
  if (!smtp) { await record('not_configured'); return 'not_configured'; }
  try {
    await smtp.sendMail({
      from: process.env.SMTP_FROM || `Billket <${seller().email}>`,
      to: invoice.customerEmail,
      subject: `Billket invoice ${invoice.number}`,
      html: invoiceHtml(invoice),
    });
    await record('sent');
    return 'sent';
  } catch (error: any) {
    await record('failed', String(error?.message ?? error).slice(0, 300));
    return 'failed';
  }
}

/** After a payment commits: make the invoice, then email it. Used fire-and-forget. */
export async function invoiceAndEmail(orderId: string) {
  try {
    const invoice = await issueInvoiceForOrder(orderId);
    if (invoice && invoice.emailStatus === 'pending') await emailInvoice(invoice.id);
  } catch (error) {
    console.warn('[Invoice] could not issue or email the invoice for', orderId, (error as Error)?.message);
  }
}

/** Paid orders with no invoice (a crash between payment and invoice): make them now. */
export async function issueMissingInvoices(limit = 50) {
  const orders = await prisma.subscriptionOrder.findMany({ where: { status: 'paid', invoice: null }, select: { orderId: true }, take: limit });
  for (const order of orders) await invoiceAndEmail(order.orderId);
  return orders.length;
}
