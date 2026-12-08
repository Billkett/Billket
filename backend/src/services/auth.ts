import fs from 'fs';
import path from 'path';
import { hashPassword, verifyPassword } from '../lib/crypto.js';
import { signAccessToken } from '../lib/jwt.js';
import { prisma } from './db.js';
import { config, ALLOWED_GOOGLE_CLIENT_IDS } from '../config.js';
import { TwoFactorService, PLAYSTORE_TEST_PHONES } from './twoFactorService.js';
import { getBusinessSubscriptionStatus } from './subscriptionService.js';
import { getCachedPlan, setCachedPlan } from '../lib/plan_cache.js';

/** Plans that allow one signed-in phone at a time. */
const SINGLE_DEVICE_TIERS = new Set(['free', 'starter']);

/**
 * May this account stay signed in on several phones at once? Silver and above:
 * yes. Free / Starter: one phone (a new sign-in signs the older phone out).
 * Never restricted: the superuser 999999999, the Play Store test / demo store
 * (9999999999, "Billket Superstore") and admins.
 */
/** Plans with continuous multi-phone cloud sync. */
const SYNC_TIERS = new Set(['silver', 'gold', 'business_pro']);
/** Plans with cloud backup & restore (Starter: cloud save, no sync). */
const BACKUP_TIERS = new Set(['starter', 'silver', 'gold', 'business_pro']);

export function isExemptAccount(
  user: { email?: string | null; role?: string | null },
  business: { name?: string | null; phone?: string | null; email?: string | null },
): boolean {
  if (user.role === 'admin' || user.role === 'superadmin') return true;
  const digits = (v: unknown) => String(v ?? '').replace(/\D/g, '');
  const userDigits = digits(String(user.email ?? '').split('@')[0]);
  if (userDigits === '999999999' || userDigits.endsWith('9999999999')) return true;
  if (digits(business.phone).endsWith('9999999999') || digits(business.phone) === '999999999') return true;
  if ((business.name ?? '').trim().toLowerCase() === 'billket superstore') return true;
  return business.email === 'playstore.test@billapp.in' || user.email === 'playstore.test@billapp.in';
}

/**
 * Does this business's plan include [feature]?
 *  - Free: nothing in the cloud (everything stays on the phone).
 *  - Starter: cloud backup & restore, no sync.
 *  - Silver and above: backup and multi-phone sync.
 * Exempt accounts (999999999, demo store, admins) always may. Nothing is ever
 * deleted when a plan does not include a feature; the request is just refused.
 */
export async function planAllowsCloud(businessId: string, feature: 'sync' | 'backup'): Promise<boolean> {
  const key = `${businessId}:${feature}`;
  const hit = getCachedPlan(key);
  if (hit !== undefined) return hit;
  const ok = await planAllowsCloudUncached(businessId, feature);
  setCachedPlan(key, ok);
  return ok;
}

async function planAllowsCloudUncached(businessId: string, feature: 'sync' | 'backup'): Promise<boolean> {
  try {
    const business = await prisma.business.findUnique({
      where: { id: businessId },
      select: { id: true, name: true, phone: true, email: true, owner: { select: { email: true, role: true } } },
    });
    if (!business) return false;
    if (isExemptAccount(business.owner ?? {}, business)) return true;
    const status = await getBusinessSubscriptionStatus(business.id, prisma, { planOnly: true });
    return (feature === 'sync' ? SYNC_TIERS : BACKUP_TIERS).has(String(status.tier));
  } catch {
    return true; // never lock anyone out because of a lookup problem
  }
}

export async function allowsManyPhones(
  user: { email?: string | null; role?: string | null },
  business: { id: string; name?: string | null; phone?: string | null; email?: string | null },
): Promise<boolean> {
  if (user.role === 'admin' || user.role === 'superadmin') return true;
  const digits = (v: unknown) => String(v ?? '').replace(/\D/g, '');
  const userDigits = digits(String(user.email ?? '').split('@')[0]);
  if (userDigits === '999999999' || userDigits.endsWith('9999999999')) return true;
  if (digits(business.phone).endsWith('9999999999') || digits(business.phone) === '999999999') return true;
  if ((business.name ?? '').trim().toLowerCase() === 'billket superstore') return true;
  if (business.email === 'playstore.test@billapp.in' || user.email === 'playstore.test@billapp.in') return true;
  try {
    const status = await getBusinessSubscriptionStatus(business.id, prisma, { planOnly: true });
    return !SINGLE_DEVICE_TIERS.has(String(status.tier));
  } catch {
    return true; // never lock anyone out because of a lookup problem
  }
}

/** The token version for a new sign-in: on one-phone plans it is raised, which
 *  ends the session on any other phone. */
async function tokenVersionForNewSignIn(
  user: { id: string; email?: string | null; role?: string | null; tokenVersion: number },
  business: { id: string; name?: string | null; phone?: string | null; email?: string | null },
): Promise<number> {
  if (await allowsManyPhones(user, business)) return user.tokenVersion;
  const updated = await prisma.user.update({
    where: { id: user.id },
    data: { tokenVersion: { increment: 1 } },
    select: { tokenVersion: true },
  });
  return updated.tokenVersion;
}

export async function registerUser(input: {
  name: string;
  email: string;
  password: string;
  businessName?: string;
}) {
  const cleanEmail = input.email.trim().toLowerCase();
  const existing = await prisma.user.findUnique({ where: { email: cleanEmail } });
  if (existing) {
    throw new Error('USER_EXISTS');
  }

  const user = await prisma.user.create({
    data: {
      name: input.name.trim(),
      email: cleanEmail,
      passwordHash: await hashPassword(input.password),
      role: 'owner',
    },
  });

  // Provision dedicated tenant space for the new user
  const business = await prisma.business.create({
    data: {
      name: input.businessName?.trim() || `${user.name}'s Business`,
      ownerName: user.name,
      email: cleanEmail,
      ownerId: user.id,
      subscriptionTier: 'free',
      subscriptionStatus: 'active',
    },
  });

  const token = signAccessToken({
    sub: user.id,
    email: user.email,
    role: user.role,
    businessId: business.id,
    tokenVersion: user.tokenVersion,
  });

  return {
    token,
    user: {
      id: user.id,
      name: user.name,
      displayName: user.name,
      email: user.email,
      role: user.role,
      provider: 'emailPassword',
    },
    business: {
      id: business.id,
      name: business.name,
    },
  };
}

export async function loginUser(input: { email: string; password: string }) {
  const cleanEmail = input.email.trim().toLowerCase();
  const user = await prisma.user.findUnique({
    where: { email: cleanEmail },
    include: { businesses: true },
  });
  if (!user) {
    throw new Error('INVALID_CREDENTIALS');
  }

  const valid = await verifyPassword(input.password, user.passwordHash);
  if (!valid) {
    throw new Error('INVALID_CREDENTIALS');
  }

  // Ensure default business tenant space exists
  let business = user.businesses[0];
  if (!business) {
    business = await prisma.business.create({
      data: {
        name: `${user.name}'s Business`,
        ownerName: user.name,
        email: user.email,
        ownerId: user.id,
        subscriptionTier: 'free',
        subscriptionStatus: 'active',
      },
    });
  }

  const token = signAccessToken({
    sub: user.id,
    email: user.email,
    role: user.role,
    businessId: business.id,
    tokenVersion: await tokenVersionForNewSignIn(user, business),
  });

  return {
    token,
    user: {
      id: user.id,
      name: user.name,
      displayName: user.name,
      email: user.email,
      role: user.role,
      provider: 'emailPassword',
    },
    business: {
      id: business.id,
      name: business.name,
    },
  };
}

export async function verifyGoogleIdToken(
  idToken: string,
  fallback?: { email?: string; name?: string; avatarUrl?: string }
): Promise<{
  email: string;
  name: string;
  avatarUrl?: string;
  googleId: string;
}> {
  // Test / Mock deterministic bypass for automated test suites and simulation ONLY in non-production
  if (config.nodeEnv !== 'production' && (idToken.startsWith('mock_') || idToken.startsWith('local_') || config.nodeEnv === 'test')) {
    const email = fallback?.email || 'mock.google.user@example.com';
    const name = fallback?.name || (email ? email.split('@')[0] : 'Mock Google User');
    return {
      email,
      name,
      avatarUrl: fallback?.avatarUrl,
      googleId: idToken.slice(0, 32),
    };
  }

  if (config.nodeEnv === 'production' && (idToken.startsWith('mock_') || idToken.startsWith('local_'))) {
    throw new Error('MOCK_TOKENS_PROHIBITED_IN_PRODUCTION');
  }

  // Cryptographically verify the Google ID token via Google's OAuth2 tokeninfo endpoint
  const url = `https://oauth2.googleapis.com/tokeninfo?id_token=${encodeURIComponent(idToken)}`;
  const response = await fetch(url);
  if (!response.ok) {
    throw new Error('INVALID_GOOGLE_TOKEN');
  }

  const payload = (await response.json()) as {
    iss?: string;
    aud?: string;
    azp?: string;
    sub?: string;
    email?: string;
    email_verified?: string | boolean;
    name?: string;
    picture?: string;
  };

  // 1. Verify token issuer
  if (payload.iss !== 'accounts.google.com' && payload.iss !== 'https://accounts.google.com') {
    throw new Error('INVALID_TOKEN_ISSUER');
  }

  // 2. Verify audience matches one of our authorized Google Client IDs
  const matchesAudience =
    (payload.aud && ALLOWED_GOOGLE_CLIENT_IDS.includes(payload.aud)) ||
    (payload.azp && ALLOWED_GOOGLE_CLIENT_IDS.includes(payload.azp));

  if (!matchesAudience) {
    throw new Error('UNAUTHORIZED_CLIENT_AUDIENCE');
  }

  // 3. Ensure email is verified by Google
  const isEmailVerified = payload.email_verified === true || payload.email_verified === 'true';
  if (!isEmailVerified || !payload.email) {
    throw new Error('UNVERIFIED_GOOGLE_EMAIL');
  }

  return {
    email: payload.email,
    name: payload.name || payload.email.split('@')[0],
    avatarUrl: payload.picture,
    googleId: payload.sub || idToken.slice(0, 32),
  };
}

export async function googleAuth(input: {
  email?: string;
  name?: string;
  avatarUrl?: string;
  googleId?: string;
  idToken?: string;
  businessName?: string;
}) {
  let email = input.email;
  let name = input.name;
  let avatarUrl = input.avatarUrl;
  let googleId = input.googleId;

  // Cryptographic token verification
  if (input.idToken) {
    const verified = await verifyGoogleIdToken(input.idToken, { email, name, avatarUrl });
    // When verified against Google or in production, enforce claims directly from the verified token
    if (config.nodeEnv !== 'test' || !email) {
      email = verified.email;
      name = verified.name;
      avatarUrl = verified.avatarUrl ?? avatarUrl;
      googleId = verified.googleId;
    }
  } else if (config.nodeEnv === 'production') {
    throw new Error('MISSING_GOOGLE_ID_TOKEN');
  }

  if (!email || !name) {
    throw new Error('INVALID_AUTH_PAYLOAD');
  }

  let user = await prisma.user.findUnique({
    where: { email },
    include: { businesses: true },
  });

  if (!user) {
    user = await prisma.user.create({
      data: {
        name,
        email,
        passwordHash: `GOOGLE_AUTH_${googleId ?? Date.now()}`,
        role: 'owner',
      },
      include: { businesses: true },
    });
  }

  // Ensure default business tenant exists
  let business = user.businesses[0];
  if (!business) {
    business = await prisma.business.create({
      data: {
        name: input.businessName || `${name}'s Business`,
        ownerName: name,
        email,
        ownerId: user.id,
        subscriptionTier: 'free',
        subscriptionStatus: 'active',
      },
    });
  }

  const token = signAccessToken({
    sub: user.id,
    email: user.email,
    role: user.role,
    businessId: business.id,
    tokenVersion: await tokenVersionForNewSignIn(user, business),
  });

  return {
    token,
    user: {
      id: user.id,
      name: user.name,
      displayName: user.name,
      email: user.email,
      role: user.role,
      avatarUrl: avatarUrl ?? input.avatarUrl,
      photoUrl: avatarUrl ?? input.avatarUrl,
      display_name: user.name,
      provider: 'google',
    },
    business: {
      id: business.id,
      name: business.name,
    },
  };
}

export async function phoneAuth(input: {
  phone: string;
  otp: string;
  sessionId?: string;
  name?: string;
}) {
  const cleanPhone = TwoFactorService.getInstance().cleanPhone(input.phone);
  if (!TwoFactorService.getInstance().isValidIndianPhone(cleanPhone)) {
    throw new Error('INVALID_PHONE_NUMBER');
  }

  const verifyResult = await TwoFactorService.getInstance().verifyOtp(
    cleanPhone,
    input.otp,
    input.sessionId,
  );

  if (!verifyResult.success) {
    throw new Error(verifyResult.message || 'INVALID_OTP');
  }

  const isPlayStoreTest = PLAYSTORE_TEST_PHONES.has(cleanPhone);
  const dummyEmail = isPlayStoreTest
    ? 'playstore.test@billapp.in'
    : `${cleanPhone}@phone.billapp.in`;

  let user = await prisma.user.findFirst({
    where: {
      OR: [
        { email: dummyEmail },
        { email: `${cleanPhone}@phone.billapp.in` },
      ],
    },
    include: { businesses: true },
  });

  // If user wasn't found by dummy email, check if any existing business was registered with this phone number
  if (!user) {
    const existingBiz = await prisma.business.findFirst({
      where: { phone: cleanPhone },
      include: { owner: { include: { businesses: true } } },
    });
    if (existingBiz?.owner) {
      user = existingBiz.owner;
    }
  }

  if (!user) {
    user = await prisma.user.create({
      data: {
        name: isPlayStoreTest ? 'Google Play Reviewer' : (input.name || `User ${cleanPhone.slice(-4)}`),
        email: dummyEmail,
        passwordHash: 'PHONE_OTP_AUTH',
        role: 'owner',
      },
      include: { businesses: true },
    });
  }

  // Prioritize a business that already has GST details configured
  let business = user.businesses.find((b) => b.gstin != null && b.gstin.trim() !== '') || user.businesses[0];
  if (!business) {
    business = await prisma.business.create({
      data: {
        name: isPlayStoreTest ? 'Billket Superstore' : `${user.name}'s Business`,
        ownerName: user.name,
        phone: cleanPhone,
        email: dummyEmail,
        gstin: isPlayStoreTest ? '29AABCU9603R1ZM' : null,
        address: isPlayStoreTest ? 'Shop #12, MG Road Commercial Complex' : null,
        city: isPlayStoreTest ? 'Bengaluru' : null,
        state: isPlayStoreTest ? 'Karnataka' : null,
        pinCode: isPlayStoreTest ? '560001' : null,
        country: 'India',
        taxRegistered: true,
        invoicePrefix: 'INV',
        subscriptionTier: isPlayStoreTest ? 'pro' : 'free',
        subscriptionStatus: 'active',
        subscriptionExpiresAt: null,
        maxDevices: 10,
        ownerId: user.id,
      },
    });
  } else if (isPlayStoreTest && business.subscriptionTier !== 'pro') {
    business = await prisma.business.update({
      where: { id: business.id },
      data: {
        subscriptionTier: 'pro',
        subscriptionStatus: 'active',
        subscriptionExpiresAt: null,
      },
    });
  } else if (!isPlayStoreTest && business.subscriptionTier !== 'free' && (!business.subscriptionExpiresAt || new Date(business.subscriptionExpiresAt).getTime() < Date.now())) {
    business = await prisma.business.update({
      where: { id: business.id },
      data: {
        subscriptionTier: 'free',
        subscriptionExpiresAt: null,
      },
    });
  }

  const token = signAccessToken({
    sub: user.id,
    email: user.email,
    role: user.role,
    businessId: business.id,
    tokenVersion: await tokenVersionForNewSignIn(user, business),
  });

  return {
    token,
    user: {
      id: user.id,
      name: user.name,
      displayName: user.name,
      email: user.email,
      phone: cleanPhone,
      role: user.role,
      provider: 'phone',
    },
    business: {
      id: business.id,
      name: business.name,
    },
  };
}

/**
 * Permanently deletes a user, all businesses owned by the user, and all child
 * relational data (invoices, customers, suppliers, inventory, backups) from the system.
 */
export async function deleteUserAccount(userId: string): Promise<void> {
  const user = await prisma.user.findUnique({
    where: { id: userId },
    include: { businesses: true },
  });

  if (!user) {
    throw new Error('USER_NOT_FOUND');
  }

  const businessIds = user.businesses.map((b) => b.id);

  await prisma.$transaction(async (tx) => {
    if (businessIds.length > 0) {
      // 1. Delete invoice items & invoices
      await tx.invoiceItem.deleteMany({
        where: { invoice: { businessId: { in: businessIds } } },
      });
      await tx.invoice.deleteMany({
        where: { businessId: { in: businessIds } },
      });

      // 2. Delete quotations & items
      await tx.quotationItem.deleteMany({
        where: { quotation: { businessId: { in: businessIds } } },
      });
      await tx.quotation.deleteMany({
        where: { businessId: { in: businessIds } },
      });

      // 3. Delete sales orders & items
      await tx.salesOrderItem.deleteMany({
        where: { order: { businessId: { in: businessIds } } },
      });
      await tx.salesOrder.deleteMany({
        where: { businessId: { in: businessIds } },
      });

      // 4. Delete purchase orders & items
      await tx.purchaseOrderItem.deleteMany({
        where: { order: { businessId: { in: businessIds } } },
      });
      await tx.purchaseOrder.deleteMany({
        where: { businessId: { in: businessIds } },
      });

      // 5. Delete delivery challans & items
      await tx.deliveryChallanItem.deleteMany({
        where: { challan: { businessId: { in: businessIds } } },
      });
      await tx.deliveryChallan.deleteMany({
        where: { businessId: { in: businessIds } },
      });

      // 6. Delete returns & items
      await tx.returnItem.deleteMany({
        where: { return: { businessId: { in: businessIds } } },
      });
      await tx.return.deleteMany({
        where: { businessId: { in: businessIds } },
      });

      // 7. Delete stock moves, serial numbers, batches
      await tx.stockMove.deleteMany({
        where: { businessId: { in: businessIds } },
      });
      await tx.serialNumber.deleteMany({
        where: { product: { businessId: { in: businessIds } } },
      });
      await tx.batch.deleteMany({
        where: { product: { businessId: { in: businessIds } } },
      });

      // 8. Delete financial transactions & operational records
      await tx.payment.deleteMany({
        where: { businessId: { in: businessIds } },
      });
      await tx.expense.deleteMany({
        where: { businessId: { in: businessIds } },
      });
      await tx.cheque.deleteMany({
        where: { businessId: { in: businessIds } },
      });
      await tx.bankAccount.deleteMany({
        where: { businessId: { in: businessIds } },
      });
      await tx.ledgerEntry.deleteMany({
        where: { businessId: { in: businessIds } },
      });
      await tx.syncQueueItem.deleteMany({
        where: { businessId: { in: businessIds } },
      });
      await tx.subscriptionOrder.deleteMany({
        where: { businessId: { in: businessIds } },
      });
      await tx.unitConversion.deleteMany({
        where: { businessId: { in: businessIds } },
      });

      // 9. Delete master records
      await tx.customer.deleteMany({
        where: { businessId: { in: businessIds } },
      });
      await tx.supplier.deleteMany({
        where: { businessId: { in: businessIds } },
      });
      await tx.product.deleteMany({
        where: { businessId: { in: businessIds } },
      });

      // 10. Delete business audit logs
      await tx.auditLog.deleteMany({
        where: { businessId: { in: businessIds } },
      });

      // 11. Delete the businesses
      await tx.business.deleteMany({
        where: { id: { in: businessIds } },
      });
    }

    // 12. Delete user audit logs
    await tx.auditLog.deleteMany({
      where: { actorId: userId },
    });

    // 13. Delete user record
    await tx.user.delete({
      where: { id: userId },
    });
  });

  // 14. Purge tenant filesystem backups if any
  try {
    const backupsBaseDir = path.resolve(process.cwd(), 'backups', 'tenants');
    for (const bId of businessIds) {
      const bDir = path.join(backupsBaseDir, bId);
      if (fs.existsSync(bDir)) {
        fs.rmSync(bDir, { recursive: true, force: true });
      }
    }
  } catch (err) {
    console.error('[account delete] backup folders not removed:', err);
  }
}

