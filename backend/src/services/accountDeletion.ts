/**
 * Account deletion (owner accounts).
 *
 * What happens, in one database transaction:
 *  - every business the person owns is erased with all of its records
 *    (bills, parties, items, payments, staff sign-ins, phones, sync history…);
 *  - Billket's own record of each plan the person paid for is copied to
 *    RetainedPaymentRecord first (no phone, email or address), because Billket
 *    must keep its own tax and accounting records;
 *  - the person's sign-in account is erased, which ends every session.
 * A PrivacyRequest row records that it happened, keyed by a one-way hash.
 *
 * Staff members do not have their own Billket account: the business that added
 * them controls their record and removes it (see docs/legal).
 */
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { prisma } from './db.js';
import { config } from '../config.js';
import { verifyPassword } from '../lib/crypto.js';
import { TwoFactorService } from './twoFactorService.js';

/** A fresh sign-in counts as proof of identity for this long. */
export const RECENT_SIGN_IN_SECONDS = 15 * 60;

/**
 * How long Billket keeps its own payment records after an account is deleted,
 * counted from the end of the financial year of the payment. 8 years covers the
 * longest of: CGST Act s.36 (72 months from the annual-return due date),
 * Income-tax Rule 6F and Companies Act s.128(5). Needs owner/legal sign-off;
 * override with PAYMENT_RECORD_RETENTION_YEARS.
 */
export const PAYMENT_RECORD_RETENTION_YEARS = Math.max(
  1,
  Number.parseInt(process.env.PAYMENT_RECORD_RETENTION_YEARS ?? '', 10) || 8,
);

/**
 * Every table that holds a businessId. Child rows (bill lines and the like)
 * are erased first. A test checks this list against schema.prisma, so a new
 * table cannot be forgotten.
 */
export const BUSINESS_SCOPED_MODELS = [
  'InvoiceItem', 'QuotationItem', 'SalesOrderItem', 'PurchaseOrderItem', 'DeliveryChallanItem', 'ReturnItem',
  'Invoice', 'Quotation', 'SalesOrder', 'PurchaseOrder', 'DeliveryChallan', 'Return',
  'StockMove', 'SerialNumber', 'Batch',
  'Payment', 'Expense', 'Cheque', 'BankAccount', 'LedgerEntry',
  'SyncQueueItem', 'SubscriptionInvoice', 'SubscriptionOrder', 'UnitConversion', // the invoice first: it points at its order
  'Customer', 'Supplier', 'Product',
  'StaffAccount', 'InvoiceSeries', 'DeviceSyncStatus',
  'AuditLog', 'AdminNote',
] as const;

export type SignInMethod = 'phone' | 'google' | 'password';

export interface DeletionProof {
  otp?: string;
  sessionId?: string;
  googleIdToken?: string;
  password?: string;
}

export class DeletionError extends Error {
  constructor(public code: string, message: string, public status = 400) {
    super(message);
  }
}

export function signInMethodOf(user: { email: string; passwordHash: string }): SignInMethod {
  if (user.email.endsWith('@phone.billapp.in') || user.passwordHash === 'PHONE_OTP_AUTH' || user.passwordHash === 'PLAYSTORE_REVIEWER_AUTH') {
    return 'phone';
  }
  if (user.passwordHash.startsWith('GOOGLE_AUTH')) return 'google';
  return 'password';
}

function phoneOf(user: { email: string }): string | null {
  const match = /^(\d{10})@phone\.billapp\.in$/.exec(user.email);
  if (match) return match[1];
  return user.email === 'playstore.test@billapp.in' ? '9999999999' : null;
}

export function maskPhone(phone: string | null): string | null {
  return phone ? `******${phone.slice(-4)}` : null;
}

export function subjectHash(userId: string): string {
  return crypto.createHmac('sha256', config.jwtSecret).update(`privacy-subject:${userId}`).digest('hex');
}

/** End of the Indian financial year (31 March) that contains [date]. */
function financialYearEnd(date: Date): Date {
  const year = date.getUTCMonth() >= 3 ? date.getUTCFullYear() + 1 : date.getUTCFullYear();
  return new Date(Date.UTC(year, 2, 31, 23, 59, 59));
}

export function retainUntilFor(paidAt: Date): Date {
  const end = financialYearEnd(paidAt);
  end.setUTCFullYear(end.getUTCFullYear() + PAYMENT_RECORD_RETENTION_YEARS);
  return end;
}

/** What deleting this account would remove, for the confirmation screen. */
export async function deletionPreview(userId: string) {
  const user = await prisma.user.findUnique({ where: { id: userId }, include: { businesses: true } });
  if (!user) throw new DeletionError('USER_NOT_FOUND', 'This account no longer exists.', 404);
  const now = Date.now();
  const businesses = await Promise.all(user.businesses.map(async (b) => {
    const [invoices, customers, suppliers, products, staff] = await Promise.all([
      prisma.invoice.count({ where: { businessId: b.id } }),
      prisma.customer.count({ where: { businessId: b.id } }),
      prisma.supplier.count({ where: { businessId: b.id } }),
      prisma.product.count({ where: { businessId: b.id } }),
      prisma.staffAccount.count({ where: { businessId: b.id, isActive: true } }),
    ]);
    const paidUntil = b.subscriptionExpiresAt && new Date(b.subscriptionExpiresAt).getTime() > now
      ? new Date(b.subscriptionExpiresAt).toISOString() : null;
    return {
      id: b.id,
      name: b.name,
      plan: paidUntil ? b.subscriptionTier : 'free',
      paidUntil,
      counts: { invoices, customers, suppliers, products, staff },
    };
  }));
  const method = signInMethodOf(user);
  return {
    signInMethod: method,
    maskedPhone: method === 'phone' ? maskPhone(phoneOf(user)) : null,
    email: method === 'phone' ? null : user.email,
    businesses,
    hasActivePaidPlan: businesses.some((b) => !!b.paidUntil),
    recentSignIn: false,
  };
}

/**
 * Deleting needs a fresh proof that the person is the account holder: a
 * sign-in in the last 15 minutes, or the same check as signing in (OTP for
 * phone accounts, Google for Google accounts, password for password accounts).
 * A long-lived or refreshed session alone is not enough.
 */
export async function verifyDeletionProof(
  user: { id: string; email: string; passwordHash: string },
  tokenPayload: Record<string, unknown>,
  proof: DeletionProof,
  verifyGoogle: (idToken: string) => Promise<{ email: string }>,
): Promise<void> {
  const authAt = typeof tokenPayload.authAt === 'number' ? tokenPayload.authAt : 0;
  const hasProof = !!(proof.otp || proof.googleIdToken || proof.password);
  if (!hasProof && authAt > 0 && Date.now() / 1000 - authAt <= RECENT_SIGN_IN_SECONDS) return;

  const method = signInMethodOf(user);
  if (method === 'phone') {
    const phone = phoneOf(user);
    if (!phone || !proof.otp) throw new DeletionError('REAUTH_REQUIRED', 'Confirm it is you: enter the code we send to your phone.', 401);
    const result = await TwoFactorService.getInstance().verifyOtp(phone, proof.otp.trim(), proof.sessionId);
    if (!result.success) throw new DeletionError('INVALID_OTP', 'That code is wrong or has expired. Request a new code.', 401);
    return;
  }
  if (method === 'google') {
    if (!proof.googleIdToken) throw new DeletionError('REAUTH_REQUIRED', 'Confirm it is you: sign in with Google again.', 401);
    let verified: { email: string };
    try {
      verified = await verifyGoogle(proof.googleIdToken);
    } catch {
      throw new DeletionError('INVALID_GOOGLE_TOKEN', 'Google sign-in could not be confirmed. Try again.', 401);
    }
    if (verified.email.toLowerCase() !== user.email.toLowerCase()) {
      throw new DeletionError('WRONG_ACCOUNT', 'That Google account is not the one signed in to Billket.', 401);
    }
    return;
  }
  if (!proof.password) throw new DeletionError('REAUTH_REQUIRED', 'Confirm it is you: enter your password.', 401);
  if (!(await verifyPassword(proof.password, user.passwordHash))) {
    throw new DeletionError('INVALID_PASSWORD', 'That password is wrong.', 401);
  }
}

function delegate(tx: any, model: string) {
  return tx[model.charAt(0).toLowerCase() + model.slice(1)];
}

function whereFor(model: string, businessIds: string[]) {
  const scoped = { businessId: { in: businessIds } };
  switch (model) {
    case 'InvoiceItem': return { invoice: scoped };
    case 'QuotationItem': return { quotation: scoped };
    case 'SalesOrderItem': return { order: scoped };
    case 'PurchaseOrderItem': return { order: scoped };
    case 'DeliveryChallanItem': return { challan: scoped };
    case 'ReturnItem': return { return: scoped };
    default: return scoped;
  }
}

/**
 * Erases the account and everything it owns. Safe to call again for the same
 * id: a second call finds no account and reports alreadyDeleted.
 */
export async function deleteAccount(userId: string, options: { channel?: string } = {}) {
  const channel = options.channel === 'web' ? 'web' : 'app';
  const hash = subjectHash(userId);
  const user = await prisma.user.findUnique({ where: { id: userId }, include: { businesses: true } });
  if (!user) return { alreadyDeleted: true, businessCount: 0, retainedPaymentCount: 0 };

  const businessIds = user.businesses.map((b) => b.id);
  let retainedPaymentCount = 0;
  try {
    await prisma.$transaction(async (tx: any) => {
      if (businessIds.length > 0) {
        // Billket's own payment records survive the deletion, stripped to what tax law needs.
        const paid = await tx.subscriptionOrder.findMany({
          where: { businessId: { in: businessIds }, OR: [{ status: 'paid' }, { paidAt: { not: null } }] },
        });
        const byId = new Map(user.businesses.map((b) => [b.id, b]));
        for (const order of paid) {
          const biz = byId.get(order.businessId);
          const gstin = biz?.gstin?.trim() || null;
          const record = {
            paymentId: order.paymentId,
            tier: order.tier,
            amount: order.amount,
            currency: order.currency,
            orderedAt: order.createdAt,
            paidAt: order.paidAt,
            buyerGstin: gstin,
            buyerName: gstin ? biz?.name ?? null : null,
            buyerState: biz?.state ?? null,
            retainUntil: retainUntilFor(order.paidAt ?? order.createdAt),
          };
          await tx.retainedPaymentRecord.upsert({
            where: { orderId: order.orderId },
            create: { orderId: order.orderId, ...record },
            update: record,
          });
        }
        retainedPaymentCount = paid.length;

        for (const model of BUSINESS_SCOPED_MODELS) {
          await delegate(tx, model).deleteMany({ where: whereFor(model, businessIds) });
        }
        await tx.business.deleteMany({ where: { id: { in: businessIds } } });
      }
      await tx.auditLog.deleteMany({ where: { actorId: userId } });
      await tx.user.delete({ where: { id: userId } });
      // A failed earlier attempt for this account is now finished: forget who it was.
      await tx.privacyRequest.updateMany({
        where: { userId, status: 'failed' },
        data: { userId: null, status: 'completed', completedAt: new Date() },
      });
      await tx.privacyRequest.create({
        data: {
          kind: 'account_deletion', channel, status: 'completed', subjectHash: hash,
          businessCount: businessIds.length, retainedPaymentCount, completedAt: new Date(),
        },
      });
    }, { timeout: 120_000 });
  } catch (error: any) {
    // Nothing was deleted (the transaction rolled back). Keep a minimal record
    // so an administrator can see and finish it.
    await prisma.privacyRequest.create({
      data: {
        kind: 'account_deletion', channel, status: 'failed', userId, subjectHash: hash,
        businessCount: businessIds.length,
        errorCode: String(error?.code ?? error?.name ?? 'ERROR').slice(0, 60),
      },
    }).catch(() => undefined);
    throw new DeletionError('DELETION_FAILED', 'Nothing was deleted because of a server problem. Please try again.', 500);
  }

  // Files outside the database: per-business cloud backups.
  const backupsBaseDir = path.resolve(process.cwd(), 'backups', 'tenants');
  for (const id of businessIds) {
    try {
      fs.rmSync(path.join(backupsBaseDir, id), { recursive: true, force: true });
    } catch (err) {
      console.error('[account delete] backup folder not removed:', id, err);
    }
  }
  return { alreadyDeleted: false, businessCount: businessIds.length, retainedPaymentCount };
}

/** Removes retained payment records whose legal retention period has ended. */
export async function purgeExpiredRetainedRecords(now = new Date()) {
  const result = await prisma.retainedPaymentRecord.deleteMany({ where: { retainUntil: { lt: now } } });
  return result.count;
}
