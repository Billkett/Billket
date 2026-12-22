import { registerMonitoring, flushMonitoring } from './monitoring.js';
import { registerReportRoutes } from './services/reportRoutes.js';
import { registerListRoutes } from './services/listRoutes.js';
import { registerCalcRoutes } from './services/calcRoutes.js';
import { registerInvoiceNumberRoutes } from './services/invoiceNumbers.js';
import Fastify from 'fastify';
import rawBodyPlugin from 'fastify-raw-body';
import fastifyCors from '@fastify/cors';
import { publish as publishLive, subscribe as subscribeLive, setLiveRelay } from './services/liveEvents.js';
import { PgLiveRelay, pgUrl } from './services/liveRelayPg.js';
import fastifyStatic from '@fastify/static';
import fs from 'fs';
import path from 'path';
import { randomUUID } from 'node:crypto';
import { z } from 'zod';
import { config } from './config.js';
import { deleteAccount, deletionPreview, DeletionError, RECENT_SIGN_IN_SECONDS, signInMethodOf, verifyDeletionProof, purgeExpiredRetainedRecords } from './services/accountDeletion.js';
import { TERMS_VERSION, legalStatusFor } from './services/legal.js';
import { signAccessToken, verifyAccessToken, verifyExpiredToken } from './lib/jwt.js';
import { hashPassword, verifyPassword } from './lib/crypto.js';
import { planAllowsCloud, registerUser, loginUser, googleAuth, phoneAuth, verifyGoogleIdToken, allowsManyPhones } from './services/auth.js';
import { calculateInvoiceTotals } from './services/ledger.js';
import { enqueueSync, syncOperationStatus, pullSyncChanges, findStaffForLogin, staffPhoneKey, backfillStaffAccounts } from './services/sync.js';
import { assignInvoiceSeries } from './services/invoiceSeries.js';
import { listDevices, recordDeviceReport } from './services/deviceStatus.js';
import { prisma } from './services/db.js';
import {
  getAdminOverview,
  listAdminBusinesses,
  getAdminBusinessDetail,
  updateBusinessSubscription,
  listAdminUsers,
  updateUserRole,
  createDatabaseBackup,
  listDatabaseBackups,
  getSystemHealthTelemetry,
  getSyncQueueInspector,
  retrySyncQueueItem,
  getAuditLogs,
  bootstrapAdminUser,
} from './services/admin.js';
import {
  accountKey,
  accountLoginLimiter,
  adminLoginLimiter,
  clientIp,
  isLockExempt,
  LoginRateLimiter,
  otpSendLimiter,
  otpVerifyLimiter,
  registerLimiter,
  userLoginLimiter,
} from './lib/rate_limiter.js';
import { RequestRateLimiter, ipRequestLimiter, userRequestLimiter, isAllowedOrigin, accountRequestLimiter } from './lib/request_limiter.js';
import { loggerOptions } from './lib/logger.js';
import { normalizeAdminPrefix, rewriteAdminUrl, parseAllowedIps } from './lib/adminPath.js';
import { subscriberStats, listSubscribers, exportSubscribersXlsx } from './services/adminReports.js';
import { emailInvoice, issueMissingInvoices } from './services/subscriptionInvoice.js';
import { dashboardInsights, listPayments, listRenewals, referralReport, shopProfile, addNote } from './services/adminInsights.js';
import { buildXlsx } from './lib/xlsx.js';
import { clearPlanCache } from './lib/plan_cache.js';
import { encryptField, decryptField, isEncrypted, loadFieldKey, fieldKeyStatus, stripSecretFields, FieldKeyUnavailableError } from './lib/field_crypto.js';

function tooManyRequests(reply: any, seconds?: number) {
  const wait = seconds ?? 900;
  reply.header('Retry-After', String(wait));
  return reply.code(429).send({
    error: `Too many attempts. Please try again in ${Math.ceil(wait / 60)} minute(s).`,
  });
}
import {
  uploadTenantBackup,
  listTenantBackups,
  getTenantBackup,
  deleteTenantBackup,
  TenantBackupError,
  MAX_BACKUP_BASE64_LENGTH,
  MAX_BACKUP_UPLOAD_BODY_BYTES,
} from './services/backup.js';
import {
  SUBSCRIPTION_PLANS,
  createSubscriptionOrder,
  verifySubscriptionPayment,
  handleRazorpayWebhook,
  getBusinessSubscriptionStatus,
  assertBusinessQuotaAvailable,
  assertBusinessCreationQuotaAvailable,
  SubscriptionQuotaExceededError,
  calculateUpgradeQuote,
  reconcilePendingSubscriptionOrders,
  SUBSCRIPTION_GST_RATE_PERCENT,
  subscriptionGstInPaise,
} from './services/subscriptionService.js';
import { sandboxService } from './services/sandboxService.js';
import { buildEInvoiceInput, fillEWayBillInput, missingMessage } from './services/complianceRecords.js';
import { TwoFactorService } from './services/twoFactorService.js';
import { seedPlayStoreTestAccount } from './services/playstore_seed.js';
import { hiddenPartyUids } from './services/reportData.js';
import { refUid } from './reportlib/ids.js';

const ADMIN_PREFIX = normalizeAdminPrefix(process.env.ADMIN_API_PREFIX);
const ADMIN_ALLOWED_IPS = parseAllowedIps(process.env.ADMIN_ALLOWED_IPS);
export const app = Fastify({
  // Structured JSON logs with secrets hidden (see lib/logger.ts).
  logger: loggerOptions(config.nodeEnv),
  trustProxy: true,
  disableRequestLogging: false,
  // The hidden admin address (lib/adminPath.ts): the router only ever sees /api/v1/admin/...
  rewriteUrl: (req) => {
    const out = rewriteAdminUrl(req.url ?? '', ADMIN_PREFIX);
    if (out.viaHidden) (req as any).viaHiddenAdmin = true;
    return out.url;
  },
});
registerMonitoring(app);

// Secret fields (portal password/token, password and PIN hashes) are removed
// from every API response, whatever route returns a database row.
app.addHook('preSerialization', async (_request, _reply, payload) => stripSecretFields(payload));

// CORS: only Billket's own web pages may call the API from a browser.
// The Android app sends no Origin header and is not affected.
await app.register(fastifyCors, {
  origin: (origin, cb) => cb(null, isAllowedOrigin(origin)),
  credentials: true,
  // The admin panel changes plans and roles with PATCH; the browser's pre-flight must allow it (still only for the sites listed in CORS_ORIGINS).
  methods: ['GET', 'HEAD', 'POST', 'PUT', 'PATCH', 'DELETE'],
});

function withoutSecrets<T extends Record<string, unknown>>(business: T | null | undefined) {
  if (!business) return null;
  const { nicPassword, nicSessionToken, nicTokenExpiresAt, ewbPassword, ewbSessionToken, ewbTokenExpiresAt, ...safe } = business as T & {
    nicPassword?: unknown; nicSessionToken?: unknown; nicTokenExpiresAt?: unknown;
    ewbPassword?: unknown; ewbSessionToken?: unknown; ewbTokenExpiresAt?: unknown;
  };
  return { ...safe, nicConfigured: Boolean(nicPassword), ewbConfigured: Boolean(ewbPassword) };
}

// General request limits: per IP and per signed-in user, per minute.
// The owner's superuser number (999999999) is never limited.
const superuserIds = new Set<string>();
void (async () => {
  try {
    const rows = await prisma.user.findMany({
      where: { email: { in: ['999999999@phone.billapp.in'] } },
      select: { id: true },
    });
    for (const r of rows) superuserIds.add(String(r.id));
  } catch (e) {
    app.log.warn({ err: e }, 'rate limit: superuser lookup failed');
  }
})();

// Load shedding for sync: when too many sync requests are already in progress,
// answer at once with 503 + Retry-After instead of letting them queue for
// many seconds and time out. The app waits and syncs later; nothing is lost.
const MAX_SYNC_IN_FLIGHT = Number(process.env.MAX_SYNC_IN_FLIGHT) > 0 ? Number(process.env.MAX_SYNC_IN_FLIGHT) : 48;
let syncInFlight = 0;
function releaseSyncSlot(request: any): void {
  if (request._countedSync) {
    request._countedSync = false; // exactly once, whichever hook runs
    syncInFlight = Math.max(0, syncInFlight - 1);
  }
}
app.addHook('onResponse', async (request) => releaseSyncSlot(request));
app.addHook('onRequestAbort', async (request) => releaseSyncSlot(request));

// Admin address: optional IP allow-list and its own, tighter request limit (on top of the sign-in limits).
const adminRequestLimiter = new RequestRateLimiter(process.env.NODE_ENV === 'test' ? 100000 : 120);
app.addHook('onRequest', async (request, reply) => {
  const url = request.url.split('?')[0];
  if (!url.startsWith('/api/v1/admin')) return;
  if (ADMIN_PREFIX && !(request.raw as any).viaHiddenAdmin) return reply.code(404).send({ error: 'Not found' });
  const ip = clientIp(request as any);
  if (ADMIN_ALLOWED_IPS.size && !ADMIN_ALLOWED_IPS.has(ip)) {
    request.log.warn({ event: 'admin_ip_refused', ip }, 'admin request from an address not on the allow-list');
    return reply.code(404).send({ error: 'Not found' });
  }
  const wait = adminRequestLimiter.hit(ip);
  if (wait > 0) { reply.header('Retry-After', String(wait)); return reply.code(429).send({ error: `Too many requests. Please wait ${wait} seconds.`, retryAfter: wait }); }
});

app.addHook('onRequest', async (request, reply) => {
  const url = request.url.split('?')[0];
  if (request.method === 'OPTIONS' || url === '/health' || url === '/health/ready') return;
  if (url.startsWith('/api/v1/sync/')) {
    if (syncInFlight >= MAX_SYNC_IN_FLIGHT) {
      const wait = 15 + Math.floor(Math.random() * 30); // spread the retries
      request.log.warn({ event: 'sync_shed', inFlight: syncInFlight }, 'server busy: sync deferred');
      reply.header('Retry-After', String(wait));
      return reply.code(503).send({ error: `Server busy. Your data is safe on the phone and will sync in ${wait} seconds.`, retryAfter: wait });
    }
    syncInFlight++;
    (request as any)._countedSync = true;
  }

  let userKey: string | null = null;
  let sessionKey: string | null = null;
  const auth = request.headers.authorization;
  if (auth?.startsWith('Bearer ')) {
    try {
      const claims = verifyAccessToken(auth.slice(7));
      const sub = String(claims.sub ?? '');
      if (sub) {
        userKey = sub;
        // Each sign-in (each phone) has its own session id (older tokens: the time it was issued).
        sessionKey = `${sub}:${String(claims.sid ?? claims.iat ?? '')}`;
      }
    } catch {
      // Invalid or expired token: the auth check rejects it later; IP limit only.
    }
  }
  if (userKey) request.log = request.log.child({ userId: userKey });
  if (userKey && superuserIds.has(userKey)) return;

  const ipWait = ipRequestLimiter.hit(clientIp(request as any));
  // Per phone, plus a wider ceiling for all phones of the account together.
  const userWait = sessionKey ? userRequestLimiter.hit(sessionKey) : 0;
  const accountWait = userKey ? accountRequestLimiter.hit(userKey) : 0;
  const wait = Math.max(ipWait, userWait, accountWait);
  if (wait > 0) {
    request.log.warn({ event: 'rate_limited', wait, byPhone: userWait > 0, byAccount: accountWait > 0 }, 'request rate limit');
    reply.header('Retry-After', String(wait));
    return reply.code(429).send({
      error: `Too many requests. Please wait ${wait} seconds and try again.`,
      retryAfter: wait,
    });
  }
});

await app.register(rawBodyPlugin, {
  field: 'rawBody',
  global: false,
  encoding: 'utf8',
  runFirst: true,
});

const publicAdminDir = path.resolve(process.cwd(), 'public', 'admin');
if (!fs.existsSync(publicAdminDir)) {
  fs.mkdirSync(publicAdminDir, { recursive: true });
}

await app.register(fastifyStatic, {
  root: publicAdminDir,
  prefix: '/admin/',
});

app.get('/admin', async (_req, reply) => {
  return reply.redirect('/admin/');
});

app.get('/', async (_req, reply) => {
  return reply.redirect('/admin/');
});

const authRegisterSchema = z.object({
  name: z.string().min(2),
  email: z.string().email(),
  password: z.string().min(6),
  businessName: z.string().optional(),
});

const authLoginSchema = z.object({
  email: z.string().email(),
  password: z.string().min(6),
});

const businessSchema = z.object({
  name: z.string().min(1),
  ownerName: z.string().nullable().optional(),
  phone: z.string().nullable().optional(),
  email: z.string().nullable().optional(),
  gstin: z.string().nullable().optional(),
  pan: z.string().nullable().optional(),
  address: z.string().nullable().optional(),
  city: z.string().nullable().optional(),
  state: z.string().nullable().optional(),
  pinCode: z.string().nullable().optional(),
  country: z.string().default('India'),
  industry: z.string().nullable().optional(),
  taxRegistered: z.boolean().default(false),
  invoicePrefix: z.string().default('INV'),
  currency: z.string().default('INR'),
  upiId: z.string().nullable().optional(),
});

const customerSchema = z.object({
  businessId: z.string(),
  name: z.string().min(2),
  phone: z.string().optional(),
  whatsapp: z.string().optional(),
  email: z.string().optional(),
  gstin: z.string().optional(),
  billingAddress: z.string().optional(),
  shippingAddress: z.string().optional(),
  city: z.string().optional(),
  state: z.string().optional(),
  openingBalance: z.number().default(0),
  creditLimit: z.number().default(0),
  customerType: z.string().default('Retail'),
  notes: z.string().optional(),
});

const supplierSchema = z.object({
  businessId: z.string(),
  name: z.string().min(2),
  phone: z.string().optional(),
  whatsapp: z.string().optional(),
  email: z.string().optional(),
  address: z.string().optional(),
  gstin: z.string().optional(),
  pan: z.string().optional(),
  state: z.string().optional(),
  openingBalance: z.number().default(0),
  creditPeriod: z.number().default(0),
  notes: z.string().optional(),
});

const productSchema = z.object({
  businessId: z.string(),
  name: z.string().min(2),
  sku: z.string().optional(),
  itemCode: z.string().optional(),
  category: z.string().optional(),
  brand: z.string().optional(),
  hsn: z.string().optional(),
  barcode: z.string().optional(),
  barcodeEnabled: z.boolean().default(false),
  unit: z.string().default('pc'),
  gstRate: z.number().default(0),
  purchasePrice: z.number().default(0),
  salePrice: z.number().default(0),
  stock: z.number().default(0),
  costAverage: z.number().default(0),
  lowStockThreshold: z.number().default(5),
  description: z.string().optional(),
});

const invoiceItemSchema = z.object({
  productId: z.string().optional(),
  name: z.string(),
  hsn: z.string().optional(),
  quantity: z.number().default(1),
  price: z.number().default(0),
  gstRate: z.number().default(0),
  discount: z.number().default(0),
});

const invoiceSchema = z.object({
  businessId: z.string(),
  number: z.string().min(1),
  customerId: z.string().optional(),
  customerName: z.string().min(1),
  date: z.string(),
  dueDate: z.string().optional(),
  gstType: z.string().default('gst'),
  paymentMode: z.string().default('Cash'),
  notes: z.string().optional(),
  items: z.array(invoiceItemSchema).default([]),
});

const quotationItemSchema = z.object({
  productId: z.string().optional(),
  name: z.string(),
  hsn: z.string().optional(),
  quantity: z.number().default(1),
  price: z.number().default(0),
  discount: z.number().default(0),
  taxable: z.number().default(0),
  tax: z.number().default(0),
  gstRate: z.number().default(0),
});

const quotationSchema = z.object({
  businessId: z.string(),
  number: z.string().min(1),
  customerId: z.string().optional(),
  customerName: z.string().optional(),
  date: z.string(),
  expiryDate: z.string().optional(),
  subtotal: z.number().default(0),
  discount: z.number().default(0),
  taxable: z.number().default(0),
  cgst: z.number().default(0),
  sgst: z.number().default(0),
  igst: z.number().default(0),
  total: z.number().default(0),
  notes: z.string().optional(),
  items: z.array(quotationItemSchema).default([]),
});

const orderItemSchema = z.object({
  productId: z.string().optional(),
  name: z.string(),
  quantity: z.number().default(1),
  price: z.number().default(0),
});

const salesOrderSchema = z.object({
  businessId: z.string(),
  number: z.string().min(1),
  customerId: z.string().optional(),
  customerName: z.string().optional(),
  date: z.string(),
  dueDate: z.string().optional(),
  total: z.number().default(0),
  notes: z.string().optional(),
  items: z.array(orderItemSchema).default([]),
});

const purchaseOrderSchema = z.object({
  businessId: z.string(),
  number: z.string().min(1),
  supplierId: z.string().optional(),
  supplierName: z.string().optional(),
  date: z.string(),
  expectedDate: z.string().optional(),
  total: z.number().default(0),
  notes: z.string().optional(),
  items: z.array(orderItemSchema).default([]),
});

const challanItemSchema = z.object({
  productId: z.string().optional(),
  name: z.string(),
  quantity: z.number().default(1),
});

const deliveryChallanSchema = z.object({
  businessId: z.string(),
  number: z.string().min(1),
  customerId: z.string().optional(),
  customerName: z.string().optional(),
  date: z.string(),
  address: z.string().optional(),
  transportDetails: z.string().optional(),
  items: z.array(challanItemSchema).default([]),
});

const returnItemSchema = z.object({
  productId: z.string().optional(),
  name: z.string(),
  hsn: z.string().optional(),
  quantity: z.number().default(1),
  price: z.number().default(0),
  taxable: z.number().default(0),
  tax: z.number().default(0),
  gstRate: z.number().default(0),
});

const returnSchema = z.object({
  businessId: z.string(),
  number: z.string().min(1),
  invoiceId: z.string().optional(),
  partyId: z.string().optional(),
  partyName: z.string().optional(),
  partyType: z.string().default('customer'),
  date: z.string(),
  subtotal: z.number().default(0),
  taxable: z.number().default(0),
  tax: z.number().default(0),
  total: z.number().default(0),
  reason: z.string().optional(),
  items: z.array(returnItemSchema).default([]),
});

const paymentSchema = z.object({
  businessId: z.string(),
  partyType: z.string().default('customer'),
  partyId: z.string().optional(),
  partyName: z.string().optional(),
  invoiceId: z.string().optional(),
  invoiceNumber: z.string().optional(),
  amount: z.number().default(0),
  mode: z.string().default('Cash'),
  date: z.string(),
  reference: z.string().optional(),
  type: z.string().default('in'),
  notes: z.string().optional(),
});

const expenseSchema = z.object({
  businessId: z.string(),
  category: z.string().min(1),
  amount: z.number().default(0),
  mode: z.string().default('Cash'),
  date: z.string(),
  description: z.string().optional(),
  vendor: z.string().optional(),
});

const bankAccountSchema = z.object({
  businessId: z.string(),
  bankName: z.string().min(1),
  accountName: z.string().optional(),
  accountNumber: z.string().optional(),
  openingBalance: z.number().default(0),
});

const chequeSchema = z.object({
  businessId: z.string(),
  chequeNumber: z.string().min(1),
  bankName: z.string().optional(),
  bankAccountId: z.string().optional(),
  partyType: z.string().optional(),
  partyId: z.string().optional(),
  partyName: z.string().optional(),
  amount: z.number().default(0),
  date: z.string(),
  clearingDate: z.string().optional(),
  type: z.string().default('in'),
  status: z.string().default('Pending'),
  notes: z.string().optional(),
});


type BusinessReferenceModel =
  | 'customer'
  | 'supplier'
  | 'product'
  | 'invoice'
  | 'bankAccount';

type BusinessReference = {
  model: BusinessReferenceModel;
  id?: string | null;
};

async function validateBusinessReferences(
  businessId: string,
  references: Array<BusinessReference | null | undefined>,
  reply: any
): Promise<boolean> {
  for (const reference of references) {
    if (!reference?.id) continue;

    let exists = false;
    const where = { id: reference.id, businessId };

    switch (reference.model) {
      case 'customer':
        exists = Boolean(await prisma.customer.findFirst({
          where, select: { id: true },
        }));
        break;
      case 'supplier':
        exists = Boolean(await prisma.supplier.findFirst({
          where, select: { id: true },
        }));
        break;
      case 'product':
        exists = Boolean(await prisma.product.findFirst({
          where, select: { id: true },
        }));
        break;
      case 'invoice':
        exists = Boolean(await prisma.invoice.findFirst({
          where, select: { id: true },
        }));
        break;
      case 'bankAccount':
        exists = Boolean(await prisma.bankAccount.findFirst({
          where, select: { id: true },
        }));
        break;
    }

    if (!exists) {
      reply.code(400).send({
        error: `Invalid ${reference.model} reference for this business`,
        code: 'INVALID_BUSINESS_REFERENCE',
        referenceType: reference.model,
      });
      return false;
    }
  }

  return true;
}

function partyBusinessReference(
  partyType?: string,
  partyId?: string
): BusinessReference | null {
  const type = (partyType || '').trim().toLowerCase();

  if (type === 'customer') return { model: 'customer', id: partyId };
  if (type === 'supplier') return { model: 'supplier', id: partyId };

  return null;
}

app.get('/health', async () => ({ ok: true, service: 'pricepilot-bill-backend' }));

// Readiness for deploys: the database answers and every migration this server
// version ships with is applied. The deploy script waits for this, not just
// for the process to be up. Details go to the log, not to the caller.
const shippedMigrations: string[] = (() => {
  try {
    return fs.readdirSync(path.join(process.cwd(), 'prisma', 'migrations'), { withFileTypes: true })
      .filter((d) => d.isDirectory()).map((d) => d.name).sort();
  } catch { return []; }
})();
app.get('/health/ready', async (request, reply) => {
  try {
    await prisma.$queryRaw`SELECT 1`;
    if (process.env.NODE_ENV !== 'test' && shippedMigrations.length > 0) {
      const rows = await prisma.$queryRaw<Array<{ migration_name: string }>>`
        SELECT migration_name FROM _prisma_migrations WHERE finished_at IS NOT NULL AND rolled_back_at IS NULL`;
      const applied = new Set(rows.map((r) => r.migration_name));
      const missing = shippedMigrations.filter((m) => !applied.has(m));
      const unknown = [...applied].filter((m) => !shippedMigrations.includes(m)).sort();
      if (missing.length > 0) {
        request.log.error({ event: 'not_ready', missingMigrations: missing }, 'database is missing migrations this server needs');
        return reply.code(503).send({ ready: false, reason: 'database not migrated' });
      }
      if (unknown.length > 0) {
        request.log.warn({ event: 'newer_schema', unknownMigrations: unknown }, 'database has migrations newer than this server');
      }
    }
    return { ready: true };
  } catch (err) {
    request.log.error({ event: 'not_ready', err: (err as Error).message }, 'database not reachable');
    return reply.code(503).send({ ready: false, reason: 'database not reachable' });
  }
});

app.post('/api/v1/auth/register', async (request, reply) => {
  const ip = clientIp(request as any);
  const registerBlock = await registerLimiter.isBlocked(ip);
  if (registerBlock.blocked) return tooManyRequests(reply, registerBlock.remainingSeconds);

  const parsed = authRegisterSchema.safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid registration payload' });
  }

  try {
    const result = await registerUser(parsed.data);
    await registerLimiter.recordFailure(ip); // counts registrations per IP
    return reply.code(201).send(result);
  } catch (error) {
    if (error instanceof Error && error.message === 'USER_EXISTS') {
      return reply.code(409).send({ error: 'User already exists' });
    }
    return reply.code(500).send({ error: 'Registration failed' });
  }
});

app.post('/api/v1/auth/login', async (request, reply) => {
  const ip = clientIp(request as any);
  const loginBlock = await userLoginLimiter.isBlocked(ip);
  if (loginBlock.blocked) return tooManyRequests(reply, loginBlock.remainingSeconds);

  const parsed = authLoginSchema.safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid login payload' });
  }

  // 3 wrong passwords for one account → that account is locked for 30 minutes.
  const acctKey = accountKey(parsed.data.email);
  const acctExempt = isLockExempt(parsed.data.email);
  const acctBlock = acctExempt ? { blocked: false } : await accountLoginLimiter.isBlocked(acctKey);
  if (acctBlock.blocked) return tooManyRequests(reply, (acctBlock as any).remainingSeconds);

  try {
    const result = await loginUser({ ...parsed.data, platform: String(request.headers['x-client-platform'] ?? '') });
    await userLoginLimiter.recordSuccess(ip);
    await accountLoginLimiter.recordSuccess(acctKey);
    return result;
  } catch (error) {
    if (error instanceof Error && error.message === 'INVALID_CREDENTIALS') {
      const failure = await userLoginLimiter.recordFailure(ip);
      if (failure.blocked) return tooManyRequests(reply, failure.remainingSeconds);
      if (!acctExempt) {
        const acct = await accountLoginLimiter.recordFailure(acctKey);
        if (acct.blocked) return tooManyRequests(reply, acct.remainingSeconds);
        return reply.code(401).send({
          error: `Invalid credentials (${acct.remainingAttempts} attempt${acct.remainingAttempts === 1 ? '' : 's'} left before a 30-minute lock)`,
        });
      }
      return reply.code(401).send({ error: 'Invalid credentials' });
    }
    return reply.code(500).send({ error: 'Login failed' });
  }
});

app.post('/api/v1/auth/google', async (request, reply) => {
  const body = request.body as {
    email?: string;
    name?: string;
    avatarUrl?: string;
    idToken?: string;
    businessName?: string;
  };

  // Production requires a real verified Google ID token
  if (config.nodeEnv === 'production' && !body?.idToken) {
    return reply.code(400).send({ error: 'Valid Google idToken required in production' });
  }
  // Either an idToken or (email and name in dev/test) is required
  if (!body?.idToken && (!body?.email || !body?.name)) {
    return reply.code(400).send({ error: 'Valid Google idToken or credentials required' });
  }

  try {
    const result = await googleAuth({
      email: body?.email,
      name: body?.name,
      avatarUrl: body?.avatarUrl,
      idToken: body?.idToken,
      googleId: body?.idToken?.slice(0, 32),
      businessName: body?.businessName,
      platform: String(request.headers['x-client-platform'] ?? ''),
    });
    return reply.code(200).send(result);
  } catch (error) {
    if (error instanceof Error) {
      if (
        error.message === 'INVALID_GOOGLE_TOKEN' ||
        error.message === 'UNAUTHORIZED_CLIENT_AUDIENCE' ||
        error.message === 'INVALID_TOKEN_ISSUER' ||
        error.message === 'UNVERIFIED_GOOGLE_EMAIL' ||
        error.message === 'MISSING_GOOGLE_ID_TOKEN'
      ) {
        return reply.code(401).send({ error: error.message });
      }
    }
    return reply.code(500).send({ error: 'Google authentication failed' });
  }
});

app.post('/api/v1/auth/phone/otp', async (request, reply) => {
  const body = request.body as { phone?: string };
  if (!body?.phone) {
    return reply.code(400).send({ error: 'Phone number is required' });
  }

  const ip = clientIp(request as any);
  const sendBlock = await otpSendLimiter.isBlocked(ip);
  if (sendBlock.blocked) return tooManyRequests(reply, sendBlock.remainingSeconds);
  // A number locked after 3 wrong OTPs gets no new SMS until the 30 minutes pass.
  if (!isLockExempt(body.phone)) {
    const locked = await accountLoginLimiter.isBlocked(accountKey(body.phone));
    if (locked.blocked) return tooManyRequests(reply, (locked as any).remainingSeconds);
  }

  const result = await TwoFactorService.getInstance().sendOtp(body.phone);
  if (result.success) await otpSendLimiter.recordFailure(ip); // counts SMS sends per IP
  if (!result.success) {
    return reply.code(400).send({ error: result.message || 'Failed to send OTP' });
  }

  return reply.code(200).send({
    success: true,
    message: result.message || 'OTP sent successfully',
    sessionId: result.sessionId,
    isTestMode: result.isTestMode,
  });
});

app.post('/api/v1/auth/phone/verify', async (request, reply) => {
  const body = request.body as { phone?: string; otp?: string; sessionId?: string; name?: string; existingOnly?: boolean };
  if (!body?.phone || !body?.otp) {
    return reply.code(400).send({ error: 'Phone and OTP are required' });
  }

  const ip = clientIp(request as any);
  const verifyBlock = await otpVerifyLimiter.isBlocked(ip);
  if (verifyBlock.blocked) return tooManyRequests(reply, verifyBlock.remainingSeconds);

  // 3 wrong OTPs for one phone number → that number is locked for 30 minutes.
  const acctKey = accountKey(body.phone);
  const acctExempt = isLockExempt(body.phone);
  const acctBlock = acctExempt ? { blocked: false } : await accountLoginLimiter.isBlocked(acctKey);
  if (acctBlock.blocked) return tooManyRequests(reply, (acctBlock as any).remainingSeconds);

  try {
    const result = await phoneAuth({
      phone: body.phone,
      otp: body.otp,
      sessionId: body.sessionId,
      name: body.name,
      platform: String(request.headers['x-client-platform'] ?? ''),
      existingOnly: body.existingOnly === true,
    });
    await accountLoginLimiter.recordSuccess(acctKey);
    return reply.code(200).send(result);
  } catch (error: any) {
    const msg = error?.message || 'Phone verification failed';
    if (msg === 'NO_ACCOUNT') {
      // Correct code, but nobody signed up with this number: nothing was created.
      await accountLoginLimiter.recordSuccess(acctKey);
      return reply.code(404).send({ code: 'NO_ACCOUNT', error: 'There is no Billket account for this mobile number, so there is nothing to delete.' });
    }
    const failure = await otpVerifyLimiter.recordFailure(ip);
    if (failure.blocked) return tooManyRequests(reply, failure.remainingSeconds);
    // Only a wrong code counts (not an SMS-gateway outage).
    const wrongCode = /invalid|mismatch|incorrect|INVALID_OTP/i.test(msg);
    if (wrongCode && !acctExempt) {
      const acct = await accountLoginLimiter.recordFailure(acctKey);
      if (acct.blocked) return tooManyRequests(reply, acct.remainingSeconds);
      const left = acct.remainingAttempts;
      return reply.code(401).send({
        error: `Wrong OTP. ${left} attempt${left === 1 ? '' : 's'} left before this number is locked for 30 minutes.`,
        attemptsLeft: left,
      });
    }
    return reply.code(401).send({ error: msg });
  }
});

app.post('/api/v1/auth/refresh', async (request, reply) => {
  const authHeader = request.headers.authorization;
  const body = request.body as { token?: string } | undefined;
  let rawToken = authHeader?.startsWith('Bearer ')
    ? authHeader.replace(/^Bearer\s+/i, '').replace(/["']/g, '').trim()
    : body?.token?.trim();

  if (!rawToken || rawToken === 'null' || rawToken === 'undefined') {
    return reply.code(400).send({ error: 'Token is required for refresh', code: 'MISSING_TOKEN' });
  }

  try {
    const payload = verifyExpiredToken(rawToken) as any;
    if (!payload?.sub) {
      return reply.code(401).send({ error: 'Invalid token payload', code: 'INVALID_TOKEN' });
    }

    if (payload.kind === 'staff') {
      const staffUser = await resolveStaffUser(payload);
      if (!staffUser) {
        return reply.code(401).send({
          error: 'Your staff access was changed or removed. Please sign in again.',
          code: 'SESSION_REVOKED',
        });
      }
      const staff = await (prisma as any).staffAccount.findUnique({ where: { id: payload.staffId } });
      return reply.send({
        token: signStaffToken(staff),
        user: { id: `staff:${staff.id}`, name: staff.name, displayName: staff.name, email: '', role: 'staff' },
        business: { id: staff.businessId },
      });
    }

    const exp = payload.exp ? payload.exp * 1000 : 0;
    const now = Date.now();
    const maxGracePeriod = 90 * 24 * 60 * 60 * 1000;
    if (exp > 0 && now - exp > maxGracePeriod) {
      return reply.code(401).send({ error: 'Token expired beyond refresh window. Please sign in again.', code: 'TOKEN_EXPIRED' });
    }

    const user = await prisma.user.findUnique({
      where: { id: payload.sub },
      include: { businesses: true },
    });

    if (!user) {
      return reply.code(401).send({ error: 'User account not found', code: 'USER_NOT_FOUND' });
    }

    const presentedVersion = typeof payload.tokenVersion === 'number'
      ? payload.tokenVersion : 0;
    if (presentedVersion !== user.tokenVersion) {
      return reply.code(401).send(await revokedSessionBody(user, payload.businessId));
    }

    let businessId = payload.businessId;
    if (!businessId && user.businesses.length > 0) {
      businessId = user.businesses[0].id;
    }

    const newToken = signAccessToken({
      sub: user.id,
      email: user.email,
      role: user.role,
      businessId,
      tokenVersion: user.tokenVersion,
    });

    return reply.send({
      token: newToken,
      user: {
        id: user.id,
        name: user.name,
        displayName: user.name,
        email: user.email,
        role: user.role,
      },
      business: businessId ? { id: businessId } : undefined,
    });
  } catch (err: any) {
    return reply.code(401).send({ error: 'Invalid token signature', code: 'INVALID_TOKEN' });
  }
});

// ── Account deletion ────────────────────────────────────────────────────────
// Owners only (staff are refused by the staff hook below). Needs a fresh proof
// of identity: a sign-in in the last 15 minutes, or OTP / Google / password.
const deletionLimiter = new LoginRateLimiter({ name: 'account-delete', maxAttempts: 5, windowMs: 60 * 60 * 1000, lockoutMs: 60 * 60 * 1000 });

app.get('/api/v1/auth/account/deletion-preview', async (request, reply) => {
  const user = (request as any).user;
  if (!user?.sub || user.isStaff) {
    return reply.code(401).send({ error: 'Sign in as the account owner to see what will be deleted.', code: 'UNAUTHORIZED' });
  }
  try {
    const preview = await deletionPreview(user.sub);
    const authAt = typeof user.authAt === 'number' ? user.authAt : 0;
    preview.recentSignIn = authAt > 0 && Date.now() / 1000 - authAt <= RECENT_SIGN_IN_SECONDS;
    return reply.send(preview);
  } catch (error: any) {
    if (error instanceof DeletionError) return reply.code(error.status).send({ error: error.message, code: error.code });
    throw error;
  }
});

app.delete('/api/v1/auth/account', async (request, reply) => {
  const user = (request as any).user;
  if (!user?.sub || user.isStaff) {
    return reply.code(401).send({ error: 'Authentication required to delete account', code: 'UNAUTHORIZED' });
  }
  const body = (request.body ?? {}) as Record<string, unknown>;
  const str = (v: unknown) => (typeof v === 'string' && v.length <= 4096 ? v : undefined);
  if (str(body.confirm) !== 'DELETE') {
    return reply.code(400).send({ error: 'Type DELETE to confirm.', code: 'CONFIRMATION_REQUIRED' });
  }
  const limitKey = `delete:${user.sub}`;
  const block = await deletionLimiter.isBlocked(limitKey);
  if (block.blocked) return tooManyRequests(reply, block.remainingSeconds);

  const account = await prisma.user.findUnique({ where: { id: user.sub } });
  if (!account) return reply.send({ success: true, alreadyDeleted: true });
  try {
    await verifyDeletionProof(account, user, {
      otp: str(body.otp), sessionId: str(body.sessionId), googleIdToken: str(body.googleIdToken), password: str(body.password),
    }, (idToken) => verifyGoogleIdToken(idToken));
  } catch (error: any) {
    if (error instanceof DeletionError) {
      if (error.code !== 'REAUTH_REQUIRED') {
        const fail = await deletionLimiter.recordFailure(limitKey);
        if (fail.blocked) return tooManyRequests(reply, fail.remainingSeconds);
      }
      return reply.code(error.status).send({ error: error.message, code: error.code, signInMethod: signInMethodOf(account) });
    }
    throw error;
  }
  await deletionLimiter.recordSuccess(limitKey);
  try {
    const channel = String(request.headers['x-client-platform'] ?? '').toLowerCase() === 'web' ? 'web' : 'app';
    const result = await deleteAccount(user.sub, { channel });
    return reply.send({
      success: true,
      alreadyDeleted: result.alreadyDeleted,
      businessesDeleted: result.businessCount,
      message: 'Your account and its business data have been permanently deleted.',
    });
  } catch (error: any) {
    app.log.error({ code: error?.code }, 'Account deletion failed');
    if (error instanceof DeletionError) return reply.code(error.status).send({ error: error.message, code: error.code });
    return reply.code(500).send({ error: 'Nothing was deleted because of a server problem. Please try again.', code: 'DELETION_FAILED' });
  }
});

// ── Terms of Service acceptance ─────────────────────────────────────────────
app.get('/api/v1/auth/legal', async (request, reply) => {
  const user = (request as any).user;
  if (!user?.sub || user.isStaff) {
    return reply.send(legalStatusFor({ termsVersion: null, termsAcceptedAt: null }));
  }
  const account = await prisma.user.findUnique({ where: { id: user.sub }, select: { termsVersion: true, termsAcceptedAt: true } });
  return reply.send(legalStatusFor(account ?? { termsVersion: null, termsAcceptedAt: null }));
});

app.post('/api/v1/auth/legal/accept', async (request, reply) => {
  const user = (request as any).user;
  if (!user?.sub || user.isStaff) return reply.code(401).send({ error: 'Authentication required', code: 'UNAUTHORIZED' });
  const version = (request.body as any)?.termsVersion;
  if (TERMS_VERSION === null) {
    return reply.code(409).send({ error: 'The Terms of Service are not published yet.', code: 'TERMS_NOT_PUBLISHED' });
  }
  if (version !== TERMS_VERSION) {
    return reply.code(409).send({ error: 'These Terms have changed. Reload to see the current version.', code: 'TERMS_VERSION_MISMATCH', termsVersion: TERMS_VERSION });
  }
  const account = await prisma.user.update({
    where: { id: user.sub },
    data: { termsVersion: TERMS_VERSION, termsAcceptedAt: new Date() },
    select: { termsVersion: true, termsAcceptedAt: true },
  });
  return reply.send(legalStatusFor(account));
});

const gstStateCodes: Record<string, string> = {
  '01': 'Jammu and Kashmir',
  '02': 'Himachal Pradesh',
  '03': 'Punjab',
  '04': 'Chandigarh',
  '05': 'Uttarakhand',
  '06': 'Haryana',
  '07': 'Delhi',
  '08': 'Rajasthan',
  '09': 'Uttar Pradesh',
  '10': 'Bihar',
  '11': 'Sikkim',
  '12': 'Arunachal Pradesh',
  '13': 'Nagaland',
  '14': 'Manipur',
  '15': 'Mizoram',
  '16': 'Tripura',
  '17': 'Meghalaya',
  '18': 'Assam',
  '19': 'West Bengal',
  '20': 'Jharkhand',
  '21': 'Odisha',
  '22': 'Chhattisgarh',
  '23': 'Madhya Pradesh',
  '24': 'Gujarat',
  '26': 'Dadra and Nagar Haveli and Daman and Diu',
  '27': 'Maharashtra',
  '28': 'Andhra Pradesh',
  '29': 'Karnataka',
  '30': 'Goa',
  '31': 'Lakshadweep',
  '32': 'Kerala',
  '33': 'Tamil Nadu',
  '34': 'Puducherry',
  '35': 'Andaman and Nicobar Islands',
  '36': 'Telangana',
  '37': 'Andhra Pradesh',
  '38': 'Ladakh',
  '97': 'Other Territory',
  '99': 'Centre Jurisdiction',
};

const panEntityTypes: Record<string, string> = {
  P: 'Sole Proprietorship',
  C: 'Company',
  F: 'Partnership / LLP',
  H: 'Hindu Undivided Family (HUF)',
  A: 'Association of Persons (AOP)',
  T: 'Trust',
  B: 'Body of Individuals (BOI)',
  L: 'Local Authority',
  J: 'Artificial Juridical Person',
  G: 'Government Agency',
};

app.get('/api/v1/gst/lookup/:gstin', async (request, reply) => {
  const gstin = ((request.params as any)?.gstin ?? '').trim().toUpperCase();
  if (gstin.length < 2) {
    return reply.code(400).send({ error: 'Invalid GSTIN length' });
  }
  // Free plan: 5 different GST numbers per business (the shop's own GSTIN
  // does not count; looking up an already fetched number again is free).
  const user = (request as any).user;
  if (!user?.sub) {
    return reply.code(401).send({ error: 'Sign in to look up GST numbers', code: 'UNAUTHORIZED' });
  }
  const headerBiz = String(request.headers['x-business-id'] ?? '').trim();
  const lookupBiz =
    (headerBiz && !/^\d+$/.test(headerBiz)
      ? await prisma.business.findFirst({ where: { id: headerBiz, ownerId: user.sub } })
      : null) ?? (await prisma.business.findFirst({ where: { ownerId: user.sub }, orderBy: { createdAt: 'asc' } }));

  let countThisLookup = false;
  if (lookupBiz && !isLockExempt(lookupBiz.phone) && (lookupBiz.gstin ?? '').toUpperCase() !== gstin) {
    const status = await getBusinessSubscriptionStatus(lookupBiz.id, prisma, { planOnly: true });
    if (status.tier === 'free') {
      const already = await prisma.auditLog.findFirst({
        where: { businessId: lookupBiz.id, action: 'gst_lookup', entityId: gstin },
        select: { id: true },
      });
      if (!already) {
        const used = (
          await prisma.auditLog.findMany({
            where: { businessId: lookupBiz.id, action: 'gst_lookup' },
            select: { entityId: true },
            distinct: ['entityId'],
          })
        ).length;
        if (used >= FREE_GST_LOOKUP_LIMIT) {
          return reply.code(403).send({
            error: `The Free plan includes ${FREE_GST_LOOKUP_LIMIT} GST number lookups. Upgrade to look up more.`,
            code: 'GST_LOOKUP_LIMIT',
            used,
            limit: FREE_GST_LOOKUP_LIMIT,
          });
        }
        countThisLookup = true;
      }
    }
  }

  const result = await sandboxService.lookupGstin(gstin);
  if (countThisLookup && lookupBiz && result.isOnlineFetched &&
      (result.businessName || result.tradeName || result.legalName)) {
    await prisma.auditLog.create({
      data: { businessId: lookupBiz.id, actorId: user.sub, action: 'gst_lookup', entity: 'gstin', entityId: gstin },
    }).catch((err) => request.log.warn({ err }, 'gst lookup audit log not saved'));
  }
  return reply.code(200).send(result);
});

/** GST lookups included in the Free plan (see /api/v1/gst/lookup). */
const FREE_GST_LOOKUP_LIMIT = 5;

// Multi-tenant Tenant Authorization Middleware
async function getAuthorizedBusinessId(
  request: any,
  reply: any,
  explicitBusinessId?: string | null
): Promise<string | null> {
  const user = (request as any).user;
  if (!user?.sub) {
    reply.code(401).send({ error: 'Authentication required', code: 'UNAUTHORIZED' });
    return null;
  }

  const isAdmin = user.role === 'admin' || user.role === 'superadmin';

  const targetId =
    explicitBusinessId ||
    (request.headers['x-business-id'] as string) ||
    ((request.query as any)?.businessId as string) ||
    user.businessId;

  if (targetId && targetId !== 'null' && targetId !== 'undefined' && String(targetId).trim() !== '') {
    const trimmedId = String(targetId).trim();
    if (isAdmin) {
      const exists = await prisma.business.findUnique({ where: { id: trimmedId } });
      if (exists) return exists.id;
      reply.code(404).send({ error: 'Business not found' });
      return null;
    }

    const owned = await prisma.business.findFirst({
      where: { id: trimmedId, ownerId: user.sub },
    });
    if (!owned) {
      reply.code(403).send({ error: 'Access denied: You do not own this business' });
      return null;
    }
    return owned.id;
  }

  // Fallback to user's first business
  const userBiz = await prisma.business.findFirst({
    where: { ownerId: user.sub },
  });
  if (userBiz) return userBiz.id;

  if (isAdmin) {
    const first = await prisma.business.findFirst();
    if (first) return first.id;
  }

  // Auto-create for user
  const dbUser = await prisma.user.findUnique({ where: { id: user.sub } });
  if (dbUser) {
    const created = await prisma.business.create({
      data: {
        name: `${dbUser.name}'s Business`,
        ownerName: dbUser.name,
        email: dbUser.email,
        ownerId: dbUser.id,
        subscriptionTier: 'free',
        subscriptionStatus: 'active',
        subscriptionExpiresAt: null,
      },
    });
    return created.id;
  }

  reply.code(404).send({ error: 'Business not found' });
  return null;
}


/** Why an older session no longer works. On one-phone plans it is almost
 *  always because the same account signed in on another phone. */
async function revokedSessionBody(user: { id: string; email?: string | null; role?: string | null }, businessId?: string | null) {
  try {
    const business = await prisma.business.findFirst({
      where: businessId ? { id: businessId, ownerId: user.id } : { ownerId: user.id },
      orderBy: { createdAt: 'asc' },
    });
    if (business && !(await allowsManyPhones(user, business))) {
      return {
        error: 'You signed in on another phone. Free and Starter plans work on one phone at a time; '
          + 'upgrade to Silver or above to use several phones together.',
        code: 'SIGNED_IN_ELSEWHERE',
      };
    }
  } catch {
    // fall through to the general message
  }
  return { error: 'Session has been revoked. Please sign in again.', code: 'SESSION_REVOKED' };
}

// Compliance & NIC Credentials Helper
type CompliancePortal = 'einvoice' | 'ewb';

async function resolveTaxpayerSessionToken(
  businessId: string,
  payload?: any,
  portal: CompliancePortal = 'einvoice'
): Promise<{ token?: string; error?: string; code?: string }> {
  const business = await prisma.business.findUnique({
    where: { id: businessId },
  });
  if (!business) return { error: 'Business not found', code: 'BUSINESS_NOT_FOUND' };

  // The e-way bill portal has its own API user. A business that saved one signs in there;
  // otherwise the e-invoice session is reused, as before.
  if (portal === 'ewb' && (business.ewbUsername || business.ewbSessionToken)) {
    const ewbGstin = (payload?.sellerGstin || payload?.fromGstin || business.gstin || '').trim();
    const ewbToken = decryptField(business.ewbSessionToken);
    if (ewbToken && business.ewbTokenExpiresAt && business.ewbTokenExpiresAt.getTime() > Date.now() + 60000) {
      return { token: ewbToken };
    }
    const ewbPassword = (decryptField(business.ewbPassword) || '').trim();
    if (business.ewbUsername && ewbPassword && ewbGstin) {
      try {
        const authResult = await sandboxService.authenticateEwayBill(ewbGstin, business.ewbUsername, ewbPassword);
        await prisma.business.update({
          where: { id: businessId },
          data: { ewbSessionToken: encryptField(authResult.accessToken), ewbTokenExpiresAt: new Date(authResult.expiresAt) },
        });
        return { token: authResult.accessToken };
      } catch (err: any) {
        if (process.env.NODE_ENV === 'production') {
          return { error: `E-way bill sign-in failed: ${err.message || 'Invalid credentials'}`, code: 'EWB_AUTH_FAILED' };
        }
      }
    }
  }

  const username = (payload?.nicUsername || business.nicUsername || '').trim();
  const password = (payload?.nicPassword || decryptField(business.nicPassword) || '').trim();
  const savedToken = decryptField(business.nicSessionToken);
  const gstin = (payload?.sellerGstin || payload?.fromGstin || business.gstin || '').trim();

  // 1. Check existing active session token
  if (
    !payload?.nicUsername &&
    savedToken &&
    business.nicTokenExpiresAt &&
    business.nicTokenExpiresAt.getTime() > Date.now() + 60000
  ) {
    return { token: savedToken };
  }

  // 2. Authenticate if username and password are available
  if (username && password && gstin) {
    try {
      const authResult = await sandboxService.authenticateTaxpayer(gstin, username, password);
      await prisma.business.update({
        where: { id: businessId },
        data: {
          nicUsername: username,
          nicPassword: encryptField(password),
          nicSessionToken: encryptField(authResult.accessToken),
          nicTokenExpiresAt: new Date(authResult.expiresAt),
        },
      });
      return { token: authResult.accessToken };
    } catch (err: any) {
      if (process.env.NODE_ENV === 'production') {
        return {
          error: `NIC authentication failed: ${err.message || 'Invalid credentials'}. Please verify username and password on einvoice1.gst.gov.in`,
          code: 'NIC_AUTH_FAILED',
        };
      }
    }
  }

  // 3. In production, require credentials
  if (process.env.NODE_ENV === 'production') {
    return {
      error: 'Government NIC E-Invoice credentials required. Please configure them in Settings -> Compliance.',
      code: 'NIC_CREDENTIALS_REQUIRED',
    };
  }

  return {};
}

async function saveComplianceInvoiceChange(businessId: string, invoiceNumber: string, updates: Record<string, unknown>) {
  await saveComplianceInvoiceChangeTx(businessId, invoiceNumber, updates);
  // Phones and web tabs fetch the IRN / e-way bill result straight away.
  publishLive(businessId, null);
}

async function saveComplianceInvoiceChangeTx(businessId: string, invoiceNumber: string, updates: Record<string, unknown>) {
  await prisma.$transaction(async (tx) => {
  await tx.invoice.updateMany({ where: { businessId, number: invoiceNumber }, data: updates as any });
  const invoice = await tx.invoice.findFirst({ where: { businessId, number: invoiceNumber }, include: { items: true } });
  if (!invoice) throw new Error('Invoice not found while saving compliance result');
  const complianceMeta = {
    ack_no: invoice.ackNo,
    ack_date: invoice.ackDate,
    signed_qr_code: invoice.signedQrCode,
    einvoice_status: invoice.einvoiceStatus,
    einvoice_cancel_date: invoice.einvoiceCancelledAt?.toISOString(),
    einvoice_cancel_reason: invoice.einvoiceCancelReason,
    einvoice_cancel_remarks: invoice.einvoiceCancelRemarks,
    ewb_date: invoice.ewbDate,
    ewb_valid_until: invoice.ewbValidUntil,
    ewb_status: invoice.ewbStatus,
    ewb_cancel_date: invoice.ewbCancelledAt?.toISOString(),
    ewb_cancel_reason: invoice.ewbCancelReason,
    ewb_cancel_remarks: invoice.ewbCancelRemarks,
    vehicle_number: invoice.vehicleNumber,
    distance_km: invoice.ewbDistanceKm,
    transport_mode: invoice.ewbTransportMode,
    transporter_name: invoice.transporterName,
    transporter_id: invoice.transporterId,
    trans_doc_no: invoice.transDocNo,
  };
  const payload = {
    uid: invoice.syncUid ?? invoice.id,
    number: invoice.number,
    customer_id: invoice.customerId,
    customer_name: invoice.customerName,
    date: invoice.date.toISOString(),
    due_date: invoice.dueDate?.toISOString() ?? null,
    gst_type: invoice.gstType,
    subtotal: invoice.subtotal,
    discount: invoice.discount,
    taxable: invoice.taxable,
    cgst: invoice.cgst,
    sgst: invoice.sgst,
    igst: invoice.igst,
    cess: invoice.cess,
    round_off: invoice.roundOff,
    total: invoice.total,
    amount_paid: invoice.amountPaid,
    payment_mode: invoice.paymentMode,
    status: invoice.status,
    notes: invoice.notes,
    irn: invoice.irn,
    ack_no: invoice.ackNo,
    ack_date: invoice.ackDate,
    signed_qr_code: invoice.signedQrCode,
    einvoice_status: invoice.einvoiceStatus,
    einvoice_cancel_date: invoice.einvoiceCancelledAt?.toISOString(),
    einvoice_cancel_reason: invoice.einvoiceCancelReason,
    einvoice_cancel_remarks: invoice.einvoiceCancelRemarks,
    eway_bill_number: invoice.ewbNo,
    ewb_status: invoice.ewbStatus,
    ewb_date: invoice.ewbDate,
    ewb_valid_until: invoice.ewbValidUntil,
    ewb_cancel_date: invoice.ewbCancelledAt?.toISOString(),
    ewb_cancel_reason: invoice.ewbCancelReason,
    ewb_cancel_remarks: invoice.ewbCancelRemarks,
    vehicle_number: invoice.vehicleNumber,
    distance_km: invoice.ewbDistanceKm,
    transport_mode: invoice.ewbTransportMode,
    transporter_name: invoice.transporterName,
    transporter_id: invoice.transporterId,
    trans_doc_no: invoice.transDocNo,
    custom_fields_json: JSON.stringify(complianceMeta),
    items: invoice.items.map((item) => ({
      id: item.id,
      product_id: item.productId,
      name: item.name,
      hsn: item.hsn,
      gst_rate: item.gstRate,
      quantity: item.quantity,
      price: item.price,
      discount: item.discount,
      taxable: item.taxable,
      tax: item.tax,
      unit: item.unit,
    })),
  };
  await tx.syncQueueItem.create({
    data: {
      businessId,
      entity: 'invoice',
      entityId: invoice.syncUid ?? invoice.id,
      op: 'upsert',
      payload: JSON.stringify(payload),
      idempotencyKey: `compliance:${invoice.id}:${randomUUID()}`,
      status: 'synced',
      syncedAt: new Date(),
    },
  });
  });
}

// GET /api/v1/compliance/credentials - Read configuration state
app.get('/api/v1/compliance/credentials', async (request, reply) => {
  const businessId = await getAuthorizedBusinessId(request, reply, (request.query as any)?.businessId);
  if (!businessId) return;

  const business = await prisma.business.findUnique({
    where: { id: businessId },
    select: {
      nicUsername: true,
      nicTokenExpiresAt: true,
      ewbUsername: true,
      ewbTokenExpiresAt: true,
      gstin: true,
    },
  });

  if (!business) {
    return reply.code(404).send({ error: 'Business not found' });
  }

  const hasSession = !!(
    business.nicTokenExpiresAt &&
    business.nicTokenExpiresAt.getTime() > Date.now()
  );

  const ewbHasSession = !!(business.ewbTokenExpiresAt && business.ewbTokenExpiresAt.getTime() > Date.now());

  return reply.code(200).send({
    configured: !!business.nicUsername,
    username: business.nicUsername || '',
    gstin: business.gstin || '',
    hasSession,
    // The e-way bill portal has its own API user (separate from the e-invoice one).
    ewb: { configured: !!business.ewbUsername, username: business.ewbUsername || '', hasSession: ewbHasSession },
  });
});

// POST /api/v1/compliance/credentials - Authenticate & save NIC credentials
app.post('/api/v1/compliance/credentials', async (request, reply) => {
  if (config.nodeEnv !== 'test' && (!config.sandbox.apiKey || !config.sandbox.apiSecret)) {
    return reply.code(503).send({ error: 'Sandbox provider credentials are not configured on the backend', code: 'SANDBOX_NOT_CONFIGURED' });
  }
  const body = request.body as any;
  const businessId = await getAuthorizedBusinessId(request, reply, body?.businessId);
  if (!businessId) return;

  const username = (body?.username || '').trim();
  const password = (body?.password || '').trim();

  if (!username || !password) {
    return reply.code(400).send({ error: 'Username and password are required' });
  }
  if (!fieldKeyStatus().ready) {
    // Never store a portal password unencrypted.
    request.log.error({ event: 'field_key_unavailable', reason: fieldKeyStatus().error }, 'cannot save NIC credentials');
    return reply.code(503).send({ error: new FieldKeyUnavailableError().message, code: 'ENCRYPTION_UNAVAILABLE' });
  }

  const business = await prisma.business.findUnique({
    where: { id: businessId },
  });

  if (!business) {
    return reply.code(404).send({ error: 'Business not found' });
  }

  const gstin = (business.gstin || body.gstin || '').trim();
  if (!gstin) {
    return reply.code(400).send({ error: 'Business GSTIN is required before configuring NIC credentials' });
  }

  const portal: CompliancePortal = body?.portal === 'ewb' ? 'ewb' : 'einvoice';

  try {
    if (portal === 'ewb') {
      const authResult = await sandboxService.authenticateEwayBill(gstin, username, password);
      await prisma.business.update({
        where: { id: businessId },
        data: {
          ewbUsername: username,
          ewbPassword: encryptField(password),
          ewbSessionToken: encryptField(authResult.accessToken),
          ewbTokenExpiresAt: new Date(authResult.expiresAt),
        },
      });
      return reply.code(200).send({
        success: true,
        portal,
        message: 'E-way bill API login verified and saved successfully',
        expiresAt: authResult.expiresAt,
      });
    }
    const authResult = await sandboxService.authenticateTaxpayer(gstin, username, password, true);
    await prisma.business.update({
      where: { id: businessId },
      data: {
        nicUsername: username,
        nicPassword: encryptField(password),
        nicSessionToken: encryptField(authResult.accessToken),
        nicTokenExpiresAt: new Date(authResult.expiresAt),
      },
    });

    return reply.code(200).send({
      success: true,
      portal,
      message: 'Government NIC credentials authenticated and saved successfully',
      expiresAt: authResult.expiresAt,
    });
  } catch (err: any) {
    return reply.code(400).send({
      error: err?.message || 'Failed to authenticate NIC credentials with Government portal',
      code: portal === 'ewb' ? 'EWB_AUTH_FAILED' : 'NIC_AUTH_FAILED',
      portal,
    });
  }
});

// E-Invoice Generation (NIC Schema v1.03 via Sandbox.co.in / Compliance Engine)
/** The server's own records behind a bill, used to build e-invoice and e-way bill requests. */
async function complianceRecords(invoice: { id: string; businessId: string; customerId: string | null }) {
  const [business, customer, lines] = await Promise.all([
    prisma.business.findUniqueOrThrow({ where: { id: invoice.businessId }, select: { name: true, gstin: true, address: true, city: true, pinCode: true, state: true } }),
    invoice.customerId
      ? prisma.customer.findFirst({ where: { id: invoice.customerId, businessId: invoice.businessId }, select: { name: true, gstin: true, billingAddress: true, shippingAddress: true, city: true, pin: true, state: true } })
      : Promise.resolve(null),
    prisma.invoiceItem.findMany({ where: { invoiceId: invoice.id }, include: { product: { select: { hsn: true } } } }),
  ]);
  const items = lines.map((line) => ({
    name: line.name,
    hsn: line.hsn,
    productHsn: line.product?.hsn ?? null,
    gstRate: line.gstRate,
    quantity: line.quantity,
    price: line.price,
    discount: line.discount,
    taxable: line.taxable || Math.max(0, Math.round(line.price * line.quantity) - line.discount),
    tax: line.tax,
    unit: line.unit,
  }));
  return { business, customer, items };
}

app.post('/api/v1/einvoice/generate', async (request, reply) => {
  if (config.nodeEnv !== 'test' && (!config.sandbox.apiKey || !config.sandbox.apiSecret)) {
    return reply.code(503).send({ error: 'Sandbox provider credentials are not configured on the backend', code: 'SANDBOX_NOT_CONFIGURED' });
  }
  const payload = request.body as any;
  if (!payload) {
    return reply.code(400).send({ error: 'Missing invoice payload for E-Invoice' });
  }

  const businessId = await getAuthorizedBusinessId(request, reply, payload.businessId);
  if (!businessId) return;

  const status = await getBusinessSubscriptionStatus(businessId, prisma, { planOnly: true });
  if (!status.plan.features.eInvoice) {
    return reply.code(403).send({
      error: 'E-Invoice generation requires Silver plan or above',
      code: 'TIER_UPGRADE_REQUIRED',
      requiredTier: 'silver',
    });
  }

  const invoiceRecord = await prisma.invoice.findFirst({ where: { businessId, number: payload.invoiceNumber } });
  if (!invoiceRecord) return reply.code(404).send({ error: 'Invoice was not found in this business', code: 'INVOICE_NOT_FOUND' });
  if (invoiceRecord.irn) return reply.code(409).send({ error: 'This invoice number already has an IRN and cannot be invoiced again', code: 'IRN_ALREADY_EXISTS' });
  if ((invoiceRecord.status ?? '').toLowerCase() === 'cancelled') return reply.code(409).send({ error: 'A cancelled bill cannot get an e-invoice', code: 'INVOICE_CANCELLED' });

  // Built from the server's own records: older app versions send filler addresses and no per-item tax.
  const records = await complianceRecords(invoiceRecord);
  const built = buildEInvoiceInput({ payload, invoice: invoiceRecord, ...records });
  if (built.missing.length) {
    return reply.code(422).send({ error: missingMessage('e-invoice', built.missing), code: 'DETAILS_MISSING', missing: built.missing });
  }

  const session = await resolveTaxpayerSessionToken(businessId, payload);
  if (session.error) {
    return reply.code(400).send({ error: session.error, code: session.code });
  }

  try {
    const result = await sandboxService.generateEInvoice(built.request, session.token);
    await saveComplianceInvoiceChange(businessId, payload.invoiceNumber, {
      irn: result.irn,
      ackNo: result.ackNo,
      ackDate: result.ackDate,
      signedQrCode: result.signedQrCode,
      einvoiceStatus: 'ACT',
      einvoiceCancelledAt: null,
      einvoiceCancelReason: null,
      einvoiceCancelRemarks: null,
    });
    return reply.code(200).send(result);
  } catch (err: any) {
    return reply.code(400).send({ error: err?.message || 'E-Invoice generation failed' });
  }
});

// E-Invoice Cancellation (Statutory 24h window)
app.post('/api/v1/einvoice/cancel', async (request, reply) => {
  if (config.nodeEnv !== 'test' && (!config.sandbox.apiKey || !config.sandbox.apiSecret)) {
    return reply.code(503).send({ error: 'Sandbox provider credentials are not configured on the backend', code: 'SANDBOX_NOT_CONFIGURED' });
  }
  const payload = request.body as any;
  if (!payload?.irn) {
    return reply.code(400).send({ error: 'IRN is required for cancellation' });
  }

  const businessId = await getAuthorizedBusinessId(request, reply, payload.businessId);
  if (!businessId) return;

  const invoiceRecord = await prisma.invoice.findFirst({ where: { businessId, irn: payload.irn } });
  if (!invoiceRecord) return reply.code(404).send({ error: 'The IRN does not belong to an invoice in this business', code: 'IRN_NOT_FOUND' });
  if (invoiceRecord.einvoiceStatus === 'CNL') return reply.code(409).send({ error: 'This e-invoice has already been cancelled', code: 'IRN_ALREADY_CANCELLED' });
  const session = await resolveTaxpayerSessionToken(businessId, payload);
  if (session.error) return reply.code(400).send({ error: session.error, code: session.code });

  try {
    const result = await sandboxService.cancelEInvoice(payload, session.token);
    await saveComplianceInvoiceChange(businessId, invoiceRecord.number, {
      einvoiceStatus: 'CNL',
      einvoiceCancelledAt: new Date(),
      einvoiceCancelReason: String(payload.reason),
      einvoiceCancelRemarks: String(payload.remarks ?? ''),
    });
    return reply.code(200).send(result);
  } catch (err: any) {
    return reply.code(400).send({ error: err?.message || 'E-Invoice cancellation failed' });
  }
});

// E-Way Bill Generation (NIC Standard Form EWB-01 via Sandbox.co.in / Compliance Engine)
app.post('/api/v1/ewaybill/generate', async (request, reply) => {
  if (config.nodeEnv !== 'test' && (!config.sandbox.apiKey || !config.sandbox.apiSecret)) {
    return reply.code(503).send({ error: 'Sandbox provider credentials are not configured on the backend', code: 'SANDBOX_NOT_CONFIGURED' });
  }
  const payload = request.body as any;
  if (!payload) {
    return reply.code(400).send({ error: 'Missing payload for E-Way Bill' });
  }

  const businessId = await getAuthorizedBusinessId(request, reply, payload.businessId);
  if (!businessId) return;

  const invoiceRecord = await prisma.invoice.findFirst({ where: { businessId, number: payload.invoiceNumber } });
  if (!invoiceRecord) return reply.code(404).send({ error: 'Invoice was not found in this business', code: 'INVOICE_NOT_FOUND' });
  if (invoiceRecord.ewbNo && invoiceRecord.ewbStatus !== 'CNL') return reply.code(409).send({ error: 'An active e-way bill already exists for this invoice', code: 'EWB_ALREADY_EXISTS' });
  if ((invoiceRecord.status ?? '').toLowerCase() === 'cancelled') return reply.code(409).send({ error: 'A cancelled bill cannot get an e-way bill', code: 'INVOICE_CANCELLED' });

  const status = await getBusinessSubscriptionStatus(businessId, prisma, { planOnly: true });
  if (!status.plan.features.eWayBill) {
    return reply.code(403).send({
      error: 'E-Way Bill generation requires Silver plan or above',
      code: 'TIER_UPGRADE_REQUIRED',
      requiredTier: 'silver',
    });
  }

  // Monthly quota check: Silver allows 10/month, Gold is unlimited (-1)
  const ewbLimit = status.plan.limits.eWayBillsPerMonth;
  if (ewbLimit !== -1) {
    const startOfMonth = new Date();
    startOfMonth.setDate(1);
    startOfMonth.setHours(0, 0, 0, 0);

    // Counted by when each e-way bill was generated (an older bill can get
    // its e-way bill this month). The bill-based count covers e-way bills made
    // before generations were recorded; the higher of the two is used.
    const [generatedThisMonth, billsWithEwb] = await Promise.all([
      prisma.auditLog.count({
        where: { businessId, action: 'ewaybill_generate', createdAt: { gte: startOfMonth } },
      }),
      prisma.invoice.count({
        where: { businessId, ewbNo: { not: null }, createdAt: { gte: startOfMonth } },
      }),
    ]);
    const monthEwbCount = Math.max(generatedThisMonth, billsWithEwb);

    if (monthEwbCount >= ewbLimit) {
      return reply.code(403).send({
        error: `Monthly E-Way Bill limit of ${ewbLimit} reached for your plan. Please upgrade to Gold for unlimited E-Way Bills.`,
        code: 'EWAY_BILL_LIMIT_EXCEEDED',
        limit: ewbLimit,
        used: monthEwbCount,
      });
    }
  }

  // Addresses, goods lines and amounts from the server's own records; transport details from the request.
  const ewbRecords = await complianceRecords(invoiceRecord);
  const ewb = fillEWayBillInput({ payload, invoice: invoiceRecord, ...ewbRecords });
  // An invoice with an active e-invoice gets its e-way bill from the IRN (the portal
  // refuses a separate e-way bill for e-invoiced B2B bills).
  if (invoiceRecord.irn && invoiceRecord.einvoiceStatus !== 'CNL') ewb.request.irn = invoiceRecord.irn;
  if (ewb.missing.length) {
    return reply.code(422).send({ error: missingMessage('e-way bill', ewb.missing), code: 'DETAILS_MISSING', missing: ewb.missing });
  }

  const session = await resolveTaxpayerSessionToken(businessId, payload, ewb.request.irn ? 'einvoice' : 'ewb');
  if (session.error) {
    return reply.code(400).send({ error: session.error, code: session.code });
  }

  try {
    const result = await sandboxService.generateEWayBill(ewb.request, session.token);
    await saveComplianceInvoiceChange(businessId, payload.invoiceNumber, {
      ewbNo: result.ewbNo,
      ewbDate: result.ewbDate,
      ewbValidUntil: result.validUntil,
      ewbStatus: 'ACT',
      ewbCancelledAt: null,
      ewbCancelReason: null,
      ewbCancelRemarks: null,
      vehicleNumber: result.vehicleNo,
      ewbDistanceKm: result.distanceKm,
      ewbTransportMode: ({ '1': 'Road', '2': 'Rail', '3': 'Air', '4': 'Ship' } as Record<string, string>)[String(payload.transportMode ?? '')] ?? payload.transportMode ?? 'Road',
      transporterName: payload.transporterName ?? null,
      transporterId: payload.transporterId ?? null,
      transDocNo: payload.transDocNo ?? null,
    });
    // No actor link: staff sign-ins are not User rows, and a failed link must
    // never stop the generation from being counted.
    await prisma.auditLog.create({
      data: {
        businessId, action: 'ewaybill_generate', entity: 'ewaybill',
        entityId: String(result.ewbNo ?? payload.invoiceNumber ?? ''),
      },
    }).catch((err) => request.log.error({ err }, 'e-way bill generation not recorded for the monthly limit'));
    return reply.code(200).send(result);
  } catch (err: any) {
    return reply.code(400).send({ error: err?.message || 'E-Way Bill generation failed' });
  }
});

// E-Way Bill Cancellation
app.post('/api/v1/ewaybill/cancel', async (request, reply) => {
  if (config.nodeEnv !== 'test' && (!config.sandbox.apiKey || !config.sandbox.apiSecret)) {
    return reply.code(503).send({ error: 'Sandbox provider credentials are not configured on the backend', code: 'SANDBOX_NOT_CONFIGURED' });
  }
  const payload = request.body as any;
  if (!payload?.ewbNo) {
    return reply.code(400).send({ error: 'E-Way Bill Number is required for cancellation' });
  }

  const businessId = await getAuthorizedBusinessId(request, reply, payload.businessId);
  if (!businessId) return;

  const invoiceRecord = await prisma.invoice.findFirst({ where: { businessId, ewbNo: payload.ewbNo } });
  if (!invoiceRecord) return reply.code(404).send({ error: 'The e-way bill does not belong to an invoice in this business', code: 'EWB_NOT_FOUND' });
  if (invoiceRecord.ewbStatus === 'CNL') return reply.code(409).send({ error: 'This e-way bill has already been cancelled', code: 'EWB_ALREADY_CANCELLED' });
  const session = await resolveTaxpayerSessionToken(businessId, payload, 'ewb');
  if (session.error) return reply.code(400).send({ error: session.error, code: session.code });

  try {
    const result = await sandboxService.cancelEWayBill(payload, session.token);
    await saveComplianceInvoiceChange(businessId, invoiceRecord.number, {
      ewbStatus: 'CNL',
      ewbCancelledAt: new Date(),
      ewbCancelReason: String(payload.reason),
      ewbCancelRemarks: String(payload.remarks ?? ''),
    });
    return reply.code(200).send(result);
  } catch (err: any) {
    return reply.code(400).send({ error: err?.message || 'E-Way Bill cancellation failed' });
  }
});

// E-Way Bill Verification (Sandbox.co.in GSP Gateway & statutory validity check)
// Checking an e-way bill asks the government portal, which answers only with the
// business's own e-way bill portal sign-in (NIC login saved in GST settings).
async function verifyEWayBillRoute(request: any, reply: any, rawEwbNo: unknown) {
  if (config.nodeEnv !== 'test' && (!config.sandbox.apiKey || !config.sandbox.apiSecret)) {
    return reply.code(503).send({ error: 'Sandbox provider credentials are not configured on the backend', code: 'SANDBOX_NOT_CONFIGURED' });
  }
  const ewbNo = String(rawEwbNo ?? '').trim();
  if (!ewbNo) {
    return reply.code(400).send({ error: 'E-Way Bill Number is required for verification' });
  }
  const businessId = await getAuthorizedBusinessId(request, reply, (request.body as any)?.businessId);
  if (!businessId) return reply;
  const session = await resolveTaxpayerSessionToken(businessId, request.body ?? {}, 'ewb');
  try {
    const result = await sandboxService.verifyEWayBill(ewbNo, session.token);
    return reply.code(result.valid ? 200 : 400).send(result);
  } catch (err: any) {
    return reply.code(400).send({
      success: false, valid: false, isGenuine: false, ewbNo, status: 'UNKNOWN',
      error: session.error ?? err?.message ?? 'The e-way bill could not be checked',
      code: session.code,
    });
  }
}

app.get('/api/v1/ewaybill/verify/:ewbNo', async (request, reply) =>
  verifyEWayBillRoute(request, reply, (request.params as any)?.ewbNo));

app.post('/api/v1/ewaybill/verify', async (request, reply) =>
  verifyEWayBillRoute(request, reply, (request.body as any)?.ewbNo));


// ==========================================
// Staff sign-in (release 1.0.18)
// ==========================================
// A staff member signs in on their own phone with mobile + PIN. Their token is
// bound to one business, carries their own version (so the owner signing out
// does not sign them out, and removing them or changing their PIN / role does),
// and only reaches syncing, reading their business and GST lookup.

/** What each staff permission lets a staff phone push to the cloud. */
const STAFF_ENTITY_PERMISSION: Record<string, string[]> = {
  invoice: ['sales_create'], invoices: ['sales_create'],
  quotation: ['estimates'], quotations: ['estimates'], txn_quotation: ['estimates'],
  sales_order: ['estimates'], sales_orders: ['estimates'], txn_sales_order: ['estimates'],
  delivery_challan: ['estimates'], delivery_challans: ['estimates'], txn_challan: ['estimates'],
  payment: ['payments_in', 'purchases'], payments: ['payments_in', 'purchases'],
  return: ['returns', 'purchases'], returns: ['returns', 'purchases'], txn_return: ['returns', 'purchases'],
  purchase: ['purchases'], purchases: ['purchases'],
  purchase_order: ['purchases'], purchase_orders: ['purchases'], txn_purchase_order: ['purchases'],
  expense: ['expenses'], expenses: ['expenses'],
  customer: ['parties_manage', 'sales_create'], customers: ['parties_manage', 'sales_create'],
  supplier: ['parties_manage', 'purchases'], suppliers: ['parties_manage', 'purchases'],
  // Sales and purchases change stock, so items come along with them.
  product: ['items_manage', 'sales_create', 'purchases'], products: ['items_manage', 'sales_create', 'purchases'],
  bank_account: ['banking'], bank_accounts: ['banking'],
  cheque: ['banking'], cheques: ['banking'], txn_transfer: ['banking'],
  // 12-hour recycle bin entry: written by whoever was allowed to delete.
  txn_recycle_bin: ['sales_delete', 'parties_delete', 'items_delete', 'purchases_delete', 'staff_manage'],
};

/** Default permissions for each role (kept in step with the app). */
const STAFF_ROLE_DEFAULTS: Record<string, string[]> = {
  admin: ['*'],
  cashier: ['sales_create', 'sales_edit', 'payments_in', 'returns', 'parties_manage', 'reports'],
  salesman: ['sales_create', 'estimates', 'payments_in', 'parties_manage', 'reports'],
  deliveryboy: ['estimates', 'payments_in'],
  accountant: ['sales_edit', 'payments_in', 'purchases', 'expenses', 'parties_manage', 'view_costs',
    'reports', 'financial_reports', 'banking', 'export_data', 'audit'],
  custom: [],
};

function staffPermissionList(role: string, permissions: string | null | undefined): string[] {
  if (permissions) {
    try {
      const parsed = JSON.parse(permissions);
      if (Array.isArray(parsed)) return parsed.map(String);
    } catch { /* fall back to the role */ }
  }
  return STAFF_ROLE_DEFAULTS[String(role).toLowerCase().replace(/[^a-z]/g, '')] ?? [];
}

/** May this staff phone push [entity]? Owner-only data (business profile,
 *  staff list, settings, app lock) never comes from a staff phone. */
const flagSet = (v: unknown) => v === 1 || v === true || v === '1' || v === 'true';

/** The owner's delete switch a removal needs (null: not a removal). A removal is a delete, a cancel, or
 *  an edit that hides the record (customers, suppliers and items are hidden, not erased). */
function deleteSwitchFor(entity: string, op: string, data: Record<string, any>): string | null {
  const lower = entity.toLowerCase();
  const cancelled = flagSet(data.cancelled) || String(data.status ?? '').toLowerCase() === 'cancelled';
  const hidden = flagSet(data.inactive) || data.is_active === 0 || data.is_active === false;
  const removing = op === 'delete' || cancelled;
  if (/^invoices?$/.test(lower)) return removing ? 'sales_delete' : null;
  if (/^(quotations?|txn_quotation|sales_orders?|txn_sales_order|delivery_challans?|txn_challan)$/.test(lower)) return removing ? 'sales_delete' : null;
  if (/^(customers?|suppliers?)$/.test(lower)) return op === 'delete' || hidden ? 'parties_delete' : null;
  if (/^products?$/.test(lower)) return op === 'delete' || hidden ? 'items_delete' : null;
  if (/^(purchases?|purchase_orders?|txn_purchase_order|expenses?)$/.test(lower)) return removing ? 'purchases_delete' : null;
  if (/^payments?$/.test(lower)) {
    if (!removing) return null;
    const out = String(data.type ?? '').toLowerCase() === 'out' || String(data.party_type ?? data.partyType ?? '').toLowerCase() === 'supplier';
    return out ? 'purchases_delete' : 'sales_delete';
  }
  if (/^(returns?|txn_return)$/.test(lower)) {
    if (!removing) return null;
    return String(data.party_type ?? data.partyType ?? '').toLowerCase() === 'supplier' ? 'purchases_delete' : 'sales_delete';
  }
  return null;
}

function staffMaySync(user: any, entity: string, op: string, payload?: string | null): boolean {
  const perms: string[] = Array.isArray(user?.permissions) ? user.permissions : [];
  if (perms.includes('*')) {
    // Admin: everything except who has access to the business.
    return !/^(staff|staff_member|staff_members|txn_app_lock)$/i.test(entity);
  }
  const needed = STAFF_ENTITY_PERMISSION[entity.toLowerCase()];
  if (!needed) return false;
  let data: Record<string, any> = {};
  try { const parsed = payload ? JSON.parse(payload) : {}; if (parsed && typeof parsed === 'object') data = parsed; } catch { /* treat as empty */ }
  // Deleting, cancelling or hiding needs the owner's delete switch for that area, not just "may create".
  const deleteSwitch = deleteSwitchFor(entity, op, data);
  if (deleteSwitch) return perms.includes(deleteSwitch);
  return needed.some((p) => perms.includes(p));
}

/** Loads a staff token's identity, or null when it is no longer valid. */
async function resolveStaffUser(payload: Record<string, any>) {
  if (payload?.kind !== 'staff' || typeof payload.staffId !== 'string') return null;
  const staff = await (prisma as any).staffAccount.findUnique({ where: { id: payload.staffId } });
  if (!staff || !staff.isActive) return null;
  const presented = typeof payload.staffVersion === 'number' ? payload.staffVersion : -1;
  if (presented !== staff.tokenVersion) return null;
  const business = await prisma.business.findUnique({ where: { id: staff.businessId } });
  if (!business) return null;
  return {
    sub: business.ownerId,
    role: 'staff',
    isStaff: true,
    staffId: staff.id,
    staffRole: staff.role,
    businessId: business.id,
    permissions: staffPermissionList(staff.role, staff.permissions),
    email: undefined,
  };
}

function signStaffToken(staff: { id: string; businessId: string; tokenVersion: number }) {
  return signAccessToken({
    kind: 'staff',
    sub: `staff:${staff.id}`,
    staffId: staff.id,
    businessId: staff.businessId,
    staffVersion: staff.tokenVersion,
  });
}

app.post('/api/v1/auth/staff/login', async (request, reply) => {
  const body = request.body as { phone?: string; pin?: string; businessId?: string } | undefined;
  const phone = staffPhoneKey(body?.phone);
  const pin = String(body?.pin ?? '').trim();
  if (phone.length < 10 || !/^\d{4,6}$/.test(pin)) {
    return reply.code(400).send({ error: 'Enter your 10-digit mobile number and 4-digit PIN.' });
  }

  const ip = clientIp(request as any);
  const ipBlock = await otpVerifyLimiter.isBlocked(ip);
  if (ipBlock.blocked) return tooManyRequests(reply, ipBlock.remainingSeconds);
  // 3 wrong PINs for one staff number → that number is locked for 30 minutes.
  const acctKey = `staff:${phone}`;
  const acctBlock = await accountLoginLimiter.isBlocked(acctKey);
  if (acctBlock.blocked) return tooManyRequests(reply, (acctBlock as any).remainingSeconds);

  const staff = await findStaffForLogin(phone, pin, body?.businessId || undefined);
  if (!staff) {
    const ipFail = await otpVerifyLimiter.recordFailure(ip);
    if (ipFail.blocked) return tooManyRequests(reply, ipFail.remainingSeconds);
    const acct = await accountLoginLimiter.recordFailure(acctKey);
    if (acct.blocked) return tooManyRequests(reply, acct.remainingSeconds);
    return reply.code(401).send({
      error: 'Wrong PIN, or this number is not added as staff. Ask the owner to add you in Staff Management.',
      code: 'STAFF_LOGIN_FAILED',
    });
  }
  await accountLoginLimiter.recordSuccess(acctKey);

  const business = await prisma.business.findUnique({ where: { id: staff.businessId } });
  if (!business) {
    return reply.code(404).send({ error: 'This business no longer exists.', code: 'BUSINESS_NOT_FOUND' });
  }
  const now = Date.now();
  const isPaid = business.subscriptionExpiresAt && new Date(business.subscriptionExpiresAt).getTime() > now;
  const isRev = business.phone === '9999999999';
  return reply.send({
    token: signStaffToken(staff),
    staff: {
      id: staff.id,
      localId: staff.localId,
      syncUid: staff.syncUid,
      name: staff.name,
      phone: staff.phone,
      role: staff.role,
      roleTitle: staff.roleTitle,
      permissions: staffPermissionList(staff.role, staff.permissions),
    },
    business: withoutSecrets(!isRev && !isPaid ? { ...business, subscriptionTier: 'free' } : business),
  });
});

app.addHook('preHandler', async (request, reply) => {
  const authHeader = request.headers.authorization;
  const url = request.url.split('?')[0];

  const isAccountDeleteRoute =
    url === '/api/v1/auth/account' && request.method === 'DELETE';
  const isLogoutRoute =
    url === '/api/v1/auth/logout' && request.method === 'POST';

  const isPublicRoute =
    !isAccountDeleteRoute && !isLogoutRoute &&
    (
      url === '/health' || url === '/health/ready' ||
      url === '/api/v1/health' ||
      url.startsWith('/api/v1/auth/') ||
      url.startsWith('/api/v1/gst/') ||
      url.startsWith('/api/v1/ewaybill/verify') ||
      url === '/api/v1/admin/login' ||
      url.startsWith('/admin') ||
      url === '/' ||
      url.startsWith('/public') ||
      url === '/api/v1/subscription/plans' ||
      (url === '/api/v1/subscription/webhook' && request.method === 'POST')
    );

  // Public routes may optionally receive an authenticated user.
  // Never trust the role embedded in an old JWT.
  if (isPublicRoute) {
    if (authHeader?.startsWith('Bearer ')) {
      try {
        const token = authHeader
          .replace(/^Bearer\s+/i, '')
          .replace(/["']/g, '')
          .trim();

        const payload = verifyAccessToken(token);

        const staffUser = await resolveStaffUser(payload);
        if (staffUser) {
          (request as any).user = staffUser;
        } else if (payload.kind !== 'staff' && typeof payload.sub === 'string') {
          const currentUser = await prisma.user.findUnique({
            where: { id: payload.sub },
            select: { id: true, email: true, role: true, tokenVersion: true },
          });

          const presentedVersion = typeof payload.tokenVersion === 'number'
            ? payload.tokenVersion : 0;
          if (currentUser && presentedVersion === currentUser.tokenVersion) {
            (request as any).user = {
              ...payload,
              sub: currentUser.id,
              email: currentUser.email,
              role: currentUser.role,
            };
          }
        }
      } catch {
        // Authentication is optional on public routes.
      }
    }

    return;
  }

  if (!authHeader?.startsWith('Bearer ')) {
    return reply.code(401).send({
      error: 'Missing bearer token',
      code: 'MISSING_TOKEN',
    });
  }

  const token = authHeader
    .replace(/^Bearer\s+/i, '')
    .replace(/["']/g, '')
    .trim();

  if (!token || token === 'null' || token === 'undefined') {
    return reply.code(401).send({
      error: 'Invalid token',
      code: 'INVALID_TOKEN',
    });
  }

  let payload: Record<string, unknown>;

  try {
    payload = verifyAccessToken(token);
  } catch (err: any) {
    if (err?.name === 'TokenExpiredError') {
      return reply.code(401).send({
        error: 'Token expired',
        code: 'TOKEN_EXPIRED',
      });
    }

    return reply.code(401).send({
      error: 'Invalid token',
      code: 'INVALID_TOKEN',
    });
  }

  if (typeof payload.sub !== 'string') {
    return reply.code(401).send({
      error: 'Invalid token payload',
      code: 'INVALID_TOKEN',
    });
  }

  if (payload.kind === 'staff') {
    const staffUser = await resolveStaffUser(payload);
    if (!staffUser) {
      return reply.code(401).send({
        error: 'Your staff access was changed or removed. Please sign in again.',
        code: 'SESSION_REVOKED',
      });
    }
    (request as any).user = staffUser;
    return;
  }

  // Load the current identity and role on every protected request.
  const currentUser = await prisma.user.findUnique({
    where: { id: payload.sub },
    select: { id: true, email: true, role: true, tokenVersion: true },
  });

  if (!currentUser) {
    return reply.code(401).send({
      error: 'User account no longer exists',
      code: 'USER_NOT_FOUND',
    });
  }

  const presentedVersion = typeof payload.tokenVersion === 'number'
    ? payload.tokenVersion : 0;
  if (presentedVersion !== currentUser.tokenVersion) {
    return reply.code(401).send(await revokedSessionBody(currentUser, typeof (payload as any).businessId === "string" ? (payload as any).businessId : null));
  }

  (request as any).user = {
    ...payload,
    sub: currentUser.id,
    email: currentUser.email,
    role: currentUser.role,
  };
});

// Staff tokens reach only what a staff phone needs. Everything else (business
// profile, plans and payments, backups, account, admin) is the owner's.
app.addHook('preHandler', async (request, reply) => {
  const user = (request as any).user;
  if (!user?.isStaff) return;
  const url = request.url.split('?')[0];
  const method = request.method;
  const allowed =
    (url === '/api/v1/sync/push' && method === 'POST') ||
    (url === '/api/v1/sync/operation' && method === 'GET') ||
    (url === '/api/v1/sync/pull' && method === 'GET') ||
    (url === '/api/v1/sync/invoice-series' && method === 'POST') ||
    url.startsWith('/api/v1/invoice-numbers/') ||
    (url === '/api/v1/sync/device-status' && method === 'POST') ||
    (url === '/api/v1/sync/devices' && method === 'GET') ||
    (url === '/api/v1/businesses' && method === 'GET') ||
    (url.startsWith('/api/v1/subscription') && method === 'GET') ||
    url.startsWith('/api/v1/gst/') ||
    url.startsWith('/api/v1/ewaybill/verify') ||
    url.startsWith('/api/v1/auth/staff/') ||
    url === '/api/v1/auth/refresh' ||
    url === '/api/v1/auth/logout' ||
    url === '/health' || url === '/health/ready' || url === '/api/v1/health';
  if (!allowed) {
    return reply.code(403).send({
      error: 'Only the business owner can do this.',
      code: 'STAFF_NOT_ALLOWED',
    });
  }
});

// Billket on a computer / in a browser needs Gold or higher. The app sends
// X-Client-Platform; Free, Starter and Silver businesses get 403 there for everything
// except signing in, reading their business and plan, and buying a plan.
const DESKTOP_PLATFORMS = new Set(['windows', 'macos', 'linux', 'web']);
app.addHook('preHandler', async (request, reply) => {
  const platform = String(request.headers['x-client-platform'] ?? '').toLowerCase();
  if (!DESKTOP_PLATFORMS.has(platform)) return;
  const user = (request as any).user;
  if (!user?.sub || user.role === 'admin' || user.role === 'superadmin') return;
  const url = request.url.split('?')[0];
  if (
    !url.startsWith('/api/v1/') ||
    url.startsWith('/api/v1/auth/') ||
    url.startsWith('/api/v1/subscription') ||
    url === '/api/v1/businesses' ||
    url === '/api/v1/health'
  ) return;

  const headerBiz = String(request.headers['x-business-id'] ?? '').trim();
  const biz =
    (headerBiz && !/^\d+$/.test(headerBiz)
      ? await prisma.business.findFirst({ where: { id: headerBiz, ownerId: user.sub } })
      : null) ?? (await prisma.business.findFirst({ where: { ownerId: user.sub }, orderBy: { createdAt: 'asc' } }));
  if (!biz || isLockExempt(biz.phone)) return;
  const status = await getBusinessSubscriptionStatus(biz.id, prisma, { planOnly: true });
  if (!status.plan.features.windowsDesktop) {
    return reply.code(403).send({
      error: 'Billket on computer needs the Gold plan or higher. Use the phone app, or upgrade.',
      code: 'DESKTOP_PLAN_REQUIRED',
    });
  }
});


// Revoke all active sessions for the authenticated user.
app.post('/api/v1/auth/logout', async (request, reply) => {
  const user = (request as any).user;
  if (!user?.sub) {
    return reply.code(401).send({ error: 'Authentication required' });
  }

  // A staff member signing out must never sign the owner out (user.sub of a
  // staff token is the owner): only this phone forgets the staff token.
  if (user.isStaff) {
    return reply.send({ success: true, message: 'Signed out.' });
  }

  await prisma.user.update({
    where: { id: user.sub },
    data: { tokenVersion: { increment: 1 } },
  });

  return reply.send({
    success: true,
    message: 'All sessions have been revoked. Sign in again to continue.',
  });
});


// Businesses
app.get('/api/v1/businesses', async (request) => {
  const user = (request as any).user;
  const businesses = await prisma.business.findMany({
    where: user.isStaff ? { id: user.businessId } : { ownerId: user.sub },
  });
  const isReviewer = user.email === 'playstore.test@billapp.in';
  const now = Date.now();
  return businesses.map((b) => {
    const isRev = isReviewer || b.phone === '9999999999';
    const isPaid = b.subscriptionExpiresAt && new Date(b.subscriptionExpiresAt).getTime() > now;
    if (!isRev && !isPaid) {
      return withoutSecrets({ ...b, subscriptionTier: 'free' });
    }
    return withoutSecrets(b);
  });
});

function replyWithQuotaError(reply: any, error: unknown): boolean {
  if (!(error instanceof SubscriptionQuotaExceededError)) return false;

  reply.code(403).send({
    error: error.message,
    code: error.code,
    resource: error.resource,
    used: error.used,
    limit: error.limit,
    tier: error.tier,
    upgradeRequired: true,
  });
  return true;
}

app.post('/api/v1/businesses', async (request, reply) => {
  const parsed = businessSchema.safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid business payload', details: parsed.error.issues });
  }

  const user = (request as any).user;
  
  // If user already has an existing business with default/placeholder name, update it instead of creating duplicates
  const existingBizList = await prisma.business.findMany({
    where: { ownerId: user.sub },
  });

  // A placeholder made at sign-up is reused only while it is still empty: one
  // that already holds records is another business and is never overwritten.
  let placeholderBiz = existingBizList.find(
    (b) => !b.gstin && (b.name.includes("'s Business") || b.name.startsWith('User '))
  );
  if (placeholderBiz) {
    const [records, invoices] = await Promise.all([
      prisma.syncQueueItem.count({ where: { businessId: placeholderBiz.id } }),
      prisma.invoice.count({ where: { businessId: placeholderBiz.id } }),
    ]);
    if (records > 0 || invoices > 0) placeholderBiz = undefined;
  }

  if (placeholderBiz) {
    const updated = await prisma.business.update({
      where: { id: placeholderBiz.id },
      data: parsed.data,
    });
    return reply.code(201).send(withoutSecrets(updated));
  }

  try {
    await assertBusinessCreationQuotaAvailable(user.sub);
  } catch (error) {
    if (replyWithQuotaError(reply, error)) return;
    throw error;
  }

  const business = await prisma.business.create({
    data: {
      ...parsed.data,
      ownerId: user.sub,
      subscriptionTier: 'free',
      subscriptionStatus: 'active',
      subscriptionExpiresAt: null,
    },
  });
  return reply.code(201).send(withoutSecrets(business));
});

app.patch('/api/v1/businesses/:id', async (request, reply) => {
  const user = (request as any).user;
  const { id } = request.params as { id: string };
  const parsed = businessSchema.partial().safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid business payload', details: parsed.error.issues });
  }

  const existing = await prisma.business.findFirst({
    where: { id, ownerId: user.sub },
  });
  if (!existing) {
    return reply.code(404).send({ error: 'Business not found or access denied' });
  }

  const updated = await prisma.business.update({
    where: { id },
    data: parsed.data,
  });
  return reply.code(200).send(withoutSecrets(updated));
});

app.put('/api/v1/businesses/:id', async (request, reply) => {
  const user = (request as any).user;
  const { id } = request.params as { id: string };
  const parsed = businessSchema.partial().safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid business payload', details: parsed.error.issues });
  }

  const existing = await prisma.business.findFirst({
    where: { id, ownerId: user.sub },
  });
  if (!existing) {
    return reply.code(404).send({ error: 'Business not found or access denied' });
  }

  const updated = await prisma.business.update({
    where: { id },
    data: parsed.data,
  });
  return reply.code(200).send(withoutSecrets(updated));
});

// Reports, built on the server (see services/reportRoutes.ts)
registerReportRoutes(app, (request, reply) => getAuthorizedBusinessId(request, reply));
registerListRoutes(app, (request, reply) => getAuthorizedBusinessId(request, reply));
registerCalcRoutes(app, (request, reply) => getAuthorizedBusinessId(request, reply));
registerInvoiceNumberRoutes(app, (request, reply) => getAuthorizedBusinessId(request, reply));

// Customers
app.get('/api/v1/customers', async (request, reply) => {
  const businessId = await getAuthorizedBusinessId(request, reply);
  if (!businessId) return;
  // Parties deleted on a phone stay on record for old bills, but are left out here, as on the phones.
  const [rows, hidden] = await Promise.all([prisma.customer.findMany({ where: { businessId } }), hiddenPartyUids(businessId)]);
  return rows.filter((row) => !hidden.has(refUid(businessId, row)));
});

app.post('/api/v1/customers', async (request, reply) => {
  const parsed = customerSchema.safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid customer payload' });
  }

  const businessId = await getAuthorizedBusinessId(request, reply, parsed.data.businessId);
  if (!businessId) return;

  try {
    await assertBusinessQuotaAvailable(businessId, 'customers');
  } catch (error) {
    if (replyWithQuotaError(reply, error)) return;
    throw error;
  }

  const customer = await prisma.customer.create({
    data: { ...parsed.data, businessId },
  });
  return reply.code(201).send(customer);
});

// Suppliers
app.get('/api/v1/suppliers', async (request, reply) => {
  const businessId = await getAuthorizedBusinessId(request, reply);
  if (!businessId) return;
  // Parties deleted on a phone stay on record for old bills, but are left out here, as on the phones.
  const [rows, hidden] = await Promise.all([prisma.supplier.findMany({ where: { businessId } }), hiddenPartyUids(businessId)]);
  return rows.filter((row) => !hidden.has(refUid(businessId, row)));
});

app.post('/api/v1/suppliers', async (request, reply) => {
  const parsed = supplierSchema.safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid supplier payload' });
  }

  const businessId = await getAuthorizedBusinessId(request, reply, parsed.data.businessId);
  if (!businessId) return;

  try {
    await assertBusinessQuotaAvailable(businessId, 'suppliers');
  } catch (error) {
    if (replyWithQuotaError(reply, error)) return;
    throw error;
  }

  const supplier = await prisma.supplier.create({
    data: { ...parsed.data, businessId },
  });
  return reply.code(201).send(supplier);
});

// Products
app.get('/api/v1/products', async (request, reply) => {
  const businessId = await getAuthorizedBusinessId(request, reply);
  if (!businessId) return;
  return await prisma.product.findMany({
    where: { businessId },
  });
});

app.post('/api/v1/products', async (request, reply) => {
  const parsed = productSchema.safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid product payload' });
  }

  const businessId = await getAuthorizedBusinessId(request, reply, parsed.data.businessId);
  if (!businessId) return;

  try {
    await assertBusinessQuotaAvailable(businessId, 'products');
  } catch (error) {
    if (replyWithQuotaError(reply, error)) return;
    throw error;
  }

  if (parsed.data.barcodeEnabled || (parsed.data.barcode && parsed.data.barcode.trim().length > 0)) {
    const status = await getBusinessSubscriptionStatus(businessId, prisma, { planOnly: true });
    if (!status.plan.features.barcode) {
      return reply.code(403).send({
        error: 'Barcode management requires Silver plan or above',
        code: 'TIER_UPGRADE_REQUIRED',
        feature: 'barcode',
        requiredTier: 'silver',
      });
    }
  }

  const product = await prisma.product.create({
    data: { ...parsed.data, businessId },
  });
  return reply.code(201).send(product);
});

// Invoices
app.get('/api/v1/invoices', async (request, reply) => {
  const businessId = await getAuthorizedBusinessId(request, reply);
  if (!businessId) return;
  return await prisma.invoice.findMany({
    where: { businessId },
    include: { items: true },
  });
});

app.post('/api/v1/invoices', async (request, reply) => {
  const parsed = invoiceSchema.safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid invoice payload' });
  }

  const businessId = await getAuthorizedBusinessId(request, reply, parsed.data.businessId);
  if (!businessId) return;

  if (!(await validateBusinessReferences(businessId, [
      { model: 'customer', id: parsed.data.customerId },
      ...parsed.data.items.map((item) => ({
        model: 'product' as const,
        id: item.productId,
      })),
    ], reply))) return;

  try {
    await assertBusinessQuotaAvailable(businessId, 'invoices');
  } catch (error) {
    if (replyWithQuotaError(reply, error)) return;
    throw error;
  }

  const totals = calculateInvoiceTotals(parsed.data.items);

  const invoice = await prisma.invoice.create({
    data: {
      businessId,
      number: parsed.data.number,
      customerId: parsed.data.customerId,
      customerName: parsed.data.customerName,
      date: new Date(parsed.data.date),
      dueDate: parsed.data.dueDate ? new Date(parsed.data.dueDate) : undefined,
      subtotal: totals.subtotal,
      discount: totals.discount,
      tax: totals.tax,
      total: totals.total,
      status: 'Finalized',
      items: {
        create: parsed.data.items.map((item) => {
          const lineTotal = item.quantity * item.price;
          const taxable = Math.max(lineTotal - item.discount, 0);
          const tax = (taxable * item.gstRate) / 100;
          return {
            productId: item.productId,
            name: item.name,
            hsn: item.hsn,
            quantity: item.quantity,
            price: item.price,
            gstRate: item.gstRate,
            discount: item.discount,
            taxable,
            tax,
          };
        }),
      },
    },
    include: { items: true },
  });

  return reply.code(201).send(invoice);
});

// Quotations
app.get('/api/v1/quotations', async (request, reply) => {
  const businessId = await getAuthorizedBusinessId(request, reply);
  if (!businessId) return;
  return await prisma.quotation.findMany({
    where: { businessId },
    include: { items: true },
  });
});

app.post('/api/v1/quotations', async (request, reply) => {
  const parsed = quotationSchema.safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid quotation payload' });
  }

  const businessId = await getAuthorizedBusinessId(request, reply, parsed.data.businessId);
  if (!businessId) return;

  if (!(await validateBusinessReferences(businessId, [
      { model: 'customer', id: parsed.data.customerId },
      ...parsed.data.items.map((item) => ({
        model: 'product' as const,
        id: item.productId,
      })),
    ], reply))) return;

  const quotation = await prisma.quotation.create({
    data: {
      businessId,
      number: parsed.data.number,
      customerId: parsed.data.customerId,
      customerName: parsed.data.customerName,
      date: new Date(parsed.data.date),
      expiryDate: parsed.data.expiryDate ? new Date(parsed.data.expiryDate) : undefined,
      subtotal: parsed.data.subtotal,
      discount: parsed.data.discount,
      taxable: parsed.data.taxable,
      cgst: parsed.data.cgst,
      sgst: parsed.data.sgst,
      igst: parsed.data.igst,
      total: parsed.data.total,
      notes: parsed.data.notes,
      items: {
        create: parsed.data.items.map((it) => ({
          productId: it.productId,
          name: it.name,
          hsn: it.hsn,
          gstRate: it.gstRate,
          quantity: it.quantity,
          price: it.price,
          discount: it.discount,
          taxable: it.taxable,
          tax: it.tax,
        })),
      },
    },
    include: { items: true },
  });

  return reply.code(201).send(quotation);
});

// Sales Orders
app.get('/api/v1/orders', async (request, reply) => {
  const businessId = await getAuthorizedBusinessId(request, reply);
  if (!businessId) return;
  return await prisma.salesOrder.findMany({
    where: { businessId },
    include: { items: true },
  });
});

app.post('/api/v1/orders', async (request, reply) => {
  const parsed = salesOrderSchema.safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid sales order payload' });
  }

  const businessId = await getAuthorizedBusinessId(request, reply, parsed.data.businessId);
  if (!businessId) return;

  if (!(await validateBusinessReferences(businessId, [
      { model: 'customer', id: parsed.data.customerId },
      ...parsed.data.items.map((item) => ({
        model: 'product' as const,
        id: item.productId,
      })),
    ], reply))) return;

  const order = await prisma.salesOrder.create({
    data: {
      businessId,
      number: parsed.data.number,
      customerId: parsed.data.customerId,
      customerName: parsed.data.customerName,
      date: new Date(parsed.data.date),
      dueDate: parsed.data.dueDate ? new Date(parsed.data.dueDate) : undefined,
      total: parsed.data.total,
      notes: parsed.data.notes,
      items: {
        create: parsed.data.items.map((it) => ({
          productId: it.productId,
          name: it.name,
          quantity: it.quantity,
          price: it.price,
        })),
      },
    },
    include: { items: true },
  });

  return reply.code(201).send(order);
});

// Purchase Orders
app.get('/api/v1/purchase-orders', async (request, reply) => {
  const businessId = await getAuthorizedBusinessId(request, reply);
  if (!businessId) return;
  return await prisma.purchaseOrder.findMany({
    where: { businessId },
    include: { items: true },
  });
});

app.post('/api/v1/purchase-orders', async (request, reply) => {
  const parsed = purchaseOrderSchema.safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid purchase order payload' });
  }

  const businessId = await getAuthorizedBusinessId(request, reply, parsed.data.businessId);
  if (!businessId) return;

  if (!(await validateBusinessReferences(businessId, [
      { model: 'supplier', id: parsed.data.supplierId },
      ...parsed.data.items.map((item) => ({
        model: 'product' as const,
        id: item.productId,
      })),
    ], reply))) return;

  const po = await prisma.purchaseOrder.create({
    data: {
      businessId,
      number: parsed.data.number,
      supplierId: parsed.data.supplierId,
      supplierName: parsed.data.supplierName,
      date: new Date(parsed.data.date),
      expectedDate: parsed.data.expectedDate ? new Date(parsed.data.expectedDate) : undefined,
      total: parsed.data.total,
      notes: parsed.data.notes,
      items: {
        create: parsed.data.items.map((it) => ({
          productId: it.productId,
          name: it.name,
          quantity: it.quantity,
          price: it.price,
        })),
      },
    },
    include: { items: true },
  });

  return reply.code(201).send(po);
});

// Delivery Challans
app.get('/api/v1/challans', async (request, reply) => {
  const businessId = await getAuthorizedBusinessId(request, reply);
  if (!businessId) return;
  return await prisma.deliveryChallan.findMany({
    where: { businessId },
    include: { items: true },
  });
});

app.post('/api/v1/challans', async (request, reply) => {
  const parsed = deliveryChallanSchema.safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid delivery challan payload' });
  }

  const businessId = await getAuthorizedBusinessId(request, reply, parsed.data.businessId);
  if (!businessId) return;

  if (!(await validateBusinessReferences(businessId, [
      { model: 'customer', id: parsed.data.customerId },
      ...parsed.data.items.map((item) => ({
        model: 'product' as const,
        id: item.productId,
      })),
    ], reply))) return;

  const challan = await prisma.deliveryChallan.create({
    data: {
      businessId,
      number: parsed.data.number,
      customerId: parsed.data.customerId,
      customerName: parsed.data.customerName,
      date: new Date(parsed.data.date),
      address: parsed.data.address,
      transportDetails: parsed.data.transportDetails,
      items: {
        create: parsed.data.items.map((it) => ({
          productId: it.productId,
          name: it.name,
          quantity: it.quantity,
        })),
      },
    },
    include: { items: true },
  });

  return reply.code(201).send(challan);
});

// Returns
app.get('/api/v1/returns', async (request, reply) => {
  const businessId = await getAuthorizedBusinessId(request, reply);
  if (!businessId) return;
  return await prisma.return.findMany({
    where: { businessId },
    include: { items: true },
  });
});

app.post('/api/v1/returns', async (request, reply) => {
  const parsed = returnSchema.safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid return payload' });
  }

  const businessId = await getAuthorizedBusinessId(request, reply, parsed.data.businessId);
  if (!businessId) return;

  if (!(await validateBusinessReferences(businessId, [
      { model: 'invoice', id: parsed.data.invoiceId },
      partyBusinessReference(parsed.data.partyType, parsed.data.partyId),
      ...parsed.data.items.map((item) => ({
        model: 'product' as const,
        id: item.productId,
      })),
    ], reply))) return;

  const ret = await prisma.return.create({
    data: {
      businessId,
      number: parsed.data.number,
      invoiceId: parsed.data.invoiceId,
      partyId: parsed.data.partyId,
      partyName: parsed.data.partyName,
      partyType: parsed.data.partyType,
      date: new Date(parsed.data.date),
      subtotal: parsed.data.subtotal,
      taxable: parsed.data.taxable,
      tax: parsed.data.tax,
      total: parsed.data.total,
      reason: parsed.data.reason,
      items: {
        create: parsed.data.items.map((it) => ({
          productId: it.productId,
          name: it.name,
          hsn: it.hsn,
          gstRate: it.gstRate,
          quantity: it.quantity,
          price: it.price,
          taxable: it.taxable,
          tax: it.tax,
        })),
      },
    },
    include: { items: true },
  });

  return reply.code(201).send(ret);
});

// Payments
app.get('/api/v1/payments', async (request, reply) => {
  const businessId = await getAuthorizedBusinessId(request, reply);
  if (!businessId) return;
  return await prisma.payment.findMany({
    where: { businessId },
  });
});

app.post('/api/v1/payments', async (request, reply) => {
  const parsed = paymentSchema.safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid payment payload' });
  }

  const businessId = await getAuthorizedBusinessId(request, reply, parsed.data.businessId);
  if (!businessId) return;

  if (!(await validateBusinessReferences(businessId, [
      { model: 'invoice', id: parsed.data.invoiceId },
      partyBusinessReference(parsed.data.partyType, parsed.data.partyId),
    ], reply))) return;

  const payment = await prisma.payment.create({
    data: {
      ...parsed.data,
      businessId,
      date: new Date(parsed.data.date),
    },
  });
  return reply.code(201).send(payment);
});

// Expenses
app.get('/api/v1/expenses', async (request, reply) => {
  const businessId = await getAuthorizedBusinessId(request, reply);
  if (!businessId) return;
  return await prisma.expense.findMany({
    where: { businessId },
  });
});

app.post('/api/v1/expenses', async (request, reply) => {
  const parsed = expenseSchema.safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid expense payload' });
  }

  const businessId = await getAuthorizedBusinessId(request, reply, parsed.data.businessId);
  if (!businessId) return;

  if (parsed.data.category.trim().toLowerCase() === 'purchase') {
    try {
      await assertBusinessQuotaAvailable(businessId, 'purchases');
    } catch (error) {
      if (replyWithQuotaError(reply, error)) return;
      throw error;
    }
  }

  const expense = await prisma.expense.create({
    data: {
      ...parsed.data,
      businessId,
      date: new Date(parsed.data.date),
    },
  });
  return reply.code(201).send(expense);
});

// Bank Accounts
app.get('/api/v1/bank-accounts', async (request, reply) => {
  const businessId = await getAuthorizedBusinessId(request, reply);
  if (!businessId) return;
  return await prisma.bankAccount.findMany({
    where: { businessId },
  });
});

app.post('/api/v1/bank-accounts', async (request, reply) => {
  const parsed = bankAccountSchema.safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid bank account payload' });
  }

  const businessId = await getAuthorizedBusinessId(request, reply, parsed.data.businessId);
  if (!businessId) return;

  const account = await prisma.bankAccount.create({
    data: { ...parsed.data, businessId },
  });
  return reply.code(201).send(account);
});

// Cheques
app.get('/api/v1/cheques', async (request, reply) => {
  const businessId = await getAuthorizedBusinessId(request, reply);
  if (!businessId) return;
  return await prisma.cheque.findMany({
    where: { businessId },
  });
});

app.post('/api/v1/cheques', async (request, reply) => {
  const parsed = chequeSchema.safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid cheque payload' });
  }

  const businessId = await getAuthorizedBusinessId(request, reply, parsed.data.businessId);
  if (!businessId) return;

  if (!(await validateBusinessReferences(businessId, [
      { model: 'bankAccount', id: parsed.data.bankAccountId },
      partyBusinessReference(parsed.data.partyType, parsed.data.partyId),
    ], reply))) return;

  const cheque = await prisma.cheque.create({
    data: {
      ...parsed.data,
      businessId,
      date: new Date(parsed.data.date),
      clearingDate: parsed.data.clearingDate ? new Date(parsed.data.clearingDate) : undefined,
    },
  });
  return reply.code(201).send(cheque);
});

// Ledger
app.get('/api/v1/ledger', async (request, reply) => {
  const businessId = await getAuthorizedBusinessId(request, reply);
  if (!businessId) return;
  return await prisma.ledgerEntry.findMany({
    where: { businessId },
    orderBy: { date: 'asc' },
  });
});

async function resolveBusinessIdForSync(request: any, rawBusinessId?: string | null): Promise<string> {
  const user = (request as any).user;
  if (!user?.sub) {
    throw new Error('UNAUTHORIZED');
  }

  // Staff: only ever their own business.
  if (user.isStaff) {
    const raw = String(rawBusinessId ?? '').trim();
    if (raw && !/^\d+$/.test(raw) && raw !== 'null' && raw !== 'undefined' && raw !== user.businessId) {
      throw new Error('ACCESS_DENIED_TO_BUSINESS');
    }
    return user.businessId;
  }

  const isAdmin = user.role === 'admin' || user.role === 'superadmin';

  // 1. If rawBusinessId is provided and is a valid non-numeric CUID
  if (rawBusinessId && !/^\d+$/.test(rawBusinessId) && rawBusinessId !== 'null' && rawBusinessId !== 'undefined') {
    const trimmed = rawBusinessId.trim();
    if (isAdmin) {
      const exists = await prisma.business.findUnique({ where: { id: trimmed } });
      if (exists) return exists.id;
    } else {
      const owned = await prisma.business.findFirst({
        where: { id: trimmed, ownerId: user.sub },
      });
      if (owned) return owned.id;

      // If business exists but belongs to another user, reject unauthorized cross-tenant sync!
      const anyBiz = await prisma.business.findUnique({ where: { id: trimmed } });
      if (anyBiz) {
        throw new Error('ACCESS_DENIED_TO_BUSINESS');
      }
      // The phone named a business that does not exist: never redirect its
      // records into some other business of the account.
      throw new Error('BUSINESS_NOT_FOUND');
    }
  }

  // No business named. With more than one business on the account there is no
  // safe guess (records could land in the wrong business), so the request is
  // refused and the phone keeps its changes until it knows the business.
  if (!isAdmin) {
    const owned = await prisma.business.count({ where: { ownerId: user.sub } });
    if (owned > 1) throw new Error('BUSINESS_REQUIRED');
  }

  // 2. If token payload has businessId
  if (user?.businessId) {
    if (isAdmin) {
      const exists = await prisma.business.findUnique({ where: { id: user.businessId } });
      if (exists) return exists.id;
    } else {
      const owned = await prisma.business.findFirst({
        where: { id: user.businessId, ownerId: user.sub },
      });
      if (owned) return owned.id;
    }
  }

  // 3. User's own businesses in DB
  const dbUser = await prisma.user.findUnique({
    where: { id: user.sub },
    include: { businesses: true },
  });
  if (dbUser?.businesses && dbUser.businesses.length > 0) {
    return dbUser.businesses[0].id;
  }

  // Auto-create for user
  if (dbUser) {
    const created = await prisma.business.create({
      data: {
        name: `${dbUser.name}'s Business`,
        ownerName: dbUser.name,
        email: dbUser.email,
        ownerId: dbUser.id,
        subscriptionTier: 'free',
        subscriptionStatus: 'active',
        subscriptionExpiresAt: null,
      },
    });
    return created.id;
  }

  if (isAdmin) {
    const first = await prisma.business.findFirst();
    if (first) return first.id;
  }

  throw new Error('BUSINESS_NOT_FOUND');
}

/** A staff phone pushed something its permissions do not cover: accepted (so
 *  the phone does not retry forever) but not applied. */
function staffSkips(request: any, item: { entity: string; op?: string; payload?: string | null }): boolean {
  const user = request.user;
  return !!user?.isStaff && !staffMaySync(user, item.entity, item.op ?? 'upsert', item.payload);
}
function skippedRecord(item: { entity: string; entityId: string }, reason = 'STAFF_NOT_ALLOWED'): any {
  return { entity: item.entity, entityId: item.entityId, status: 'skipped', lastError: reason };
}

/** A cancelled bill or purchase stays cancelled (GST). An older upload of it that arrives
 *  later (a phone that was offline, or a retried upload) must not bring it back. Restoring
 *  from Recently deleted makes a new bill on the phone, so it is never refused here. */
async function revivesCancelled(businessId: string, item: { entity: string; entityId: string; op?: string; payload?: string | null }): Promise<boolean> {
  const entity = item.entity.toLowerCase();
  if (item.op === 'delete') return false;
  let data: Record<string, any> = {};
  try { const p = item.payload ? JSON.parse(item.payload) : {}; if (p && typeof p === 'object') data = p; } catch { return false; }
  if (data.cancelled === true || data.cancelled === 1 || String(data.status ?? '').toLowerCase() === 'cancelled') return false;
  const uid = typeof data.uid === 'string' && data.uid ? data.uid : item.entityId;
  if (entity === 'invoice' || entity === 'invoices') {
    const row = await prisma.invoice.findFirst({ where: { businessId, syncUid: uid }, select: { status: true } });
    return String(row?.status ?? '').toLowerCase() === 'cancelled';
  }
  if (entity === 'purchase' || entity === 'purchases') {
    const last = await prisma.syncQueueItem.findFirst({
      where: { businessId, entity: { in: ['purchase', 'purchases'] }, entityId: item.entityId, status: 'synced' },
      orderBy: { createdAt: 'desc' }, select: { op: true },
    });
    return last?.op === 'delete';
  }
  return false;
}

// Sync Push (Batch or Single)
// Plan rules for SAVING to the cloud (the app enforces the same rules; this is
// the server-side guarantee). Free: nothing saved in the cloud. Starter: cloud
// backup, no sync. Silver+: backup and sync. Downloading data already in the
// cloud is never refused, and refusing never deletes anything.
async function refuseIfPlanLacks(reply: any, businessId: string, feature: 'sync' | 'backup'): Promise<boolean> {
  if (await planAllowsCloud(businessId, feature)) return false;
  reply.code(402).send({
    error: feature === 'sync'
      ? 'This business cannot use the cloud right now.'
      : 'Cloud backup and restore are part of the Starter plan and above. Your data is safe on your phone.',
    code: 'PLAN_REQUIRED',
    feature,
    requiredTier: feature === 'sync' ? 'silver' : 'starter',
  });
  return true;
}

// A sync for an unknown or ambiguous business is refused clearly (the phone
// keeps its changes) instead of failing as a server error.
function businessErrorReply(reply: any, err: any): boolean {
  const msg = String(err?.message ?? '');
  if (msg === 'IDEMPOTENCY_KEY_REUSED') {
    reply.code(409).send({
      error: 'This change was already saved with different details. Reload and make the change again.',
      code: msg,
    });
    return true;
  }
  if (msg === 'BUSINESS_REQUIRED' || msg === 'BUSINESS_NOT_FOUND' || msg === 'ACCESS_DENIED_TO_BUSINESS') {
    reply.code(409).send({
      error: msg === 'BUSINESS_REQUIRED'
        ? 'This account has more than one business: the phone must say which business it is syncing.'
        : 'This business is not available to this account.',
      code: msg,
    });
    return true;
  }
  return false;
}

app.post('/api/v1/sync/push', async (request, reply) => {
  try {
    return await handleSyncPush(request, reply);
  } catch (err) {
    if (businessErrorReply(reply, err)) return;
    throw err;
  }
});

// Did a change reach the server? Used after the connection dropped mid-save, so the
// client neither reports a false failure nor saves the same bill twice.
app.get('/api/v1/sync/operation', async (request, reply) => {
  const q = request.query as { businessId?: string; key?: string };
  if (!q?.key || q.key.length > 300) return reply.code(400).send({ error: 'key is required' });
  try {
    const businessId = await resolveBusinessIdForSync(request, q.businessId ?? '');
    return reply.send(await syncOperationStatus(businessId, q.key));
  } catch (err) {
    if (businessErrorReply(reply, err)) return;
    throw err;
  }
});

async function handleSyncPush(request: any, reply: any) {
  const source = liveSourceOf(request);
  const planChecked = new Map<string, boolean>();
  const planRefused = async (bizId: string): Promise<boolean> => {
    if (!planChecked.has(bizId)) planChecked.set(bizId, await planAllowsCloud(bizId, 'sync'));
    return !planChecked.get(bizId);
  };
  const queueItemSchema = z.object({
    businessId: z.string(),
    entity: z.string(),
    entityId: z.string(),
    op: z.enum(['upsert', 'delete', 'create', 'update']).default('upsert'),
    payload: z.string().optional().nullable(),
    idempotencyKey: z.string().optional().nullable(),
  });

  const batchSchema = z.object({
    items: z.array(queueItemSchema).min(1),
  });

  const rawBody = request.body;

  // 1. Direct array payload: [ {...}, {...} ]
  if (Array.isArray(rawBody)) {
    const parsed = z.array(queueItemSchema).safeParse(rawBody);
    if (!parsed.success) {
      return reply.code(400).send({ error: 'Invalid batch sync payload', details: parsed.error.issues });
    }
    const records = [];
    let hasFailure = false;
    let failureMsg = '';
    for (const item of parsed.data) {
      const resolvedBizId = await resolveBusinessIdForSync(request, item.businessId);
      if (await planRefused(resolvedBizId)) return refuseIfPlanLacks(reply, resolvedBizId, 'sync').then(() => reply);
      if (staffSkips(request, item)) { records.push(skippedRecord(item)); continue; }
      if (await revivesCancelled(resolvedBizId, item)) { records.push(skippedRecord(item, 'ALREADY_CANCELLED')); continue; }
      const rec = await enqueueSync({ ...item, businessId: resolvedBizId, source });
      if (rec.status === 'failed') {
        hasFailure = true;
        failureMsg = rec.lastError || `Failed to process sync item for ${rec.entity}:${rec.entityId}`;
      }
      records.push(rec);
    }
    if (hasFailure) {
      return reply.code(422).send({ error: failureMsg, count: records.length, records });
    }
    return reply.code(202).send({ accepted: true, count: records.length, records });
  }

  // 2. Object batch payload: { items: [ {...}, {...} ] }
  const batchParsed = batchSchema.safeParse(rawBody);
  if (batchParsed.success) {
    const records = [];
    let hasFailure = false;
    let failureMsg = '';
    for (const item of batchParsed.data.items) {
      const resolvedBizId = await resolveBusinessIdForSync(request, item.businessId);
      if (await planRefused(resolvedBizId)) return refuseIfPlanLacks(reply, resolvedBizId, 'sync').then(() => reply);
      if (staffSkips(request, item)) { records.push(skippedRecord(item)); continue; }
      if (await revivesCancelled(resolvedBizId, item)) { records.push(skippedRecord(item, 'ALREADY_CANCELLED')); continue; }
      const rec = await enqueueSync({ ...item, businessId: resolvedBizId, source });
      if (rec.status === 'failed') {
        hasFailure = true;
        failureMsg = rec.lastError || `Failed to process sync item for ${rec.entity}:${rec.entityId}`;
      }
      records.push(rec);
    }
    if (hasFailure) {
      return reply.code(422).send({ error: failureMsg, count: records.length, records });
    }
    return reply.code(202).send({ accepted: true, count: records.length, records });
  }

  // 3. Single record payload fallback
  const parsed = queueItemSchema.safeParse(rawBody);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid sync payload', details: parsed.error.issues });
  }

  const resolvedBizId = await resolveBusinessIdForSync(request, parsed.data.businessId);
  if (await refuseIfPlanLacks(reply, resolvedBizId, 'sync')) return reply;
  if (staffSkips(request, parsed.data)) {
    const skipped = skippedRecord(parsed.data);
    return reply.code(202).send({ accepted: true, record: skipped, records: [skipped] });
  }
  if (await revivesCancelled(resolvedBizId, parsed.data)) {
    const skipped = skippedRecord(parsed.data, 'ALREADY_CANCELLED');
    return reply.code(202).send({ accepted: true, record: skipped, records: [skipped] });
  }
  const record = await enqueueSync({
    businessId: resolvedBizId,
    entity: parsed.data.entity,
    entityId: parsed.data.entityId,
    op: parsed.data.op,
    payload: parsed.data.payload ?? null,
    idempotencyKey: parsed.data.idempotencyKey ?? null,
    source,
  });

  if (record.status === 'failed') {
    return reply.code(422).send({ error: record.lastError || `Failed to process sync for ${record.entity}:${record.entityId}`, record, records: [record] });
  }

  return reply.code(202).send({ accepted: true, record, records: [record] });
}


// Sync Pull (Delta cursor)
// Each phone bills in its own series (first phone: INV-0001, others INV-B-0001,
// INV-C-0001 ...). Asked once per phone; the answer never changes for that phone.
app.post('/api/v1/sync/invoice-series', async (request, reply) => {
  const rawBusinessId = String(request.headers['x-business-id'] ?? (request.body as any)?.businessId ?? '');
  let businessId: string;
  try {
    businessId = await resolveBusinessIdForSync(request, rawBusinessId);
  } catch {
    return reply.code(400).send({ error: 'Missing or unresolvable business ID' });
  }
  if (await refuseIfPlanLacks(reply, businessId, 'sync')) return reply;
  const parsed = z.object({ deviceId: z.string().min(8).max(128) }).safeParse(request.body);
  if (!parsed.success) return reply.code(400).send({ error: 'deviceId is required' });
  try {
    const code = await assignInvoiceSeries(businessId, parsed.data.deviceId);
    return reply.send({ code });
  } catch (err) {
    request.log.error({ err }, 'invoice series assignment failed');
    return reply.code(500).send({ error: 'Could not assign an invoice series' });
  }
});

// Each phone reports, while online, how many changes it still has to upload.
// The web and other phones then know to ask for that phone to be connected.
app.post('/api/v1/sync/device-status', async (request, reply) => {
  const rawBusinessId = String(request.headers['x-business-id'] ?? (request.body as any)?.businessId ?? '');
  let businessId: string;
  try {
    businessId = await resolveBusinessIdForSync(request, rawBusinessId);
  } catch {
    return reply.code(400).send({ error: 'Missing or unresolvable business ID' });
  }
  if (await refuseIfPlanLacks(reply, businessId, 'sync')) return reply;
  const parsed = z.object({
    deviceId: z.string().min(8).max(128),
    deviceName: z.string().max(200).optional().nullable(),
    platform: z.string().max(100).optional().nullable(),
    appVersion: z.string().max(100).optional().nullable(),
    pendingCount: z.number().int().min(0).max(10_000_000),
    failedCount: z.number().int().min(0).max(10_000_000).default(0),
    lastError: z.string().max(2000).optional().nullable(),
    oldestPendingAt: z.string().max(64).optional().nullable(),
    appState: z.enum(['active', 'background']).default('active'),
    lastSyncAt: z.string().max(64).optional().nullable(),
  }).safeParse(request.body);
  if (!parsed.success) return reply.code(400).send({ error: 'Invalid device status', details: parsed.error.issues });
  await recordDeviceReport(businessId, parsed.data);
  return reply.send({ ok: true });
});

app.get('/api/v1/sync/devices', async (request, reply) => {
  const rawBusinessId = String(request.headers['x-business-id'] ?? (request.query as any)?.businessId ?? '');
  let businessId: string;
  try {
    businessId = await resolveBusinessIdForSync(request, rawBusinessId);
  } catch {
    return reply.code(400).send({ error: 'Missing or unresolvable business ID' });
  }
  return reply.send({ devices: await listDevices(businessId), serverTime: new Date().toISOString() });
});

/** The id a phone or web tab gives itself for live updates (x-live-client). */
function liveSourceOf(request: any): string | null {
  const raw = String(request.headers['x-live-client'] ?? '').trim();
  return /^[A-Za-z0-9_-]{8,64}$/.test(raw) ? raw : null;
}

// Live updates (Server-Sent Events). The connection only carries "something changed"
// signals; the device then pulls the changes through /sync/pull as usual. It is closed
// after 30 minutes so the device reconnects and its sign-in is checked again.
app.get('/api/v1/sync/live', async (request, reply) => {
  const rawBusinessId = String(request.headers['x-business-id'] ?? (request.query as any)?.businessId ?? '');
  let businessId: string;
  try {
    businessId = await resolveBusinessIdForSync(request, rawBusinessId);
  } catch {
    return reply.code(400).send({ error: 'Missing or unresolvable business ID' });
  }
  const client = liveSourceOf(request);
  const headers: Record<string, any> = {
    ...reply.getHeaders(),
    'content-type': 'text/event-stream; charset=utf-8',
    'cache-control': 'no-cache, no-transform',
    connection: 'keep-alive',
    // Tells nginx not to hold the signals back.
    'x-accel-buffering': 'no',
  };

  let closed = false;
  let ping: NodeJS.Timeout | undefined;
  let maxLife: NodeJS.Timeout | undefined;
  const res = reply.raw;
  const write = (chunk: string) => {
    if (!closed) res.write(chunk);
  };
  const close = () => {
    if (closed) return;
    closed = true;
    if (ping) clearInterval(ping);
    if (maxLife) clearTimeout(maxLife);
    unsubscribe?.();
    try { res.end(); } catch { /* already gone */ }
  };
  const unsubscribe = subscribeLive(
    businessId,
    (event) => write(`event: changes
data: ${JSON.stringify(event)}

`),
    close,
  );

  reply.hijack();
  if (!unsubscribe) {
    res.writeHead(503, { ...headers, 'content-type': 'application/json', 'retry-after': '30' });
    res.end(JSON.stringify({ error: 'Live updates are busy. Try again shortly.' }));
    return;
  }
  res.writeHead(200, headers);
  write(`retry: 5000
event: ready
data: ${JSON.stringify({ at: new Date().toISOString(), client })}

`);
  ping = setInterval(() => write(`: ping

`), 20_000);
  ping.unref?.();
  maxLife = setTimeout(close, 30 * 60_000);
  maxLife.unref?.();
  request.raw.on('close', close);
  res.on('error', close);
});

app.get('/api/v1/sync/pull', async (request, reply) => {
  const rawBusinessId = String(request.headers['x-business-id'] ?? (request.query as any)?.businessId ?? '');
  let businessId: string;
  try {
    businessId = await resolveBusinessIdForSync(request, rawBusinessId);
  } catch (err: any) {
    return reply.code(400).send({ error: 'Missing or unresolvable business ID' });
  }
  // Downloading your own data is allowed on every plan (also after a plan
  // ends): a customer who signs in again months later gets the same data.

  const since = (request.query as any)?.since as string | undefined;
  const limit = Math.min(Number((request.query as any)?.limit ?? 100), 500);

  const result = await pullSyncChanges(businessId, since, limit);
  if ((request as any).user?.isStaff) {
    // Staff phones never receive anyone's PIN.
    for (const change of result.changes as any[]) {
      if (!/^staff/i.test(change.entity) || !change.payload) continue;
      try {
        const data = JSON.parse(change.payload);
        delete data.pin;
        change.payload = JSON.stringify(data);
      } catch { /* leave as is */ }
    }
  }
  return reply.send(result);
});

// ==========================================
// Phase 3: Tenant Cloud Backup & Restore Engine
// ==========================================

// Upload encrypted backup snapshot
app.post('/api/v1/backup/upload', {
  bodyLimit: MAX_BACKUP_UPLOAD_BODY_BYTES,
}, async (request, reply) => {
  const rawBusinessId = String(
    request.headers['x-business-id'] ??
    (request.body as any)?.businessId ??
    (request as any).user?.businessId ??
    ''
  );
  let businessId: string;
  try {
    businessId = await resolveBusinessIdForSync(request, rawBusinessId);
  } catch {
    return reply.code(400).send({ error: 'Missing businessId in request headers or body' });
  }
  if (await refuseIfPlanLacks(reply, businessId, 'backup')) return reply;

  const uploadSchema = z.object({
    base64Data: z.string()
      .min(10, 'Backup data cannot be empty')
      .max(MAX_BACKUP_BASE64_LENGTH, 'Backup exceeds the 50 MB limit'),
    filename: z.string().max(180).optional(),
    checksum: z.string().max(128).optional(),
    deviceName: z.string().max(128).optional(),
    notes: z.string().max(2000).optional(),
  });

  const parsed = uploadSchema.safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid backup upload payload', details: parsed.error.issues });
  }

  const userId = (request as any).user?.sub;

  try {
    const backup = await uploadTenantBackup({
      businessId,
      userId,
      base64Data: parsed.data.base64Data,
      filename: parsed.data.filename,
      checksum: parsed.data.checksum,
      deviceName: parsed.data.deviceName,
      notes: parsed.data.notes,
    });

    return reply.code(201).send({ ok: true, backup });
  } catch (err) {
    if (err instanceof TenantBackupError) {
      return reply.code(err.statusCode).send({ error: err.message });
    }

    request.log.error({ err }, 'Tenant backup upload failed');
    return reply.code(500).send({ error: 'Backup upload failed' });
  }
});

// List tenant backups
app.get('/api/v1/backup/list', async (request, reply) => {
  const rawBusinessId = String(
    request.headers['x-business-id'] ??
    (request.query as any)?.businessId ??
    (request as any).user?.businessId ??
    ''
  );
  let businessId: string;
  try {
    businessId = await resolveBusinessIdForSync(request, rawBusinessId);
  } catch {
    return reply.code(400).send({ error: 'Missing businessId' });
  }
  // Listing / restoring your own existing backups works on every plan.

  try {
    const backups = await listTenantBackups(businessId);
    return reply.send({ ok: true, backups });
  } catch (err) {
    request.log.error({ err }, 'Tenant backup listing failed');
    return reply.code(500).send({ error: 'Could not list backups' });
  }
});

// Download a specific backup snapshot
app.get('/api/v1/backup/download/:id', async (request, reply) => {
  const rawBusinessId = String(
    request.headers['x-business-id'] ??
    (request.query as any)?.businessId ??
    (request as any).user?.businessId ??
    ''
  );
  let businessId: string;
  try {
    businessId = await resolveBusinessIdForSync(request, rawBusinessId);
  } catch {
    return reply.code(400).send({ error: 'Missing or unauthorized businessId' });
  }

  const backupId = (request.params as any).id;
  try {
    const backup = await getTenantBackup(businessId, backupId);
    return reply.send({ ok: true, backup });
  } catch (err) {
    if (err instanceof TenantBackupError) {
      return reply.code(err.statusCode).send({ error: err.message });
    }

    request.log.error({ err }, 'Tenant backup download failed');
    return reply.code(500).send({ error: 'Backup download failed' });
  }
});

// Delete a backup snapshot
app.delete('/api/v1/backup/:id', async (request, reply) => {
  const rawBusinessId = String(
    request.headers['x-business-id'] ??
    (request.query as any)?.businessId ??
    (request as any).user?.businessId ??
    ''
  );
  let businessId: string;
  try {
    businessId = await resolveBusinessIdForSync(request, rawBusinessId);
  } catch {
    return reply.code(400).send({ error: 'Missing or unauthorized businessId' });
  }

  const backupId = (request.params as any).id;

  try {
    const result = await deleteTenantBackup(businessId, backupId);
    return reply.send(result);
  } catch (err) {
    if (err instanceof TenantBackupError) {
      return reply.code(err.statusCode).send({ error: err.message });
    }

    request.log.error({ err }, 'Tenant backup deletion failed');
    return reply.code(500).send({ error: 'Backup deletion failed' });
  }
});

// ==========================================
// Phase 6: Web Admin Panel REST API Suite
// ==========================================

function requireAdminRole(request: any, reply: any): boolean {
  const user = request.user;
  if (!user || (user.role !== 'admin' && user.role !== 'superadmin')) {
    reply.code(403).send({ error: 'Access denied: Requires administrator privileges' });
    return false;
  }
  return true;
}

// Admin Authentication Login
app.post('/api/v1/admin/login', async (request, reply) => {
  const adminIp = clientIp(request as any);

  const blockCheck = await adminLoginLimiter.isBlocked(adminIp);
  if (blockCheck.blocked) {
    return reply.code(429).send({
      error: `Too many failed login attempts. Temporarily locked out for ${blockCheck.remainingSeconds ?? 900} seconds.`,
    });
  }

  const parsed = authLoginSchema.safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid login payload' });
  }

  const adminAcctKey = accountKey(parsed.data.email);
  const adminAcctBlock = await accountLoginLimiter.isBlocked(adminAcctKey);
  if (adminAcctBlock.blocked) {
    return reply.code(429).send({
      error: `Too many failed login attempts. Account temporarily locked for ${adminAcctBlock.remainingSeconds} seconds.`,
    });
  }

  try {
    const result = await loginUser({ ...parsed.data, platform: String(request.headers['x-client-platform'] ?? '') });
    if (result.user.role !== 'admin' && result.user.role !== 'superadmin') {
      await adminLoginLimiter.recordFailure(adminIp);
      return reply.code(403).send({ error: 'Access denied: Requires administrator privileges' });
    }
    await adminLoginLimiter.recordSuccess(adminIp);
    await accountLoginLimiter.recordSuccess(adminAcctKey);
    return reply.send(result);
  } catch (error) {
    const acct = await accountLoginLimiter.recordFailure(adminAcctKey);
    if (acct.blocked) {
      return reply.code(429).send({
        error: `Too many failed login attempts. Account temporarily locked for ${acct.remainingSeconds} seconds.`,
      });
    }
    const res = await adminLoginLimiter.recordFailure(adminIp);
    if (res.blocked) {
      return reply.code(429).send({
        error: `Too many failed login attempts. Account temporarily locked for ${res.remainingSeconds} seconds.`,
      });
    }
    return reply.code(401).send({
      error: `Invalid email or password (${res.remainingAttempts} attempts remaining)`,
    });
  }
});

// Admin Secure Password Change
const changePasswordSchema = z.object({
  currentPassword: z.string().min(1, 'Current password is required'),
  newPassword: z.string().min(8, 'New password must be at least 8 characters long'),
});

app.post('/api/v1/admin/change-password', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const user = (request as any).user;

  const parsed = changePasswordSchema.safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid payload', details: parsed.error.issues });
  }

  const dbUser = await prisma.user.findUnique({ where: { id: user.sub } });
  if (!dbUser) {
    return reply.code(404).send({ error: 'User not found' });
  }

  const valid = await verifyPassword(parsed.data.currentPassword, dbUser.passwordHash);
  if (!valid) {
    return reply.code(401).send({ error: 'Current password does not match' });
  }

  const newHash = await hashPassword(parsed.data.newPassword);
  const updatedUser = await prisma.user.update({
    where: { id: user.sub },
    data: {
      passwordHash: newHash,
      tokenVersion: { increment: 1 },
    },
  });

  await prisma.auditLog.create({
    data: {
      actorId: user.sub,
      action: 'ADMIN_CHANGE_PASSWORD',
      entity: 'User',
      entityId: user.sub,
      after: JSON.stringify({ message: 'Admin password changed securely' }),
    },
  });

  const replacementToken = signAccessToken({
    sub: updatedUser.id,
    email: updatedUser.email,
    role: updatedUser.role,
    businessId: user.businessId,
    tokenVersion: updatedUser.tokenVersion,
  });

  return reply.send({
    success: true,
    message: 'Password changed successfully. Other sessions have been revoked.',
    token: replacementToken,
  });
});

// Admin Self Profile
app.get('/api/v1/admin/me', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const user = (request as any).user;
  const dbUser = await prisma.user.findUnique({
    where: { id: user.sub },
    select: { id: true, name: true, email: true, role: true, createdAt: true },
  });
  return reply.send(dbUser);
});

// Admin Overview Metrics
app.get('/api/v1/admin/overview', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const overview = await getAdminOverview();
  return reply.send(overview);
});

// Businesses Oversight
app.get('/api/v1/admin/businesses', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const search = (request.query as any)?.search as string | undefined;
  const list = await listAdminBusinesses(search);
  return reply.send(list);
});

app.get('/api/v1/admin/businesses/:id', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const { id } = request.params as { id: string };
  const detail = await getAdminBusinessDetail(id);
  if (!detail) {
    return reply.code(404).send({ error: 'Business not found' });
  }
  return reply.send(detail);
});

// Subscription & License Gate
// ── Subscribers, payments and invoices (admin panel) ──────────────────────────
const subscriberQuerySchema = z.object({
  q: z.string().max(80).optional(),
  tier: z.string().max(30).optional(),
  pay: z.enum(['free', 'paid', 'expired']).optional(),
  hasGst: z.enum(['1', 'true']).optional(),
  limit: z.coerce.number().int().min(1).max(200).optional(),
  offset: z.coerce.number().int().min(0).max(1_000_000).optional(),
});

app.get('/api/v1/admin/subscribers/stats', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  return reply.send(await subscriberStats());
});

app.get('/api/v1/admin/subscribers', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const parsed = subscriberQuerySchema.safeParse(request.query);
  if (!parsed.success) return reply.code(400).send({ error: 'Invalid filter' });
  const { hasGst, ...rest } = parsed.data;
  return reply.send(await listSubscribers({ ...rest, hasGst: Boolean(hasGst) }));
});

app.get('/api/v1/admin/subscribers/export.xlsx', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const parsed = subscriberQuerySchema.omit({ limit: true, offset: true }).safeParse(request.query);
  if (!parsed.success) return reply.code(400).send({ error: 'Invalid filter' });
  const { hasGst, ...rest } = parsed.data;
  const file = await exportSubscribersXlsx({ ...rest, hasGst: Boolean(hasGst) });
  await prisma.auditLog.create({ data: { actorId: (request as any).user?.sub ?? null, action: 'ADMIN_EXPORT_SUBSCRIBERS', entity: 'Business', after: JSON.stringify(rest) } });
  reply.header('Content-Type', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
  reply.header('Content-Disposition', `attachment; filename="billket-subscribers-${new Date().toISOString().slice(0, 10)}.xlsx"`);
  reply.header('Cache-Control', 'no-store');
  return reply.send(Buffer.from(file));
});

// ── Dashboard, payments, renewals, referrals, shop profile, notes ─────────────
app.get('/api/v1/admin/insights/dashboard', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const days = Number((request.query as any)?.days ?? 30);
  return reply.send(await dashboardInsights(days));
});

const paymentQuerySchema = z.object({
  status: z.enum(['created', 'paid', 'failed']).optional(), q: z.string().max(80).optional(),
  limit: z.coerce.number().int().min(1).max(200).optional(), offset: z.coerce.number().int().min(0).max(1_000_000).optional(),
});
app.get('/api/v1/admin/insights/payments', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const parsed = paymentQuerySchema.safeParse(request.query);
  if (!parsed.success) return reply.code(400).send({ error: 'Invalid filter' });
  return reply.send(await listPayments(parsed.data));
});
app.get('/api/v1/admin/insights/renewals', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  return reply.send(await listRenewals(Number((request.query as any)?.days ?? 30)));
});
app.get('/api/v1/admin/insights/referrals', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  return reply.send(await referralReport());
});

const REPORT_KINDS = ['payments', 'renewals', 'referrals'] as const;
app.get('/api/v1/admin/insights/export/:kind', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const kind = (request.params as { kind: string }).kind.replace(/\.xlsx$/, '');
  if (!(REPORT_KINDS as readonly string[]).includes(kind)) return reply.code(404).send({ error: 'Not found' });
  const day = (v: any) => (v ? new Date(v).toISOString().slice(0, 10) : '');
  let file: Uint8Array;
  if (kind === 'payments') {
    const all: Awaited<ReturnType<typeof listPayments>>['rows'] = [];
    for (let offset = 0; offset < 50_000; offset += 200) {
      const page = await listPayments({ limit: 200, offset });
      all.push(...page.rows);
      if (page.rows.length < 200) break;
    }
    file = buildXlsx('Payments', ['Business', 'Phone', 'Plan', 'Status', 'Amount (₹)', 'Created', 'Paid on', 'Order', 'Payment', 'GST number', 'Referred by', 'Invoice'],
      all.map((r) => [r.businessName, r.phone, r.tier, r.status, r.amountInPaise / 100, day(r.createdAt), day(r.paidAt), r.orderId, r.paymentId, r.customerGstin, r.referredBy, r.invoiceNumber]));
  } else if (kind === 'renewals') {
    const { rows } = await listRenewals(Number((request.query as any)?.days ?? 60));
    file = buildXlsx('Renewals', ['Business', 'Owner', 'Phone', 'Email', 'Plan', 'Ends on', 'Days left', 'Last paid (₹)'],
      rows.map((r) => [r.businessName, r.ownerName, r.phone, r.email, r.tier, day(r.expiresAt), r.daysLeft, r.lastPaidInPaise == null ? null : r.lastPaidInPaise / 100]));
  } else {
    const { rows } = await referralReport();
    file = buildXlsx('Referrals', ['Referred by', 'Shops brought', 'Paying shops', 'Revenue (₹)', 'Shops'],
      rows.map((r) => [r.referrer, r.shops, r.paying, r.revenueInPaise / 100, r.brought.map((s) => s.name).join(', ')]));
  }
  await prisma.auditLog.create({ data: { actorId: (request as any).user?.sub ?? null, action: `ADMIN_EXPORT_${kind.toUpperCase()}`, entity: 'Report' } });
  reply.header('Content-Type', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
  reply.header('Content-Disposition', `attachment; filename="billket-${kind}-${new Date().toISOString().slice(0, 10)}.xlsx"`);
  reply.header('Cache-Control', 'no-store');
  return reply.send(Buffer.from(file));
});

app.get('/api/v1/admin/shops/:id/profile', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const { id } = request.params as { id: string };
  const profile = await shopProfile(id);
  if (!profile) return reply.code(404).send({ error: 'Shop not found' });
  await prisma.auditLog.create({ data: { businessId: id, actorId: (request as any).user?.sub ?? null, action: 'ADMIN_VIEW_SHOP', entity: 'Business', entityId: id } });
  return reply.send(profile);
});

app.post('/api/v1/admin/shops/:id/notes', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const { id } = request.params as { id: string };
  const parsed = z.object({ text: z.string().trim().min(1).max(2000) }).safeParse(request.body);
  if (!parsed.success) return reply.code(400).send({ error: 'Write a note first' });
  const user = (request as any).user;
  const author = await prisma.user.findUnique({ where: { id: user.sub }, select: { name: true, email: true } });
  try {
    return reply.code(201).send(await addNote(id, { id: user.sub, name: author?.name || author?.email || 'Admin' }, parsed.data.text));
  } catch (err: any) {
    return reply.code(err.message === 'BUSINESS_NOT_FOUND' ? 404 : 400).send({ error: err.message });
  }
});

app.get('/api/v1/admin/subscription-invoices', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const rows = await prisma.subscriptionInvoice.findMany({ orderBy: { issuedAt: 'desc' }, take: 200 });
  return reply.send({ rows });
});

app.post('/api/v1/admin/subscription-invoices/:id/resend', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const { id } = request.params as { id: string };
  const outcome = await emailInvoice(id);
  await prisma.auditLog.create({ data: { actorId: (request as any).user?.sub ?? null, action: 'ADMIN_RESEND_INVOICE', entity: 'SubscriptionInvoice', entityId: id, after: outcome } });
  return reply.send({ outcome });
});

app.post('/api/v1/admin/subscription-invoices/issue-missing', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  return reply.send({ checked: await issueMissingInvoices() });
});

app.patch('/api/v1/admin/businesses/:id/subscription', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const user = (request as any).user;
  const { id } = request.params as { id: string };
  const subSchema = z.object({
    // The plans that exist (free, starter, silver, gold, business_pro), not made-up names.
    tier: z.string().refine((value) => value === 'free' || value in SUBSCRIPTION_PLANS, 'Unknown plan').optional(),
    status: z.enum(['active', 'trial', 'grace_period', 'expired']).optional(),
    expiresAt: z.string().refine((value) => !Number.isNaN(Date.parse(value)), 'Not a date').nullable().optional(),
    maxDevices: z.number().int().min(1).max(100).optional(),
    // Every manual change says why, and the reason is kept in the audit log.
    reason: z.string().trim().min(3).max(300),
  });
  const parsed = subSchema.safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid subscription payload', details: parsed.error.issues });
  }

  try {
    const { reason, ...change } = parsed.data;
    const updated = await updateBusinessSubscription(id, change, user.sub);
    clearPlanCache(id);
    await prisma.auditLog.create({ data: { businessId: id, actorId: user.sub, action: 'ADMIN_PLAN_CHANGE_REASON', entity: 'Business', entityId: id, after: reason } });
    return reply.send(updated);
  } catch (err: any) {
    return reply.code(400).send({ error: err.message });
  }
});

// Users Management
app.get('/api/v1/admin/users', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const users = await listAdminUsers();
  return reply.send(users);
});

app.patch('/api/v1/admin/users/:id/role', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;

  const user = (request as any).user;
  const { id } = request.params as { id: string };

  const roleSchema = z.object({
    role: z.enum(['owner', 'admin', 'manager', 'salesman', 'cashier', 'accountant', 'ca', 'superadmin']),
  });

  const parsed = roleSchema.safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid role payload' });
  }

  try {
    // Always check the actor's current database role, not only the JWT claim.
    const actor = await prisma.user.findUnique({
      where: { id: user.sub },
      select: { id: true, role: true },
    });

    if (!actor || !['admin', 'superadmin'].includes(actor.role)) {
      return reply.code(403).send({
        error: 'Your current account does not have administrator privileges',
        code: 'ADMIN_ACCESS_REVOKED',
      });
    }

    const target = await prisma.user.findUnique({
      where: { id },
      select: { id: true, role: true },
    });

    if (!target) {
      return reply.code(404).send({ error: 'User not found' });
    }

    // Only a current superadmin can grant or revoke superadmin privileges.
    const changesSuperadminPrivilege =
      target.role === 'superadmin' || parsed.data.role === 'superadmin';

    if (changesSuperadminPrivilege && actor.role !== 'superadmin') {
      return reply.code(403).send({
        error: 'Only a superadmin can grant or revoke superadmin privileges',
        code: 'SUPERADMIN_REQUIRED',
      });
    }

    const updated = await updateUserRole(id, parsed.data.role, actor.id);
    return reply.send(updated);
  } catch (err: any) {
    request.log.error({ err }, 'Failed to update user role');
    return reply.code(400).send({ error: 'Unable to update user role' });
  }
});

// System Health & Telemetry
app.get('/api/v1/admin/health', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const health = await getSystemHealthTelemetry();
  return reply.send(health);
});

// Cloud Backups
// Privacy requests (account deletions). No names, phones or emails are stored.
app.get('/api/v1/admin/privacy-requests', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const status = String((request.query as any)?.status ?? '').trim();
  const rows = await prisma.privacyRequest.findMany({
    where: status ? { status } : {},
    orderBy: { createdAt: 'desc' },
    take: 200,
  });
  const [completed, failed, retained] = await Promise.all([
    prisma.privacyRequest.count({ where: { status: 'completed' } }),
    prisma.privacyRequest.count({ where: { status: 'failed' } }),
    prisma.retainedPaymentRecord.count(),
  ]);
  return reply.send({
    summary: { completed, failed, retainedPaymentRecords: retained },
    requests: rows.map((r) => ({
      id: r.id, kind: r.kind, channel: r.channel, status: r.status,
      subject: `${r.subjectHash.slice(0, 10)}…`, businessCount: r.businessCount,
      retainedPaymentCount: r.retainedPaymentCount, errorCode: r.errorCode,
      createdAt: r.createdAt, completedAt: r.completedAt, canRetry: r.status === 'failed' && !!r.userId,
    })),
  });
});

// Finish a deletion the account holder already confirmed but the server failed to complete.
app.post('/api/v1/admin/privacy-requests/:id/retry', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const row = await prisma.privacyRequest.findUnique({ where: { id: (request.params as any).id } });
  if (!row || row.status !== 'failed' || !row.userId) {
    return reply.code(404).send({ error: 'No failed request to finish.', code: 'NOT_FOUND' });
  }
  try {
    const result = await deleteAccount(row.userId, { channel: row.channel });
    await prisma.privacyRequest.update({ where: { id: row.id }, data: { userId: null, status: 'completed', completedAt: new Date() } }).catch(() => undefined);
    await prisma.auditLog.create({ data: { actorId: (request as any).user.sub, action: 'FINISH_ACCOUNT_DELETION', entity: 'PrivacyRequest', entityId: row.id } });
    return reply.send({ success: true, alreadyDeleted: result.alreadyDeleted });
  } catch (error: any) {
    return reply.code(500).send({ error: 'Still failing. Check the server logs.', code: 'DELETION_FAILED' });
  }
});

app.post('/api/v1/admin/backups', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const user = (request as any).user;
  try {
    const backup = await createDatabaseBackup(user.sub);
    return reply.code(201).send(backup);
  } catch (err: any) {
    return reply.code(500).send({ error: 'Backup creation failed', message: err.message });
  }
});

app.get('/api/v1/admin/backups', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const backups = await listDatabaseBackups();
  return reply.send(backups);
});

// Download Backup File
app.get('/api/v1/admin/backups/:filename', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const { filename } = request.params as { filename: string };
  // Security check: filename must match backup-*.db without directory traversal
  if (!/^backup-[\w.-]+\.db$/.test(filename)) {
    return reply.code(400).send({ error: 'Invalid backup filename' });
  }
  const targetPath = path.resolve(process.cwd(), 'backups', filename);
  if (!fs.existsSync(targetPath)) {
    return reply.code(404).send({ error: 'Backup file not found' });
  }
  const stream = fs.createReadStream(targetPath);
  reply.header('Content-Disposition', `attachment; filename="${filename}"`);
  reply.header('Content-Type', 'application/octet-stream');
  return reply.send(stream);
});

// Sync Queue Inspector & Retry
app.get('/api/v1/admin/sync/queue', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const status = (request.query as any)?.status as string | undefined;
  const limit = Math.min(Number((request.query as any)?.limit ?? 100), 500);
  const items = await getSyncQueueInspector(status, limit);
  return reply.send(items);
});

app.post('/api/v1/admin/sync/retry/:id', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const { id } = request.params as { id: string };
  try {
    const item = await retrySyncQueueItem(id);
    return reply.send({ success: true, item });
  } catch (err: any) {
    return reply.code(400).send({ error: err.message });
  }
});

// Audit Logs
app.get('/api/v1/admin/audit-logs', async (request, reply) => {
  if (!requireAdminRole(request, reply)) return;
  const businessId = (request.query as any)?.businessId as string | undefined;
  const limit = Math.min(Number((request.query as any)?.limit ?? 100), 500);
  const logs = await getAuditLogs(limit, businessId);
  return reply.send(logs);
});

// Subscriptions & Razorpay Payment Gateway API
const createOrderSchema = z.object({
  businessId: z.string().min(1),
  tier: z.string().min(1),
  customerGstin: z.string().max(20).optional().nullable(),
  referredBy: z.string().max(120).optional().nullable(),
});

const verifyPaymentSchema = z.object({
  businessId: z.string().min(1),
  orderId: z.string().min(1),
  paymentId: z.string().min(1),
  signature: z.string().min(1),
});

app.get('/api/v1/subscription/plans', async (_request, reply) => {
  return reply.send({
    // Prices are before GST; 18% GST is added to every subscription payment.
    gstRatePercent: SUBSCRIPTION_GST_RATE_PERCENT,
    plans: Object.values(SUBSCRIPTION_PLANS).map((p) => ({
      ...p,
      gstRatePercent: SUBSCRIPTION_GST_RATE_PERCENT,
      gstInPaise: subscriptionGstInPaise(p.amountInPaise),
      priceWithGstInPaise: p.amountInPaise + subscriptionGstInPaise(p.amountInPaise),
    })),
  });
});

app.get('/api/v1/subscription/quote', async (request, reply) => {
  const targetTier = (request.query as any)?.tier as string | undefined;
  if (!targetTier) {
    return reply.code(400).send({ error: 'Missing tier query parameter' });
  }

  const businessId = await getAuthorizedBusinessId(request, reply);
  if (!businessId) return;

  try {
    const quote = await calculateUpgradeQuote(businessId, targetTier);
    return reply.send(quote);
  } catch (err: any) {
    return reply.code(400).send({ error: err.message || 'Failed to calculate upgrade quote' });
  }
});

app.get('/api/v1/subscription/status/:businessId', async (request, reply) => {
  const { businessId } = request.params as { businessId: string };
  const authorizedBizId = await getAuthorizedBusinessId(request, reply, businessId);
  if (!authorizedBizId) return;

  try {
    const status = await getBusinessSubscriptionStatus(authorizedBizId);
    return reply.send(status);
  } catch (err: any) {
    return reply.code(404).send({ error: err.message || 'Business not found' });
  }
});

app.post('/api/v1/subscription/create-order', async (request, reply) => {
  const parsed = createOrderSchema.safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid order request', details: parsed.error.issues });
  }

  const userId = (request as any).user?.sub;
  const businessId = await getAuthorizedBusinessId(request, reply, parsed.data.businessId);
  if (!businessId) return;

  try {
    const orderData = await createSubscriptionOrder({
      businessId,
      tier: parsed.data.tier,
      userId,
      customerGstin: parsed.data.customerGstin,
      referredBy: parsed.data.referredBy,
    });
    return reply.code(201).send(orderData);
  } catch (err: any) {
    return reply.code(400).send({ error: err.message || 'Failed to create subscription order' });
  }
});

app.post('/api/v1/subscription/verify-payment', async (request, reply) => {
  const parsed = verifyPaymentSchema.safeParse(request.body);
  if (!parsed.success) {
    return reply.code(400).send({ error: 'Invalid verification request', details: parsed.error.issues });
  }

  const userId = (request as any).user?.sub;
  const businessId = await getAuthorizedBusinessId(request, reply, parsed.data.businessId);
  if (!businessId) return;

  try {
    const verification = await verifySubscriptionPayment({
      businessId,
      orderId: parsed.data.orderId,
      paymentId: parsed.data.paymentId,
      signature: parsed.data.signature,
      userId,
    });
    return reply.send(verification);
  } catch (err: any) {
    // A definite refusal is 400 (the app stops). Anything temporary — Razorpay
    // unreachable, payment not captured yet, a database hiccup — is 503 so the
    // app keeps the confirmation and tries again (never charging twice).
    const msg = String(err?.message || '');
    const definite = new Set([
      'MISSING_VERIFICATION_PARAMETERS', 'ORDER_NOT_FOUND', 'BUSINESS_MISMATCH',
      'SIGNATURE_VERIFICATION_FAILED', 'PAYMENT_ORDER_MISMATCH', 'PAYMENT_AMOUNT_OR_CURRENCY_MISMATCH',
      'PAYMENT_HAS_REFUND', 'ORDER_ALREADY_PAID_WITH_DIFFERENT_PAYMENT', 'ORDER_NOT_PAYABLE',
      'PAYMENT_ALREADY_USED', 'INVALID_SUBSCRIPTION_TIER',
    ]);
    if (definite.has(msg)) {
      return reply.code(400).send({ error: msg || 'Payment verification failed' });
    }
    request.log.warn({ err }, 'payment verification could not finish; the app will retry');
    return reply.code(503).send({ error: 'Payment confirmation is temporarily unavailable. It will be retried.', code: msg || 'TEMPORARY' });
  }
});

app.post('/api/v1/subscription/webhook', {
  config: { rawBody: true },
}, async (request, reply) => {
  const signature = request.headers['x-razorpay-signature'] as string;
  if (!signature) {
    return reply.code(400).send({ error: 'Missing x-razorpay-signature header' });
  }

  const eventId = request.headers['x-razorpay-event-id'] as string;
  if (!eventId) {
    return reply.code(400).send({ error: 'Missing x-razorpay-event-id header' });
  }

  try {
    const rawBody = request.rawBody;
    if (typeof rawBody !== 'string' || rawBody.length === 0) {
      return reply.code(400).send({ error: 'Original webhook body unavailable' });
    }
    const result = await handleRazorpayWebhook({ rawBody, signature, eventId });
    return reply.send(result);
  } catch (err: any) {
    return reply.code(400).send({ error: err.message || 'Webhook processing failed' });
  }
});

/**
 * Re-saves any portal password / session token still stored as plain text in
 * encrypted form. Idempotent; only touches rows that are not yet encrypted.
 */
export async function encryptExistingSecrets(): Promise<{ updated: number }> {
  if (!fieldKeyStatus().ready) return { updated: 0 };
  const rows = await prisma.business.findMany({
    where: { OR: [{ nicPassword: { not: null } }, { nicSessionToken: { not: null } }, { ewbPassword: { not: null } }, { ewbSessionToken: { not: null } }] },
    select: { id: true, nicPassword: true, nicSessionToken: true, ewbPassword: true, ewbSessionToken: true },
  });
  let updated = 0;
  for (const r of rows) {
    const data: Record<string, string> = {};
    if (r.nicPassword && !isEncrypted(r.nicPassword)) data.nicPassword = encryptField(r.nicPassword);
    if (r.nicSessionToken && !isEncrypted(r.nicSessionToken)) data.nicSessionToken = encryptField(r.nicSessionToken);
    if (r.ewbPassword && !isEncrypted(r.ewbPassword)) data.ewbPassword = encryptField(r.ewbPassword);
    if (r.ewbSessionToken && !isEncrypted(r.ewbSessionToken)) data.ewbSessionToken = encryptField(r.ewbSessionToken);
    if (Object.keys(data).length) {
      await prisma.business.update({ where: { id: r.id }, data });
      updated++;
    }
  }
  return { updated };
}

// Graceful shutdown (deploys, restarts): stop taking new requests, let the
// ones in progress finish (up to 15 s), close the database pool, then exit.
let shuttingDown = false;
for (const sig of ['SIGTERM', 'SIGINT'] as const) {
  process.on(sig, () => {
    if (shuttingDown) return;
    shuttingDown = true;
    app.log.info({ event: 'shutdown', signal: sig }, 'shutting down');
    const force = setTimeout(() => process.exit(0), 15_000);
    force.unref();
    app.close()
      .then(() => prisma.$disconnect())
      .catch(() => undefined)
      .finally(() => process.exit(0));
  });
}

const start = async () => {
  try {
    await loadFieldKey();
    const keyState = fieldKeyStatus();
    if (keyState.ready) {
      const r = await encryptExistingSecrets();
      app.log.info({ event: 'field_key_loaded', reencrypted: r.updated }, 'field encryption key loaded');
    } else {
      app.log.error({ event: 'field_key_unavailable', reason: keyState.error },
        'field encryption key not loaded: saving GST/NIC portal passwords is disabled');
    }
    await bootstrapAdminUser();
    await seedPlayStoreTestAccount();

    // Customer subscription records are not modified during API startup.

    await app.listen({ port: config.port, host: '0.0.0.0' });
    app.log.info(`Server listening at http://localhost:${config.port}`);

    // Live updates and report-cache clearing between API servers (PostgreSQL
    // LISTEN/NOTIFY). On by default with PostgreSQL so a second server works
    // with no extra setup; LIVE_RELAY=off turns it off. Never blocks startup.
    const dbUrl = process.env.DATABASE_URL ?? '';
    if (process.env.LIVE_RELAY !== 'off' && /^postgres(ql)?:/.test(dbUrl)) {
      const relay = new PgLiveRelay(pgUrl(dbUrl), (msg, err) => app.log.warn({ err: (err as Error | undefined)?.message }, msg));
      setLiveRelay(relay);
      relay.start()
        .then(() => app.log.info({ server: relay.serverId }, 'live relay listening'))
        .catch((err) => app.log.warn({ err: err?.message }, 'live relay not started; devices use regular refresh'));
    }

    // Billket's own payment records kept after an account deletion are removed
    // once their legal retention period ends (checked daily).
    const purgeRetained = () => purgeExpiredRetainedRecords()
      .then((n) => { if (n > 0) app.log.info({ removed: n }, 'Expired retained payment records removed'); })
      .catch((err) => app.log.error({ err: err?.message }, 'Retained record purge failed'));
    void purgeRetained();
    setInterval(purgeRetained, 24 * 60 * 60 * 1000).unref();

    // Staff added before staff sign-in existed get their sign-in record from
    // the sync history (idempotent; never blocks or stops the server).
    backfillStaffAccounts()
      .then((r) => app.log.info({ staffBackfill: r }, 'staff sign-in records checked'))
      .catch((err) => app.log.warn({ err }, 'staff sign-in backfill skipped'));

    // Payments whose confirmation never arrived (phone lost internet after
    // paying) are checked with Razorpay every 10 minutes and activated.
    const reconcilePayments = () =>
      reconcilePendingSubscriptionOrders()
        .then((r) => { if (r.activated || r.errors) app.log.info({ paymentReconcile: r }, 'pending payments checked'); })
        .catch((err) => app.log.warn({ err }, 'pending payment check skipped'));
    setTimeout(reconcilePayments, 60_000).unref();
    setInterval(reconcilePayments, 10 * 60_000).unref();
  } catch (error) {
    app.log.error(error);
    await flushMonitoring();
    process.exit(1);
  }
};

if (process.argv[1] && import.meta.url === new URL(`file://${process.argv[1]}`).href) {
  start();
}

