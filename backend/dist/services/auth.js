import { hashPassword, verifyPassword } from '../lib/crypto.js';
import { signAccessToken } from '../lib/jwt.js';
import { prisma } from './db.js';
import { config, ALLOWED_GOOGLE_CLIENT_IDS } from '../config.js';
import { TwoFactorService, PLAYSTORE_TEST_PHONES } from './twoFactorService.js';
import { getBusinessSubscriptionStatus } from './subscriptionService.js';
import { getCachedPlan, setCachedPlan } from '../lib/plan_cache.js';
/** Plans that allow one signed-in phone at a time. */
const SINGLE_DEVICE_TIERS = new Set(['free', 'starter']);
const DESKTOP_SIGN_IN = new Set(['web', 'windows', 'macos', 'linux']);
/**
 * May this account stay signed in on several phones at once? Silver and above:
 * yes. Free / Starter: one phone (a new sign-in signs the older phone out).
 * Never restricted: the superuser 999999999, the Play Store test / demo store
 * (9999999999, "Billket Superstore") and admins.
 */
/** Plans with continuous multi-phone cloud sync. */
// Billket is online-only: every plan keeps its data in the cloud database
// (Free and Starter on one phone; multiple phones and the web from Silver).
const SYNC_TIERS = new Set(['free', 'starter', 'silver', 'gold', 'business_pro']);
/** Plans with cloud backup & restore (Starter: cloud save, no sync). */
const BACKUP_TIERS = new Set(['starter', 'silver', 'gold', 'business_pro']);
export function isExemptAccount(user, business) {
    if (user.role === 'admin' || user.role === 'superadmin')
        return true;
    const digits = (v) => String(v ?? '').replace(/\D/g, '');
    const userDigits = digits(String(user.email ?? '').split('@')[0]);
    if (userDigits === '999999999' || userDigits.endsWith('9999999999'))
        return true;
    if (digits(business.phone).endsWith('9999999999') || digits(business.phone) === '999999999')
        return true;
    if ((business.name ?? '').trim().toLowerCase() === 'billket superstore')
        return true;
    return business.email === 'playstore.test@billapp.in' || user.email === 'playstore.test@billapp.in';
}
/**
 * Does this business's plan include [feature]?
 *  - Sync (the cloud database): every plan; Billket works online only.
 *  - Backup & restore of the phone file: Starter and above.
 *  - Silver and above: backup and multi-phone sync.
 * Exempt accounts (999999999, demo store, admins) always may. Nothing is ever
 * deleted when a plan does not include a feature; the request is just refused.
 */
export async function planAllowsCloud(businessId, feature) {
    const key = `${businessId}:${feature}`;
    const hit = getCachedPlan(key);
    if (hit !== undefined)
        return hit;
    const ok = await planAllowsCloudUncached(businessId, feature);
    setCachedPlan(key, ok);
    return ok;
}
async function planAllowsCloudUncached(businessId, feature) {
    try {
        const business = await prisma.business.findUnique({
            where: { id: businessId },
            select: { id: true, name: true, phone: true, email: true, owner: { select: { email: true, role: true } } },
        });
        if (!business)
            return false;
        if (isExemptAccount(business.owner ?? {}, business))
            return true;
        const status = await getBusinessSubscriptionStatus(business.id, prisma, { planOnly: true });
        return (feature === 'sync' ? SYNC_TIERS : BACKUP_TIERS).has(String(status.tier));
    }
    catch {
        return true; // never lock anyone out because of a lookup problem
    }
}
export async function allowsManyPhones(user, business) {
    if (user.role === 'admin' || user.role === 'superadmin')
        return true;
    const digits = (v) => String(v ?? '').replace(/\D/g, '');
    const userDigits = digits(String(user.email ?? '').split('@')[0]);
    if (userDigits === '999999999' || userDigits.endsWith('9999999999'))
        return true;
    if (digits(business.phone).endsWith('9999999999') || digits(business.phone) === '999999999')
        return true;
    if ((business.name ?? '').trim().toLowerCase() === 'billket superstore')
        return true;
    if (business.email === 'playstore.test@billapp.in' || user.email === 'playstore.test@billapp.in')
        return true;
    try {
        const status = await getBusinessSubscriptionStatus(business.id, prisma, { planOnly: true });
        return !SINGLE_DEVICE_TIERS.has(String(status.tier));
    }
    catch {
        return true; // never lock anyone out because of a lookup problem
    }
}
/** The token version for a new sign-in: on one-phone plans it is raised, which
 *  ends the session on any other phone. */
async function tokenVersionForNewSignIn(user, business, platform) {
    // A browser / computer sign-in never ends the phone's session: on one-phone
    // plans the web is closed anyway (upgrade screen), so it is not a device.
    if (platform && DESKTOP_SIGN_IN.has(platform.toLowerCase()))
        return user.tokenVersion;
    if (await allowsManyPhones(user, business))
        return user.tokenVersion;
    const updated = await prisma.user.update({
        where: { id: user.id },
        data: { tokenVersion: { increment: 1 } },
        select: { tokenVersion: true },
    });
    return updated.tokenVersion;
}
export async function registerUser(input) {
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
        authAt: Math.floor(Date.now() / 1000), // when the person actually signed in (refresh does not renew it)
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
export async function loginUser(input) {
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
        authAt: Math.floor(Date.now() / 1000), // when the person actually signed in (refresh does not renew it)
        sub: user.id,
        email: user.email,
        role: user.role,
        businessId: business.id,
        tokenVersion: await tokenVersionForNewSignIn(user, business, input.platform),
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
export async function verifyGoogleIdToken(idToken, fallback) {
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
    const payload = (await response.json());
    // 1. Verify token issuer
    if (payload.iss !== 'accounts.google.com' && payload.iss !== 'https://accounts.google.com') {
        throw new Error('INVALID_TOKEN_ISSUER');
    }
    // 2. Verify audience matches one of our authorized Google Client IDs
    const matchesAudience = (payload.aud && ALLOWED_GOOGLE_CLIENT_IDS.includes(payload.aud)) ||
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
export async function googleAuth(input) {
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
    }
    else if (config.nodeEnv === 'production') {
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
        authAt: Math.floor(Date.now() / 1000), // when the person actually signed in (refresh does not renew it)
        sub: user.id,
        email: user.email,
        role: user.role,
        businessId: business.id,
        tokenVersion: await tokenVersionForNewSignIn(user, business, input.platform),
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
export async function phoneAuth(input) {
    const cleanPhone = TwoFactorService.getInstance().cleanPhone(input.phone);
    if (!TwoFactorService.getInstance().isValidIndianPhone(cleanPhone)) {
        throw new Error('INVALID_PHONE_NUMBER');
    }
    const verifyResult = await TwoFactorService.getInstance().verifyOtp(cleanPhone, input.otp, input.sessionId);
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
    if (!user && input.existingOnly) {
        // The code proved they own this number, so saying "no account" leaks nothing.
        throw new Error('NO_ACCOUNT');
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
    }
    else if (isPlayStoreTest && business.subscriptionTier !== 'pro') {
        business = await prisma.business.update({
            where: { id: business.id },
            data: {
                subscriptionTier: 'pro',
                subscriptionStatus: 'active',
                subscriptionExpiresAt: null,
            },
        });
    }
    else if (!isPlayStoreTest && business.subscriptionTier !== 'free' && (!business.subscriptionExpiresAt || new Date(business.subscriptionExpiresAt).getTime() < Date.now())) {
        business = await prisma.business.update({
            where: { id: business.id },
            data: {
                subscriptionTier: 'free',
                subscriptionExpiresAt: null,
            },
        });
    }
    const token = signAccessToken({
        authAt: Math.floor(Date.now() / 1000), // when the person actually signed in (refresh does not renew it)
        sub: user.id,
        email: user.email,
        role: user.role,
        businessId: business.id,
        tokenVersion: await tokenVersionForNewSignIn(user, business, input.platform),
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
/** Kept for older callers: deletes the account the new, complete way. */
export async function deleteUserAccount(userId) {
    const { deleteAccount } = await import('./accountDeletion.js');
    await deleteAccount(userId);
}
