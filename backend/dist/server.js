import Fastify from 'fastify';
import rawBodyPlugin from 'fastify-raw-body';
import fastifyCors from '@fastify/cors';
import fastifyStatic from '@fastify/static';
import fs from 'fs';
import path from 'path';
import { z } from 'zod';
import { config } from './config.js';
import { signAccessToken, verifyAccessToken, verifyExpiredToken } from './lib/jwt.js';
import { hashPassword, verifyPassword } from './lib/crypto.js';
import { registerUser, loginUser, googleAuth, phoneAuth, deleteUserAccount } from './services/auth.js';
import { calculateInvoiceTotals } from './services/ledger.js';
import { enqueueSync, pullSyncChanges } from './services/sync.js';
import { prisma } from './services/db.js';
import { getAdminOverview, listAdminBusinesses, getAdminBusinessDetail, updateBusinessSubscription, listAdminUsers, updateUserRole, createDatabaseBackup, listDatabaseBackups, getSystemHealthTelemetry, getSyncQueueInspector, retrySyncQueueItem, getAuditLogs, bootstrapAdminUser, } from './services/admin.js';
import { adminLoginLimiter, clientIp, otpSendLimiter, otpVerifyLimiter, registerLimiter, userLoginLimiter, } from './lib/rate_limiter.js';
function tooManyRequests(reply, seconds) {
    const wait = seconds ?? 900;
    reply.header('Retry-After', String(wait));
    return reply.code(429).send({
        error: `Too many attempts. Please try again in ${Math.ceil(wait / 60)} minute(s).`,
    });
}
import { uploadTenantBackup, listTenantBackups, getTenantBackup, deleteTenantBackup, TenantBackupError, MAX_BACKUP_BASE64_LENGTH, MAX_BACKUP_UPLOAD_BODY_BYTES, } from './services/backup.js';
import { SUBSCRIPTION_PLANS, createSubscriptionOrder, verifySubscriptionPayment, handleRazorpayWebhook, getBusinessSubscriptionStatus, assertBusinessQuotaAvailable, assertBusinessCreationQuotaAvailable, SubscriptionQuotaExceededError, calculateUpgradeQuote, } from './services/subscriptionService.js';
import { sandboxService } from './services/sandboxService.js';
import { TwoFactorService } from './services/twoFactorService.js';
import { seedPlayStoreTestAccount } from './services/playstore_seed.js';
export const app = Fastify({
    logger: config.nodeEnv !== 'production',
    trustProxy: true,
});
await app.register(fastifyCors, {
    origin: true,
    credentials: true,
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
async function validateBusinessReferences(businessId, references, reply) {
    for (const reference of references) {
        if (!reference?.id)
            continue;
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
function partyBusinessReference(partyType, partyId) {
    const type = (partyType || '').trim().toLowerCase();
    if (type === 'customer')
        return { model: 'customer', id: partyId };
    if (type === 'supplier')
        return { model: 'supplier', id: partyId };
    return null;
}
app.get('/health', async () => ({ ok: true, service: 'pricepilot-bill-backend' }));
app.post('/api/v1/auth/register', async (request, reply) => {
    const ip = clientIp(request);
    const registerBlock = registerLimiter.isBlocked(ip);
    if (registerBlock.blocked)
        return tooManyRequests(reply, registerBlock.remainingSeconds);
    const parsed = authRegisterSchema.safeParse(request.body);
    if (!parsed.success) {
        return reply.code(400).send({ error: 'Invalid registration payload' });
    }
    try {
        const result = await registerUser(parsed.data);
        registerLimiter.recordFailure(ip); // counts registrations per IP
        return reply.code(201).send(result);
    }
    catch (error) {
        if (error instanceof Error && error.message === 'USER_EXISTS') {
            return reply.code(409).send({ error: 'User already exists' });
        }
        return reply.code(500).send({ error: 'Registration failed' });
    }
});
app.post('/api/v1/auth/login', async (request, reply) => {
    const ip = clientIp(request);
    const loginBlock = userLoginLimiter.isBlocked(ip);
    if (loginBlock.blocked)
        return tooManyRequests(reply, loginBlock.remainingSeconds);
    const parsed = authLoginSchema.safeParse(request.body);
    if (!parsed.success) {
        return reply.code(400).send({ error: 'Invalid login payload' });
    }
    try {
        const result = await loginUser(parsed.data);
        userLoginLimiter.recordSuccess(ip);
        return result;
    }
    catch (error) {
        if (error instanceof Error && error.message === 'INVALID_CREDENTIALS') {
            const failure = userLoginLimiter.recordFailure(ip);
            if (failure.blocked)
                return tooManyRequests(reply, failure.remainingSeconds);
            return reply.code(401).send({ error: 'Invalid credentials' });
        }
        return reply.code(500).send({ error: 'Login failed' });
    }
});
app.post('/api/v1/auth/google', async (request, reply) => {
    const body = request.body;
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
        });
        return reply.code(200).send(result);
    }
    catch (error) {
        if (error instanceof Error) {
            if (error.message === 'INVALID_GOOGLE_TOKEN' ||
                error.message === 'UNAUTHORIZED_CLIENT_AUDIENCE' ||
                error.message === 'INVALID_TOKEN_ISSUER' ||
                error.message === 'UNVERIFIED_GOOGLE_EMAIL' ||
                error.message === 'MISSING_GOOGLE_ID_TOKEN') {
                return reply.code(401).send({ error: error.message });
            }
        }
        return reply.code(500).send({ error: 'Google authentication failed' });
    }
});
app.post('/api/v1/auth/phone/otp', async (request, reply) => {
    const body = request.body;
    if (!body?.phone) {
        return reply.code(400).send({ error: 'Phone number is required' });
    }
    const ip = clientIp(request);
    const sendBlock = otpSendLimiter.isBlocked(ip);
    if (sendBlock.blocked)
        return tooManyRequests(reply, sendBlock.remainingSeconds);
    const result = await TwoFactorService.getInstance().sendOtp(body.phone);
    if (result.success)
        otpSendLimiter.recordFailure(ip); // counts SMS sends per IP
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
    const body = request.body;
    if (!body?.phone || !body?.otp) {
        return reply.code(400).send({ error: 'Phone and OTP are required' });
    }
    const ip = clientIp(request);
    const verifyBlock = otpVerifyLimiter.isBlocked(ip);
    if (verifyBlock.blocked)
        return tooManyRequests(reply, verifyBlock.remainingSeconds);
    try {
        const result = await phoneAuth({
            phone: body.phone,
            otp: body.otp,
            sessionId: body.sessionId,
            name: body.name,
        });
        return reply.code(200).send(result);
    }
    catch (error) {
        const msg = error?.message || 'Phone verification failed';
        const failure = otpVerifyLimiter.recordFailure(ip);
        if (failure.blocked)
            return tooManyRequests(reply, failure.remainingSeconds);
        return reply.code(401).send({ error: msg });
    }
});
app.post('/api/v1/auth/refresh', async (request, reply) => {
    const authHeader = request.headers.authorization;
    const body = request.body;
    let rawToken = authHeader?.startsWith('Bearer ')
        ? authHeader.replace(/^Bearer\s+/i, '').replace(/["']/g, '').trim()
        : body?.token?.trim();
    if (!rawToken || rawToken === 'null' || rawToken === 'undefined') {
        return reply.code(400).send({ error: 'Token is required for refresh', code: 'MISSING_TOKEN' });
    }
    try {
        const payload = verifyExpiredToken(rawToken);
        if (!payload?.sub) {
            return reply.code(401).send({ error: 'Invalid token payload', code: 'INVALID_TOKEN' });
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
            return reply.code(401).send({
                error: 'Session has been revoked. Please sign in again.',
                code: 'SESSION_REVOKED',
            });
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
    }
    catch (err) {
        return reply.code(401).send({ error: 'Invalid token signature', code: 'INVALID_TOKEN' });
    }
});
app.delete('/api/v1/auth/account', async (request, reply) => {
    const user = request.user;
    if (!user?.sub) {
        return reply.code(401).send({ error: 'Authentication required to delete account', code: 'UNAUTHORIZED' });
    }
    try {
        await deleteUserAccount(user.sub);
        return reply.send({
            success: true,
            message: 'Account and all associated tenant data permanently deleted',
        });
    }
    catch (error) {
        app.log.error({ error }, 'Failed to delete user account');
        return reply.code(500).send({ error: error?.message || 'Failed to delete account' });
    }
});
const gstStateCodes = {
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
const panEntityTypes = {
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
    const gstin = (request.params?.gstin ?? '').trim().toUpperCase();
    if (gstin.length < 2) {
        return reply.code(400).send({ error: 'Invalid GSTIN length' });
    }
    const result = await sandboxService.lookupGstin(gstin);
    return reply.code(200).send(result);
});
// Multi-tenant Tenant Authorization Middleware
async function getAuthorizedBusinessId(request, reply, explicitBusinessId) {
    const user = request.user;
    if (!user?.sub) {
        reply.code(401).send({ error: 'Authentication required', code: 'UNAUTHORIZED' });
        return null;
    }
    const isAdmin = user.role === 'admin' || user.role === 'superadmin';
    const targetId = explicitBusinessId ||
        request.headers['x-business-id'] ||
        request.query?.businessId ||
        user.businessId;
    if (targetId && targetId !== 'null' && targetId !== 'undefined' && String(targetId).trim() !== '') {
        const trimmedId = String(targetId).trim();
        if (isAdmin) {
            const exists = await prisma.business.findUnique({ where: { id: trimmedId } });
            if (exists)
                return exists.id;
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
    if (userBiz)
        return userBiz.id;
    if (isAdmin) {
        const first = await prisma.business.findFirst();
        if (first)
            return first.id;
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
// Compliance & NIC Credentials Helper
async function resolveTaxpayerSessionToken(businessId, payload) {
    const business = await prisma.business.findUnique({
        where: { id: businessId },
    });
    if (!business)
        return { error: 'Business not found', code: 'BUSINESS_NOT_FOUND' };
    const username = (payload?.nicUsername || business.nicUsername || '').trim();
    const password = (payload?.nicPassword || business.nicPassword || '').trim();
    const gstin = (payload?.sellerGstin || payload?.fromGstin || business.gstin || '').trim();
    // 1. Check existing active session token
    if (!payload?.nicUsername &&
        business.nicSessionToken &&
        business.nicTokenExpiresAt &&
        business.nicTokenExpiresAt.getTime() > Date.now() + 60000) {
        return { token: business.nicSessionToken };
    }
    // 2. Authenticate if username and password are available
    if (username && password && gstin) {
        try {
            const authResult = await sandboxService.authenticateTaxpayer(gstin, username, password);
            await prisma.business.update({
                where: { id: businessId },
                data: {
                    nicUsername: username,
                    nicPassword: password,
                    nicSessionToken: authResult.accessToken,
                    nicTokenExpiresAt: new Date(authResult.expiresAt),
                },
            });
            return { token: authResult.accessToken };
        }
        catch (err) {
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
// GET /api/v1/compliance/credentials - Read configuration state
app.get('/api/v1/compliance/credentials', async (request, reply) => {
    const businessId = await getAuthorizedBusinessId(request, reply, request.query?.businessId);
    if (!businessId)
        return;
    const business = await prisma.business.findUnique({
        where: { id: businessId },
        select: {
            nicUsername: true,
            nicTokenExpiresAt: true,
            gstin: true,
        },
    });
    if (!business) {
        return reply.code(404).send({ error: 'Business not found' });
    }
    const hasSession = !!(business.nicTokenExpiresAt &&
        business.nicTokenExpiresAt.getTime() > Date.now());
    return reply.code(200).send({
        configured: !!business.nicUsername,
        username: business.nicUsername || '',
        gstin: business.gstin || '',
        hasSession,
    });
});
// POST /api/v1/compliance/credentials - Authenticate & save NIC credentials
app.post('/api/v1/compliance/credentials', async (request, reply) => {
    const body = request.body;
    const businessId = await getAuthorizedBusinessId(request, reply, body?.businessId);
    if (!businessId)
        return;
    const username = (body?.username || '').trim();
    const password = (body?.password || '').trim();
    if (!username || !password) {
        return reply.code(400).send({ error: 'Username and password are required' });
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
    try {
        const authResult = await sandboxService.authenticateTaxpayer(gstin, username, password, true);
        await prisma.business.update({
            where: { id: businessId },
            data: {
                nicUsername: username,
                nicPassword: password,
                nicSessionToken: authResult.accessToken,
                nicTokenExpiresAt: new Date(authResult.expiresAt),
            },
        });
        return reply.code(200).send({
            success: true,
            message: 'Government NIC credentials authenticated and saved successfully',
            expiresAt: authResult.expiresAt,
        });
    }
    catch (err) {
        return reply.code(400).send({
            error: err?.message || 'Failed to authenticate NIC credentials with Government portal',
            code: 'NIC_AUTH_FAILED',
        });
    }
});
// E-Invoice Generation (NIC Schema v1.03 via Sandbox.co.in / Compliance Engine)
app.post('/api/v1/einvoice/generate', async (request, reply) => {
    const payload = request.body;
    if (!payload) {
        return reply.code(400).send({ error: 'Missing invoice payload for E-Invoice' });
    }
    const businessId = await getAuthorizedBusinessId(request, reply, payload.businessId);
    if (!businessId)
        return;
    const status = await getBusinessSubscriptionStatus(businessId);
    if (!status.plan.features.eInvoice) {
        return reply.code(403).send({
            error: 'E-Invoice generation requires Silver plan or above',
            code: 'TIER_UPGRADE_REQUIRED',
            requiredTier: 'silver',
        });
    }
    const session = await resolveTaxpayerSessionToken(businessId, payload);
    if (session.error) {
        return reply.code(400).send({ error: session.error, code: session.code });
    }
    try {
        const result = await sandboxService.generateEInvoice(payload, session.token);
        if (payload.invoiceNumber) {
            await prisma.invoice.updateMany({
                where: { businessId, number: payload.invoiceNumber },
                data: {
                    irn: result.irn,
                    ackNo: result.ackNo,
                    ackDate: result.ackDate,
                    signedQrCode: result.signedQrCode,
                },
            });
        }
        return reply.code(200).send(result);
    }
    catch (err) {
        return reply.code(400).send({ error: err?.message || 'E-Invoice generation failed' });
    }
});
// E-Invoice Cancellation (Statutory 24h window)
app.post('/api/v1/einvoice/cancel', async (request, reply) => {
    const payload = request.body;
    if (!payload?.irn) {
        return reply.code(400).send({ error: 'IRN is required for cancellation' });
    }
    const businessId = await getAuthorizedBusinessId(request, reply, payload.businessId);
    if (!businessId)
        return;
    try {
        const result = await sandboxService.cancelEInvoice(payload);
        return reply.code(200).send(result);
    }
    catch (err) {
        return reply.code(400).send({ error: err?.message || 'E-Invoice cancellation failed' });
    }
});
// E-Way Bill Generation (NIC Standard Form EWB-01 via Sandbox.co.in / Compliance Engine)
app.post('/api/v1/ewaybill/generate', async (request, reply) => {
    const payload = request.body;
    if (!payload) {
        return reply.code(400).send({ error: 'Missing payload for E-Way Bill' });
    }
    const businessId = await getAuthorizedBusinessId(request, reply, payload.businessId);
    if (!businessId)
        return;
    const status = await getBusinessSubscriptionStatus(businessId);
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
        const monthEwbCount = await prisma.invoice.count({
            where: {
                businessId,
                ewbNo: { not: null },
                createdAt: { gte: startOfMonth },
            },
        });
        if (monthEwbCount >= ewbLimit) {
            return reply.code(403).send({
                error: `Monthly E-Way Bill limit of ${ewbLimit} reached for your plan. Please upgrade to Gold for unlimited E-Way Bills.`,
                code: 'EWAY_BILL_LIMIT_EXCEEDED',
                limit: ewbLimit,
                used: monthEwbCount,
            });
        }
    }
    const session = await resolveTaxpayerSessionToken(businessId, payload);
    if (session.error) {
        return reply.code(400).send({ error: session.error, code: session.code });
    }
    try {
        const result = await sandboxService.generateEWayBill(payload, session.token);
        if (payload.invoiceNumber) {
            await prisma.invoice.updateMany({
                where: { businessId, number: payload.invoiceNumber },
                data: {
                    ewbNo: result.ewbNo,
                    ewbValidUntil: result.validUntil,
                },
            });
        }
        return reply.code(200).send(result);
    }
    catch (err) {
        return reply.code(400).send({ error: err?.message || 'E-Way Bill generation failed' });
    }
});
// E-Way Bill Cancellation
app.post('/api/v1/ewaybill/cancel', async (request, reply) => {
    const payload = request.body;
    if (!payload?.ewbNo) {
        return reply.code(400).send({ error: 'E-Way Bill Number is required for cancellation' });
    }
    const businessId = await getAuthorizedBusinessId(request, reply, payload.businessId);
    if (!businessId)
        return;
    try {
        const result = await sandboxService.cancelEWayBill(payload);
        return reply.code(200).send(result);
    }
    catch (err) {
        return reply.code(400).send({ error: err?.message || 'E-Way Bill cancellation failed' });
    }
});
// E-Way Bill Verification (Sandbox.co.in GSP Gateway & statutory validity check)
app.get('/api/v1/ewaybill/verify/:ewbNo', async (request, reply) => {
    const ewbNo = (request.params?.ewbNo ?? '').trim();
    if (!ewbNo) {
        return reply.code(400).send({ error: 'E-Way Bill Number is required for verification' });
    }
    const result = await sandboxService.verifyEWayBill(ewbNo);
    return reply.code(result.valid ? 200 : 400).send(result);
});
app.post('/api/v1/ewaybill/verify', async (request, reply) => {
    const payload = request.body;
    const ewbNo = (payload?.ewbNo ?? '').trim();
    if (!ewbNo) {
        return reply.code(400).send({ error: 'E-Way Bill Number is required for verification' });
    }
    const result = await sandboxService.verifyEWayBill(ewbNo);
    return reply.code(result.valid ? 200 : 400).send(result);
});
app.addHook('preHandler', async (request, reply) => {
    const authHeader = request.headers.authorization;
    const url = request.url.split('?')[0];
    const isAccountDeleteRoute = url === '/api/v1/auth/account' && request.method === 'DELETE';
    const isLogoutRoute = url === '/api/v1/auth/logout' && request.method === 'POST';
    const isPublicRoute = !isAccountDeleteRoute && !isLogoutRoute &&
        (url === '/health' ||
            url === '/api/v1/health' ||
            url.startsWith('/api/v1/auth/') ||
            url.startsWith('/api/v1/gst/') ||
            url.startsWith('/api/v1/ewaybill/verify') ||
            url === '/api/v1/admin/login' ||
            url.startsWith('/admin') ||
            url === '/' ||
            url.startsWith('/public') ||
            url === '/api/v1/subscription/plans' ||
            (url === '/api/v1/subscription/webhook' && request.method === 'POST'));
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
                if (typeof payload.sub === 'string') {
                    const currentUser = await prisma.user.findUnique({
                        where: { id: payload.sub },
                        select: { id: true, email: true, role: true, tokenVersion: true },
                    });
                    const presentedVersion = typeof payload.tokenVersion === 'number'
                        ? payload.tokenVersion : 0;
                    if (currentUser && presentedVersion === currentUser.tokenVersion) {
                        request.user = {
                            ...payload,
                            sub: currentUser.id,
                            email: currentUser.email,
                            role: currentUser.role,
                        };
                    }
                }
            }
            catch {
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
    let payload;
    try {
        payload = verifyAccessToken(token);
    }
    catch (err) {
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
        return reply.code(401).send({
            error: 'Session has been revoked. Please sign in again.',
            code: 'SESSION_REVOKED',
        });
    }
    request.user = {
        ...payload,
        sub: currentUser.id,
        email: currentUser.email,
        role: currentUser.role,
    };
});
// Revoke all active sessions for the authenticated user.
app.post('/api/v1/auth/logout', async (request, reply) => {
    const user = request.user;
    if (!user?.sub) {
        return reply.code(401).send({ error: 'Authentication required' });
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
    const user = request.user;
    const businesses = await prisma.business.findMany({
        where: { ownerId: user.sub },
    });
    const isReviewer = user.email === 'playstore.test@billapp.in';
    const now = Date.now();
    return businesses.map((b) => {
        const isRev = isReviewer || b.phone === '9999999999';
        const isPaid = b.subscriptionExpiresAt && new Date(b.subscriptionExpiresAt).getTime() > now;
        if (!isRev && !isPaid) {
            return { ...b, subscriptionTier: 'free' };
        }
        return b;
    });
});
function replyWithQuotaError(reply, error) {
    if (!(error instanceof SubscriptionQuotaExceededError))
        return false;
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
    const user = request.user;
    // If user already has an existing business with default/placeholder name, update it instead of creating duplicates
    const existingBizList = await prisma.business.findMany({
        where: { ownerId: user.sub },
    });
    const placeholderBiz = existingBizList.find((b) => !b.gstin && (b.name.includes("'s Business") || b.name.startsWith('User ')));
    if (placeholderBiz) {
        const updated = await prisma.business.update({
            where: { id: placeholderBiz.id },
            data: parsed.data,
        });
        return reply.code(201).send(updated);
    }
    try {
        await assertBusinessCreationQuotaAvailable(user.sub);
    }
    catch (error) {
        if (replyWithQuotaError(reply, error))
            return;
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
    return reply.code(201).send(business);
});
app.patch('/api/v1/businesses/:id', async (request, reply) => {
    const user = request.user;
    const { id } = request.params;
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
    return reply.code(200).send(updated);
});
app.put('/api/v1/businesses/:id', async (request, reply) => {
    const user = request.user;
    const { id } = request.params;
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
    return reply.code(200).send(updated);
});
// Customers
app.get('/api/v1/customers', async (request, reply) => {
    const businessId = await getAuthorizedBusinessId(request, reply);
    if (!businessId)
        return;
    return await prisma.customer.findMany({
        where: { businessId },
    });
});
app.post('/api/v1/customers', async (request, reply) => {
    const parsed = customerSchema.safeParse(request.body);
    if (!parsed.success) {
        return reply.code(400).send({ error: 'Invalid customer payload' });
    }
    const businessId = await getAuthorizedBusinessId(request, reply, parsed.data.businessId);
    if (!businessId)
        return;
    try {
        await assertBusinessQuotaAvailable(businessId, 'customers');
    }
    catch (error) {
        if (replyWithQuotaError(reply, error))
            return;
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
    if (!businessId)
        return;
    return await prisma.supplier.findMany({
        where: { businessId },
    });
});
app.post('/api/v1/suppliers', async (request, reply) => {
    const parsed = supplierSchema.safeParse(request.body);
    if (!parsed.success) {
        return reply.code(400).send({ error: 'Invalid supplier payload' });
    }
    const businessId = await getAuthorizedBusinessId(request, reply, parsed.data.businessId);
    if (!businessId)
        return;
    try {
        await assertBusinessQuotaAvailable(businessId, 'suppliers');
    }
    catch (error) {
        if (replyWithQuotaError(reply, error))
            return;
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
    if (!businessId)
        return;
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
    if (!businessId)
        return;
    try {
        await assertBusinessQuotaAvailable(businessId, 'products');
    }
    catch (error) {
        if (replyWithQuotaError(reply, error))
            return;
        throw error;
    }
    if (parsed.data.barcodeEnabled || (parsed.data.barcode && parsed.data.barcode.trim().length > 0)) {
        const status = await getBusinessSubscriptionStatus(businessId);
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
    if (!businessId)
        return;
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
    if (!businessId)
        return;
    if (!(await validateBusinessReferences(businessId, [
        { model: 'customer', id: parsed.data.customerId },
        ...parsed.data.items.map((item) => ({
            model: 'product',
            id: item.productId,
        })),
    ], reply)))
        return;
    try {
        await assertBusinessQuotaAvailable(businessId, 'invoices');
    }
    catch (error) {
        if (replyWithQuotaError(reply, error))
            return;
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
    if (!businessId)
        return;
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
    if (!businessId)
        return;
    if (!(await validateBusinessReferences(businessId, [
        { model: 'customer', id: parsed.data.customerId },
        ...parsed.data.items.map((item) => ({
            model: 'product',
            id: item.productId,
        })),
    ], reply)))
        return;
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
    if (!businessId)
        return;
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
    if (!businessId)
        return;
    if (!(await validateBusinessReferences(businessId, [
        { model: 'customer', id: parsed.data.customerId },
        ...parsed.data.items.map((item) => ({
            model: 'product',
            id: item.productId,
        })),
    ], reply)))
        return;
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
    if (!businessId)
        return;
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
    if (!businessId)
        return;
    if (!(await validateBusinessReferences(businessId, [
        { model: 'supplier', id: parsed.data.supplierId },
        ...parsed.data.items.map((item) => ({
            model: 'product',
            id: item.productId,
        })),
    ], reply)))
        return;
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
    if (!businessId)
        return;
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
    if (!businessId)
        return;
    if (!(await validateBusinessReferences(businessId, [
        { model: 'customer', id: parsed.data.customerId },
        ...parsed.data.items.map((item) => ({
            model: 'product',
            id: item.productId,
        })),
    ], reply)))
        return;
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
    if (!businessId)
        return;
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
    if (!businessId)
        return;
    if (!(await validateBusinessReferences(businessId, [
        { model: 'invoice', id: parsed.data.invoiceId },
        partyBusinessReference(parsed.data.partyType, parsed.data.partyId),
        ...parsed.data.items.map((item) => ({
            model: 'product',
            id: item.productId,
        })),
    ], reply)))
        return;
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
    if (!businessId)
        return;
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
    if (!businessId)
        return;
    if (!(await validateBusinessReferences(businessId, [
        { model: 'invoice', id: parsed.data.invoiceId },
        partyBusinessReference(parsed.data.partyType, parsed.data.partyId),
    ], reply)))
        return;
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
    if (!businessId)
        return;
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
    if (!businessId)
        return;
    if (parsed.data.category.trim().toLowerCase() === 'purchase') {
        try {
            await assertBusinessQuotaAvailable(businessId, 'purchases');
        }
        catch (error) {
            if (replyWithQuotaError(reply, error))
                return;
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
    if (!businessId)
        return;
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
    if (!businessId)
        return;
    const account = await prisma.bankAccount.create({
        data: { ...parsed.data, businessId },
    });
    return reply.code(201).send(account);
});
// Cheques
app.get('/api/v1/cheques', async (request, reply) => {
    const businessId = await getAuthorizedBusinessId(request, reply);
    if (!businessId)
        return;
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
    if (!businessId)
        return;
    if (!(await validateBusinessReferences(businessId, [
        { model: 'bankAccount', id: parsed.data.bankAccountId },
        partyBusinessReference(parsed.data.partyType, parsed.data.partyId),
    ], reply)))
        return;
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
    if (!businessId)
        return;
    return await prisma.ledgerEntry.findMany({
        where: { businessId },
        orderBy: { date: 'asc' },
    });
});
async function resolveBusinessIdForSync(request, rawBusinessId) {
    const user = request.user;
    if (!user?.sub) {
        throw new Error('UNAUTHORIZED');
    }
    const isAdmin = user.role === 'admin' || user.role === 'superadmin';
    // 1. If rawBusinessId is provided and is a valid non-numeric CUID
    if (rawBusinessId && !/^\d+$/.test(rawBusinessId) && rawBusinessId !== 'null' && rawBusinessId !== 'undefined') {
        const trimmed = rawBusinessId.trim();
        if (isAdmin) {
            const exists = await prisma.business.findUnique({ where: { id: trimmed } });
            if (exists)
                return exists.id;
        }
        else {
            const owned = await prisma.business.findFirst({
                where: { id: trimmed, ownerId: user.sub },
            });
            if (owned)
                return owned.id;
            // If business exists but belongs to another user, reject unauthorized cross-tenant sync!
            const anyBiz = await prisma.business.findUnique({ where: { id: trimmed } });
            if (anyBiz) {
                throw new Error('ACCESS_DENIED_TO_BUSINESS');
            }
        }
    }
    // 2. If token payload has businessId
    if (user?.businessId) {
        if (isAdmin) {
            const exists = await prisma.business.findUnique({ where: { id: user.businessId } });
            if (exists)
                return exists.id;
        }
        else {
            const owned = await prisma.business.findFirst({
                where: { id: user.businessId, ownerId: user.sub },
            });
            if (owned)
                return owned.id;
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
        if (first)
            return first.id;
    }
    throw new Error('BUSINESS_NOT_FOUND');
}
// Sync Push (Batch or Single)
app.post('/api/v1/sync/push', async (request, reply) => {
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
            const rec = await enqueueSync({ ...item, businessId: resolvedBizId });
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
            const rec = await enqueueSync({ ...item, businessId: resolvedBizId });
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
    const record = await enqueueSync({
        businessId: resolvedBizId,
        entity: parsed.data.entity,
        entityId: parsed.data.entityId,
        op: parsed.data.op,
        payload: parsed.data.payload ?? null,
        idempotencyKey: parsed.data.idempotencyKey ?? null,
    });
    if (record.status === 'failed') {
        return reply.code(422).send({ error: record.lastError || `Failed to process sync for ${record.entity}:${record.entityId}`, record, records: [record] });
    }
    return reply.code(202).send({ accepted: true, record, records: [record] });
});
// Sync Pull (Delta cursor)
app.get('/api/v1/sync/pull', async (request, reply) => {
    const rawBusinessId = String(request.headers['x-business-id'] ?? request.query?.businessId ?? '');
    let businessId;
    try {
        businessId = await resolveBusinessIdForSync(request, rawBusinessId);
    }
    catch (err) {
        return reply.code(400).send({ error: 'Missing or unresolvable business ID' });
    }
    const since = request.query?.since;
    const limit = Math.min(Number(request.query?.limit ?? 100), 500);
    const result = await pullSyncChanges(businessId, since, limit);
    return reply.send(result);
});
// ==========================================
// Phase 3: Tenant Cloud Backup & Restore Engine
// ==========================================
// Upload encrypted backup snapshot
app.post('/api/v1/backup/upload', {
    bodyLimit: MAX_BACKUP_UPLOAD_BODY_BYTES,
}, async (request, reply) => {
    const rawBusinessId = String(request.headers['x-business-id'] ??
        request.body?.businessId ??
        request.user?.businessId ??
        '');
    let businessId;
    try {
        businessId = await resolveBusinessIdForSync(request, rawBusinessId);
    }
    catch {
        return reply.code(400).send({ error: 'Missing businessId in request headers or body' });
    }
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
    const userId = request.user?.sub;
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
    }
    catch (err) {
        if (err instanceof TenantBackupError) {
            return reply.code(err.statusCode).send({ error: err.message });
        }
        request.log.error({ err }, 'Tenant backup upload failed');
        return reply.code(500).send({ error: 'Backup upload failed' });
    }
});
// List tenant backups
app.get('/api/v1/backup/list', async (request, reply) => {
    const rawBusinessId = String(request.headers['x-business-id'] ??
        request.query?.businessId ??
        request.user?.businessId ??
        '');
    let businessId;
    try {
        businessId = await resolveBusinessIdForSync(request, rawBusinessId);
    }
    catch {
        return reply.code(400).send({ error: 'Missing businessId' });
    }
    try {
        const backups = await listTenantBackups(businessId);
        return reply.send({ ok: true, backups });
    }
    catch (err) {
        request.log.error({ err }, 'Tenant backup listing failed');
        return reply.code(500).send({ error: 'Could not list backups' });
    }
});
// Download a specific backup snapshot
app.get('/api/v1/backup/download/:id', async (request, reply) => {
    const rawBusinessId = String(request.headers['x-business-id'] ??
        request.query?.businessId ??
        request.user?.businessId ??
        '');
    let businessId;
    try {
        businessId = await resolveBusinessIdForSync(request, rawBusinessId);
    }
    catch {
        return reply.code(400).send({ error: 'Missing or unauthorized businessId' });
    }
    const backupId = request.params.id;
    try {
        const backup = await getTenantBackup(businessId, backupId);
        return reply.send({ ok: true, backup });
    }
    catch (err) {
        if (err instanceof TenantBackupError) {
            return reply.code(err.statusCode).send({ error: err.message });
        }
        request.log.error({ err }, 'Tenant backup download failed');
        return reply.code(500).send({ error: 'Backup download failed' });
    }
});
// Delete a backup snapshot
app.delete('/api/v1/backup/:id', async (request, reply) => {
    const rawBusinessId = String(request.headers['x-business-id'] ??
        request.query?.businessId ??
        request.user?.businessId ??
        '');
    let businessId;
    try {
        businessId = await resolveBusinessIdForSync(request, rawBusinessId);
    }
    catch {
        return reply.code(400).send({ error: 'Missing or unauthorized businessId' });
    }
    const backupId = request.params.id;
    try {
        const result = await deleteTenantBackup(businessId, backupId);
        return reply.send(result);
    }
    catch (err) {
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
function requireAdminRole(request, reply) {
    const user = request.user;
    if (!user || (user.role !== 'admin' && user.role !== 'superadmin')) {
        reply.code(403).send({ error: 'Access denied: Requires administrator privileges' });
        return false;
    }
    return true;
}
// Admin Authentication Login
app.post('/api/v1/admin/login', async (request, reply) => {
    const adminIp = clientIp(request);
    const blockCheck = adminLoginLimiter.isBlocked(adminIp);
    if (blockCheck.blocked) {
        return reply.code(429).send({
            error: `Too many failed login attempts. Temporarily locked out for ${blockCheck.remainingSeconds ?? 900} seconds.`,
        });
    }
    const parsed = authLoginSchema.safeParse(request.body);
    if (!parsed.success) {
        return reply.code(400).send({ error: 'Invalid login payload' });
    }
    try {
        const result = await loginUser(parsed.data);
        if (result.user.role !== 'admin' && result.user.role !== 'superadmin') {
            adminLoginLimiter.recordFailure(adminIp);
            return reply.code(403).send({ error: 'Access denied: Requires administrator privileges' });
        }
        adminLoginLimiter.recordSuccess(adminIp);
        return reply.send(result);
    }
    catch (error) {
        const res = adminLoginLimiter.recordFailure(adminIp);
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
    if (!requireAdminRole(request, reply))
        return;
    const user = request.user;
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
    if (!requireAdminRole(request, reply))
        return;
    const user = request.user;
    const dbUser = await prisma.user.findUnique({
        where: { id: user.sub },
        select: { id: true, name: true, email: true, role: true, createdAt: true },
    });
    return reply.send(dbUser);
});
// Admin Overview Metrics
app.get('/api/v1/admin/overview', async (request, reply) => {
    if (!requireAdminRole(request, reply))
        return;
    const overview = await getAdminOverview();
    return reply.send(overview);
});
// Businesses Oversight
app.get('/api/v1/admin/businesses', async (request, reply) => {
    if (!requireAdminRole(request, reply))
        return;
    const search = request.query?.search;
    const list = await listAdminBusinesses(search);
    return reply.send(list);
});
app.get('/api/v1/admin/businesses/:id', async (request, reply) => {
    if (!requireAdminRole(request, reply))
        return;
    const { id } = request.params;
    const detail = await getAdminBusinessDetail(id);
    if (!detail) {
        return reply.code(404).send({ error: 'Business not found' });
    }
    return reply.send(detail);
});
// Subscription & License Gate
app.patch('/api/v1/admin/businesses/:id/subscription', async (request, reply) => {
    if (!requireAdminRole(request, reply))
        return;
    const user = request.user;
    const { id } = request.params;
    const subSchema = z.object({
        tier: z.enum(['free', 'trial', 'pro', 'enterprise']).optional(),
        status: z.enum(['active', 'trial', 'grace_period', 'expired']).optional(),
        expiresAt: z.string().nullable().optional(),
        maxDevices: z.number().int().min(1).max(100).optional(),
    });
    const parsed = subSchema.safeParse(request.body);
    if (!parsed.success) {
        return reply.code(400).send({ error: 'Invalid subscription payload', details: parsed.error.issues });
    }
    try {
        const updated = await updateBusinessSubscription(id, parsed.data, user.sub);
        return reply.send(updated);
    }
    catch (err) {
        return reply.code(400).send({ error: err.message });
    }
});
// Users Management
app.get('/api/v1/admin/users', async (request, reply) => {
    if (!requireAdminRole(request, reply))
        return;
    const users = await listAdminUsers();
    return reply.send(users);
});
app.patch('/api/v1/admin/users/:id/role', async (request, reply) => {
    if (!requireAdminRole(request, reply))
        return;
    const user = request.user;
    const { id } = request.params;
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
        const changesSuperadminPrivilege = target.role === 'superadmin' || parsed.data.role === 'superadmin';
        if (changesSuperadminPrivilege && actor.role !== 'superadmin') {
            return reply.code(403).send({
                error: 'Only a superadmin can grant or revoke superadmin privileges',
                code: 'SUPERADMIN_REQUIRED',
            });
        }
        const updated = await updateUserRole(id, parsed.data.role, actor.id);
        return reply.send(updated);
    }
    catch (err) {
        request.log.error({ err }, 'Failed to update user role');
        return reply.code(400).send({ error: 'Unable to update user role' });
    }
});
// System Health & Telemetry
app.get('/api/v1/admin/health', async (request, reply) => {
    if (!requireAdminRole(request, reply))
        return;
    const health = await getSystemHealthTelemetry();
    return reply.send(health);
});
// Cloud Backups
app.post('/api/v1/admin/backups', async (request, reply) => {
    if (!requireAdminRole(request, reply))
        return;
    const user = request.user;
    try {
        const backup = await createDatabaseBackup(user.sub);
        return reply.code(201).send(backup);
    }
    catch (err) {
        return reply.code(500).send({ error: 'Backup creation failed', message: err.message });
    }
});
app.get('/api/v1/admin/backups', async (request, reply) => {
    if (!requireAdminRole(request, reply))
        return;
    const backups = await listDatabaseBackups();
    return reply.send(backups);
});
// Download Backup File
app.get('/api/v1/admin/backups/:filename', async (request, reply) => {
    if (!requireAdminRole(request, reply))
        return;
    const { filename } = request.params;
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
    if (!requireAdminRole(request, reply))
        return;
    const status = request.query?.status;
    const limit = Math.min(Number(request.query?.limit ?? 100), 500);
    const items = await getSyncQueueInspector(status, limit);
    return reply.send(items);
});
app.post('/api/v1/admin/sync/retry/:id', async (request, reply) => {
    if (!requireAdminRole(request, reply))
        return;
    const { id } = request.params;
    try {
        const item = await retrySyncQueueItem(id);
        return reply.send({ success: true, item });
    }
    catch (err) {
        return reply.code(400).send({ error: err.message });
    }
});
// Audit Logs
app.get('/api/v1/admin/audit-logs', async (request, reply) => {
    if (!requireAdminRole(request, reply))
        return;
    const businessId = request.query?.businessId;
    const limit = Math.min(Number(request.query?.limit ?? 100), 500);
    const logs = await getAuditLogs(limit, businessId);
    return reply.send(logs);
});
// Subscriptions & Razorpay Payment Gateway API
const createOrderSchema = z.object({
    businessId: z.string().min(1),
    tier: z.string().min(1),
});
const verifyPaymentSchema = z.object({
    businessId: z.string().min(1),
    orderId: z.string().min(1),
    paymentId: z.string().min(1),
    signature: z.string().min(1),
});
app.get('/api/v1/subscription/plans', async (_request, reply) => {
    return reply.send({
        plans: Object.values(SUBSCRIPTION_PLANS),
    });
});
app.get('/api/v1/subscription/quote', async (request, reply) => {
    const targetTier = request.query?.tier;
    if (!targetTier) {
        return reply.code(400).send({ error: 'Missing tier query parameter' });
    }
    const businessId = await getAuthorizedBusinessId(request, reply);
    if (!businessId)
        return;
    try {
        const quote = await calculateUpgradeQuote(businessId, targetTier);
        return reply.send(quote);
    }
    catch (err) {
        return reply.code(400).send({ error: err.message || 'Failed to calculate upgrade quote' });
    }
});
app.get('/api/v1/subscription/status/:businessId', async (request, reply) => {
    const { businessId } = request.params;
    const authorizedBizId = await getAuthorizedBusinessId(request, reply, businessId);
    if (!authorizedBizId)
        return;
    try {
        const status = await getBusinessSubscriptionStatus(authorizedBizId);
        return reply.send(status);
    }
    catch (err) {
        return reply.code(404).send({ error: err.message || 'Business not found' });
    }
});
app.post('/api/v1/subscription/create-order', async (request, reply) => {
    const parsed = createOrderSchema.safeParse(request.body);
    if (!parsed.success) {
        return reply.code(400).send({ error: 'Invalid order request', details: parsed.error.issues });
    }
    const userId = request.user?.sub;
    const businessId = await getAuthorizedBusinessId(request, reply, parsed.data.businessId);
    if (!businessId)
        return;
    try {
        const orderData = await createSubscriptionOrder({
            businessId,
            tier: parsed.data.tier,
            userId,
        });
        return reply.code(201).send(orderData);
    }
    catch (err) {
        return reply.code(400).send({ error: err.message || 'Failed to create subscription order' });
    }
});
app.post('/api/v1/subscription/verify-payment', async (request, reply) => {
    const parsed = verifyPaymentSchema.safeParse(request.body);
    if (!parsed.success) {
        return reply.code(400).send({ error: 'Invalid verification request', details: parsed.error.issues });
    }
    const userId = request.user?.sub;
    const businessId = await getAuthorizedBusinessId(request, reply, parsed.data.businessId);
    if (!businessId)
        return;
    try {
        const verification = await verifySubscriptionPayment({
            businessId,
            orderId: parsed.data.orderId,
            paymentId: parsed.data.paymentId,
            signature: parsed.data.signature,
            userId,
        });
        return reply.send(verification);
    }
    catch (err) {
        return reply.code(400).send({ error: err.message || 'Payment verification failed' });
    }
});
app.post('/api/v1/subscription/webhook', {
    config: { rawBody: true },
}, async (request, reply) => {
    const signature = request.headers['x-razorpay-signature'];
    if (!signature) {
        return reply.code(400).send({ error: 'Missing x-razorpay-signature header' });
    }
    const eventId = request.headers['x-razorpay-event-id'];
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
    }
    catch (err) {
        return reply.code(400).send({ error: err.message || 'Webhook processing failed' });
    }
});
const start = async () => {
    try {
        await bootstrapAdminUser();
        await seedPlayStoreTestAccount();
        // Customer subscription records are not modified during API startup.
        await app.listen({ port: config.port, host: '0.0.0.0' });
        app.log.info(`Server listening at http://localhost:${config.port}`);
    }
    catch (error) {
        app.log.error(error);
        process.exit(1);
    }
};
if (process.argv[1] && import.meta.url === new URL(`file://${process.argv[1]}`).href) {
    start();
}
