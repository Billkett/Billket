import nodemailer from 'nodemailer';
import { prisma } from './db.js';
import { buildInvoicePdf, gstSplit, planLabel, logoAttachment } from './invoicePdf.js';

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

type InvoiceFacts = { number: string; issuedAt: Date; planName: string; baseInPaise: number; gstInPaise: number; totalInPaise: number; gstRatePercent: number; customerName: string; customerGstin: string | null; paymentId: string | null };

/** The email body: a short thank-you, the key facts, and the tax breakdown. The full invoice is the attached PDF. */
export function invoiceHtml(invoice: InvoiceFacts) {
  const s = seller();
  const date = invoice.issuedAt.toLocaleDateString('en-IN', { day: 'numeric', month: 'long', year: 'numeric', timeZone: 'Asia/Kolkata' });
  const split = gstSplit(invoice.gstInPaise, invoice.gstRatePercent, s.gstin, invoice.customerGstin);
  const line = (name: string, amount: string, strong = false) =>
    `<tr><td style="padding:9px 0;border-bottom:1px solid #eceef6;font-size:14px;color:${strong ? '#1b1f3b' : '#5b6178'};${strong ? 'font-weight:700;' : ''}">${name}</td><td align="right" style="padding:9px 0;border-bottom:1px solid #eceef6;font-size:14px;color:#1b1f3b;${strong ? 'font-weight:700;' : ''}">${amount}</td></tr>`;
  const fact = (k: string, v: string) => `<td style="padding:0 12px 0 0;vertical-align:top"><div style="font-size:11px;letter-spacing:.04em;text-transform:uppercase;color:#7a809a">${k}</div><div style="font-size:14px;font-weight:600;color:#1b1f3b;margin-top:3px">${v}</div></td>`;
  return `<!doctype html><html><body style="margin:0;padding:0;background:#f4f5fb">
<div style="display:none;max-height:0;overflow:hidden;opacity:0">Your Billket invoice ${esc(invoice.number)} for ${rupees(invoice.totalInPaise)} is attached as a PDF.</div>
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#f4f5fb"><tr><td align="center" style="padding:28px 12px">
<table role="presentation" width="600" cellpadding="0" cellspacing="0" style="width:100%;max-width:600px;background:#ffffff;border-radius:12px;overflow:hidden;font-family:Arial,Helvetica,sans-serif;color:#1b1f3b">
<tr><td style="background:#0b3fd9;padding:18px 32px"><table role="presentation" cellpadding="0" cellspacing="0"><tr><td style="vertical-align:middle"><img src="cid:billket-logo" width="40" height="40" alt="" style="display:block;border-radius:9px;border:0"></td><td style="vertical-align:middle;padding-left:12px;color:#ffffff;font-size:22px;font-weight:700;letter-spacing:.01em">Billket</td></tr></table></td></tr>
<tr><td style="padding:30px 32px 8px">
<h1 style="margin:0 0 10px;font-size:22px;line-height:1.3;color:#1b1f3b">Thank you, your payment is confirmed</h1>
<p style="margin:0;font-size:15px;line-height:1.6;color:#5b6178">Hi ${esc(invoice.customerName)}, your <b style="color:#1b1f3b">Billket ${esc(planLabel(invoice.planName))}</b> plan is active. Your tax invoice is attached to this email as a PDF.</p>
</td></tr>
<tr><td style="padding:20px 32px 4px"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#f4f5fb;border-radius:10px"><tr><td style="padding:18px 20px">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr>${fact('Invoice', esc(invoice.number))}${fact('Date', date)}${fact('Amount paid', rupees(invoice.totalInPaise))}</tr></table>
</td></tr></table></td></tr>
<tr><td style="padding:16px 32px 6px"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-top:1px solid #eceef6">
${line(`Billket ${esc(planLabel(invoice.planName))} plan (1 year)`, rupees(invoice.baseInPaise))}
${split.map((part) => line(part.label, rupees(part.paise))).join('')}
${line('Total paid', rupees(invoice.totalInPaise), true)}
</table>${invoice.customerGstin ? `<p style="margin:12px 0 0;font-size:12px;color:#7a809a">Billed to GSTIN ${esc(invoice.customerGstin)}</p>` : ''}${invoice.paymentId ? `<p style="margin:6px 0 0;font-size:12px;color:#7a809a">Payment reference: ${esc(invoice.paymentId)}</p>` : ''}</td></tr>
<tr><td style="padding:22px 32px 30px"><p style="margin:0;font-size:13px;line-height:1.6;color:#5b6178">Keep the attached PDF for your records or your accountant. If anything looks wrong, write to <a href="mailto:${esc(s.email)}" style="color:#0b3fd9;text-decoration:none">${esc(s.email)}</a> and we will fix it.</p></td></tr>
<tr><td style="background:#f9f9fd;padding:18px 32px;font-size:12px;line-height:1.6;color:#7a809a;border-top:1px solid #eceef6"><b style="color:#5b6178">${esc(s.name)}</b>${s.gstin ? ` · GSTIN ${esc(s.gstin)}` : ''}${s.address ? `<br>${esc(s.address)}` : ''}<br>Tax invoice ${esc(invoice.number)}</td></tr>
</table></td></tr></table></body></html>`;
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
    // The PDF is a bonus: if it cannot be made, the email still goes out with the full details in its body.
    const attachments: { filename: string; content: Buffer; contentType: string }[] = [];
    try {
      const business = await prisma.business.findUnique({ where: { id: invoice.businessId }, select: { address: true, city: true, state: true, pinCode: true } });
      const pdf = await buildInvoicePdf(invoice, seller(), business ?? {});
      attachments.push({ filename: `Billket-Invoice-${invoice.number.replace(/\//g, '-')}.pdf`, content: pdf, contentType: 'application/pdf' });
    } catch (error) {
      console.warn('[Invoice] PDF could not be made for', invoice.number, (error as Error)?.message);
    }
    await smtp.sendMail({
      from: process.env.SMTP_FROM || `Billket <${seller().email}>`,
      to: invoice.customerEmail,
      subject: `Your Billket invoice ${invoice.number}`,
      html: invoiceHtml(invoice),
      attachments: [...attachments, ...logoAttachment()],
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
