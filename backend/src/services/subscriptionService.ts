import crypto from 'crypto';
import { invoiceAndEmail, normalizeGstin, isValidGstin, cleanReferrer } from './subscriptionInvoice.js';
import Razorpay from 'razorpay';
import { config } from '../config.js';
import { prisma } from './db.js';
import { clearPlanCache } from '../lib/plan_cache.js';

export interface PlanFeatureMatrix {
  id: string;
  name: string;
  tier: 'free' | 'starter' | 'silver' | 'gold' | 'business_pro';
  priceInInr: number;
  amountInPaise: number;
  currency: string;
  billingCycle: 'annual';
  badge?: string;
  popular?: boolean;
  limits: {
    salesInvoicesPerYear: number; // -1 = Unlimited
    purchasesPerYear: number;     // -1 = Unlimited
    customers: number;            // -1 = Unlimited
    suppliers: number;            // -1 = Unlimited
    items: number;                // -1 = Unlimited
    companies: number;
    staffUsers: number;           // -1 = Unlimited
    eWayBillsPerMonth: number;    // -1 = Unlimited
    whatsAppInvoicesPerMonth: number; // -1 = Unlimited
    restoreDeletedTransactionsCount: number; // -1 = Unlimited
  };
  features: {
    android: boolean;
    windowsDesktop: boolean;
    gstBilling: boolean;
    nonGstBilling: boolean;
    salesReturn: boolean;
    purchaseReturn: boolean;
    estimateQuotation: boolean;
    salesOrder: boolean;
    purchaseOrder: boolean;
    deliveryChallan: boolean;
    stockManagement: 'basic' | 'advanced';
    multiplePricing: boolean;
    discount: boolean;
    barcode: boolean;
    lowStockAlert: boolean;
    stockTransfer: boolean;
    expenseManagement: boolean;
    receivablePayable: boolean;
    paymentReminder: boolean;
    gstReports: boolean;
    eInvoice: boolean;
    eWayBill: boolean;
    profitLoss: 'none' | 'basic' | 'advanced';
    partyWiseProfitLoss: boolean;
    balanceSheet: boolean;
    accountingModule: boolean;
    bankManagement: boolean;
    tallyExport: boolean;
    whatsAppPaymentReminder: boolean;
    multiDeviceSync: boolean;
    userPermissions: 'none' | 'basic' | 'advanced';
    customerLoyalty: boolean;
    advancedReports: boolean;
    excelExport: boolean;
    dataBackup: 'none' | 'daily' | 'automatic';
    restoreDeletedTransactions: boolean;
    prioritySupport: boolean;
    personalRM: boolean;
    nearExpiryAlert: boolean;
    invoiceSetting: boolean;
  };
  highlights: string[];
}

export const SUBSCRIPTION_PLANS: Record<string, PlanFeatureMatrix> = {
  free: {
    id: 'free',
    name: 'Free Plan',
    tier: 'free',
    priceInInr: 0,
    amountInPaise: 0,
    currency: 'INR',
    billingCycle: 'annual',
    limits: {
      salesInvoicesPerYear: 10,
      purchasesPerYear: 10,
      customers: 50,
      suppliers: 50,
      items: 100,
      companies: 1,
      staffUsers: 1,
      eWayBillsPerMonth: 0,
      whatsAppInvoicesPerMonth: 20,
      restoreDeletedTransactionsCount: 0,
    },
    features: {
      android: true,
      windowsDesktop: false,
      gstBilling: true,
      nonGstBilling: true,
      salesReturn: false,
      purchaseReturn: false,
      estimateQuotation: false,
      salesOrder: false,
      purchaseOrder: false,
      deliveryChallan: false,
      stockManagement: 'basic',
      multiplePricing: false,
      discount: true,
      barcode: false,
      lowStockAlert: false,
      stockTransfer: false,
      expenseManagement: true,
      receivablePayable: true,
      paymentReminder: false,
      gstReports: true,
      eInvoice: false,
      eWayBill: false,
      profitLoss: 'none',
      partyWiseProfitLoss: false,
      balanceSheet: false,
      accountingModule: false,
      bankManagement: false,
      tallyExport: false,
      whatsAppPaymentReminder: false,
      multiDeviceSync: false,
      userPermissions: 'none',
      customerLoyalty: false,
      advancedReports: false,
      excelExport: false,
      dataBackup: 'none',
      restoreDeletedTransactions: false,
      prioritySupport: false,
      personalRM: false,
      nearExpiryAlert: false,
      invoiceSetting: false,
    },
    highlights: [
      'Up to 10 Sales Invoices & 10 Purchases',
      '50 Customers & 50 Suppliers',
      '100 Item Catalog with Basic Stock',
      'GST & Non-GST Billing',
      '20 WhatsApp Invoices/month',
    ],
  },

  starter: {
    id: 'starter',
    name: 'Starter Plan',
    tier: 'starter',
    priceInInr: 799,
    amountInPaise: 79900,
    currency: 'INR',
    billingCycle: 'annual',
    limits: {
      salesInvoicesPerYear: -1,
      purchasesPerYear: -1,
      customers: 500,
      suppliers: 500,
      items: 1000,
      companies: 1,
      staffUsers: 1,
      eWayBillsPerMonth: 0,
      whatsAppInvoicesPerMonth: 500,
      restoreDeletedTransactionsCount: 0,
    },
    features: {
      android: true,
      windowsDesktop: false,
      gstBilling: true,
      nonGstBilling: true,
      salesReturn: true,
      purchaseReturn: true,
      estimateQuotation: true,
      salesOrder: false,
      purchaseOrder: false,
      deliveryChallan: false,
      stockManagement: 'basic',
      multiplePricing: true,
      discount: true,
      barcode: false,
      lowStockAlert: false,
      stockTransfer: false,
      expenseManagement: true,
      receivablePayable: true,
      paymentReminder: true,
      gstReports: true,
      eInvoice: false,
      eWayBill: false,
      profitLoss: 'basic',
      partyWiseProfitLoss: false,
      balanceSheet: false,
      accountingModule: false,
      bankManagement: false,
      tallyExport: false,
      whatsAppPaymentReminder: false,
      multiDeviceSync: false,
      userPermissions: 'none',
      customerLoyalty: false,
      advancedReports: true,
      excelExport: true,
      dataBackup: 'daily',
      restoreDeletedTransactions: false,
      prioritySupport: false,
      personalRM: false,
      nearExpiryAlert: false,
      invoiceSetting: false,
    },
    highlights: [
      'Unlimited Sales & Purchases',
      'Sales & Purchase Returns + Estimates/Quotations',
      '500 Customers & 500 Suppliers, 1,000 Items',
      'Multiple Price Lists & Payment Reminders',
      '500 WhatsApp Invoices/month & Cloud Backups',
    ],
  },

  silver: {
    id: 'silver',
    name: 'Silver Plan',
    tier: 'silver',
    priceInInr: 1699,
    amountInPaise: 169900,
    currency: 'INR',
    billingCycle: 'annual',
    badge: 'Most Popular',
    popular: true,
    limits: {
      salesInvoicesPerYear: -1,
      purchasesPerYear: -1,
      customers: 2500,
      suppliers: 2500,
      items: 5000,
      companies: 2,
      staffUsers: 2,
      eWayBillsPerMonth: 10,
      whatsAppInvoicesPerMonth: -1,
      restoreDeletedTransactionsCount: 2,
    },
    features: {
      android: true,
      windowsDesktop: false, // web app in a browser is Gold and up (2026-12-13); Silver is phones only
      gstBilling: true,
      nonGstBilling: true,
      salesReturn: true,
      purchaseReturn: true,
      estimateQuotation: true,
      salesOrder: true,
      purchaseOrder: true,
      deliveryChallan: true,
      stockManagement: 'advanced',
      multiplePricing: true,
      discount: true,
      barcode: true,
      lowStockAlert: true,
      stockTransfer: true,
      expenseManagement: true,
      receivablePayable: true,
      paymentReminder: true,
      gstReports: true,
      eInvoice: true,
      eWayBill: true,
      profitLoss: 'basic',
      partyWiseProfitLoss: false,
      balanceSheet: false,
      accountingModule: false,
      bankManagement: true,
      tallyExport: true,
      whatsAppPaymentReminder: true,
      multiDeviceSync: true,
      userPermissions: 'basic',
      customerLoyalty: false,
      advancedReports: true,
      excelExport: true,
      dataBackup: 'automatic',
      restoreDeletedTransactions: true,
      prioritySupport: false,
      personalRM: false,
      nearExpiryAlert: false,
      invoiceSetting: true,
    },
    highlights: [
      'Sales/Purchase Orders & Delivery Challan',
      'Barcode Scanning & Low Stock Alerts',
      'Government E-Invoice IRN & 10 E-Way Bills/mo',
      'Bank Management Hub & Tally XML Export',
      'Multi-Device Sync, 2 Companies & 2 Users',
      'Unlimited WhatsApp Invoices & Reminders',
    ],
  },

  gold: {
    id: 'gold',
    name: 'Gold Plan',
    tier: 'gold',
    priceInInr: 2999,
    amountInPaise: 299900,
    currency: 'INR',
    billingCycle: 'annual',
    badge: 'Best Value',
    limits: {
      salesInvoicesPerYear: -1,
      purchasesPerYear: -1,
      customers: 10000,
      suppliers: 10000,
      items: 25000,
      companies: 5,
      staffUsers: 5,
      eWayBillsPerMonth: -1,
      whatsAppInvoicesPerMonth: -1,
      restoreDeletedTransactionsCount: -1,
    },
    features: {
      android: true,
      windowsDesktop: true,
      gstBilling: true,
      nonGstBilling: true,
      salesReturn: true,
      purchaseReturn: true,
      estimateQuotation: true,
      salesOrder: true,
      purchaseOrder: true,
      deliveryChallan: true,
      stockManagement: 'advanced',
      multiplePricing: true,
      discount: true,
      barcode: true,
      lowStockAlert: true,
      stockTransfer: true,
      expenseManagement: true,
      receivablePayable: true,
      paymentReminder: true,
      gstReports: true,
      eInvoice: true,
      eWayBill: true,
      profitLoss: 'advanced',
      partyWiseProfitLoss: true,
      balanceSheet: true,
      accountingModule: true,
      bankManagement: true,
      tallyExport: true,
      whatsAppPaymentReminder: true,
      multiDeviceSync: true,
      userPermissions: 'advanced',
      customerLoyalty: false,
      advancedReports: true,
      excelExport: true,
      dataBackup: 'automatic',
      restoreDeletedTransactions: true,
      prioritySupport: true,
      personalRM: true,
      nearExpiryAlert: true,
      invoiceSetting: true,
    },
    highlights: [
      '10,000 Customers & 25,000 Items Catalog',
      'Unlimited E-Way Bills & Unlimited Restores',
      'Full Accounting Module, Balance Sheet & Party P&L',
      '5 Companies & 5 Staff Users (Advanced RBAC)',
      'Priority Support & Dedicated Relationship Manager',
    ],
  },

  business_pro: {
    id: 'business_pro',
    name: 'Business Pro',
    tier: 'business_pro',
    priceInInr: 4999,
    amountInPaise: 499900,
    currency: 'INR',
    billingCycle: 'annual',
    badge: 'Enterprise',
    limits: {
      salesInvoicesPerYear: -1,
      purchasesPerYear: -1,
      customers: -1,
      suppliers: -1,
      items: -1,
      companies: 10,
      staffUsers: -1,
      eWayBillsPerMonth: -1,
      whatsAppInvoicesPerMonth: -1,
      restoreDeletedTransactionsCount: -1,
    },
    features: {
      android: true,
      windowsDesktop: true,
      gstBilling: true,
      nonGstBilling: true,
      salesReturn: true,
      purchaseReturn: true,
      estimateQuotation: true,
      salesOrder: true,
      purchaseOrder: true,
      deliveryChallan: true,
      stockManagement: 'advanced',
      multiplePricing: true,
      discount: true,
      barcode: true,
      lowStockAlert: true,
      stockTransfer: true,
      expenseManagement: true,
      receivablePayable: true,
      paymentReminder: true,
      gstReports: true,
      eInvoice: true,
      eWayBill: true,
      profitLoss: 'advanced',
      partyWiseProfitLoss: true,
      balanceSheet: true,
      accountingModule: true,
      bankManagement: true,
      tallyExport: true,
      whatsAppPaymentReminder: true,
      multiDeviceSync: true,
      userPermissions: 'advanced',
      customerLoyalty: false, // not built yet: not sold as a benefit (2026-12-10)
      advancedReports: true,
      excelExport: true,
      dataBackup: 'automatic',
      restoreDeletedTransactions: true,
      prioritySupport: true,
      personalRM: true,
      nearExpiryAlert: true,
      invoiceSetting: true,
    },
    highlights: [
      'Everything in Gold + Unlimited Everything',
      'Up to 10 Business Companies',
      'Unlimited Multi-User Staff Access',
      'Dedicated Enterprise Relationship Manager',
    ],
  },
};

// Aliases for compatibility
SUBSCRIPTION_PLANS['pro'] = SUBSCRIPTION_PLANS['business_pro'];

function getRazorpayClient(): Razorpay {
  return new Razorpay({
    key_id: config.razorpay.keyId,
    key_secret: config.razorpay.keySecret,
  });
}

/** GST charged on every subscription payment, on top of the plan price. */
export const SUBSCRIPTION_GST_RATE_PERCENT = 18;

/** GST in paise on a pre-tax amount in paise. */
export function subscriptionGstInPaise(baseInPaise: number): number {
  return Math.round((baseInPaise * SUBSCRIPTION_GST_RATE_PERCENT) / 100);
}

/**
 * Plan prices before the 2026-12 price change. Orders paid before then do not
 * record the plan price, so an upgrade credits the plan at the price that
 * subscriber bought it at (existing subscribers' terms never change).
 */
const PRICE_BEFORE_DEC_2026_IN_PAISE: Record<string, number> = {
  starter: 57900,
  silver: 149900,
  gold: 299900,
  business_pro: 499900,
  pro: 499900,
};

/** Pre-GST list price of the plan this paid order bought. */
function planPriceOfOrder(order: { tier: string; amount: number; notes: string | null }): number {
  try {
    const notes = JSON.parse(order.notes || '{}');
    if (Number.isSafeInteger(notes.planPriceInPaise) && notes.planPriceInPaise > 0) return notes.planPriceInPaise;
  } catch {
    // older orders: fall through
  }
  return PRICE_BEFORE_DEC_2026_IN_PAISE[order.tier] ?? order.amount;
}

export interface UpgradeQuote {
  currentTier: string;
  targetTier: string;
  targetPriceInPaise: number;
  creditInPaise: number;
  /** Plan price after credit, before GST. */
  baseInPaise: number;
  gstRatePercent: number;
  gstInPaise: number;
  /** What is charged: base + GST. */
  netPayableInPaise: number;
  targetPriceInInr: number;
  creditInInr: number;
  baseInInr: number;
  gstInInr: number;
  netPayableInInr: number;
  validityDays: number;
  isUpgrade: boolean;
}

/**
 * Calculates authoritative upgrade credit.
 * Credits full amount paid for active unexpired plan towards higher tier.
 * Validity always resets to 1 year (365 days) from upgrade date.
 */
export async function calculateUpgradeQuote(
  businessId: string,
  targetTier: string
): Promise<UpgradeQuote> {
  const normalizedTargetTier = targetTier.toLowerCase().trim().replace('-', '_');
  const targetPlan = SUBSCRIPTION_PLANS[normalizedTargetTier];
  if (!targetPlan || targetPlan.amountInPaise <= 0) {
    throw new Error('INVALID_TARGET_PLAN');
  }

  const business = await prisma.business.findUnique({
    where: { id: businessId },
  });
  if (!business) {
    throw new Error('BUSINESS_NOT_FOUND');
  }

  const now = new Date();
  const currentTier = (business.subscriptionTier || 'free').toLowerCase();
  const isPaidAndActive =
    business.subscriptionExpiresAt &&
    new Date(business.subscriptionExpiresAt).getTime() > now.getTime() &&
    currentTier !== 'free';

  let creditInPaise = 0;

  if (isPaidAndActive) {
    const lastPaidOrder = await prisma.subscriptionOrder.findFirst({
      where: {
        businessId,
        status: 'paid',
      },
      orderBy: { paidAt: 'desc' },
    });

    // Upgrade credit is granted only when a successful payment is recorded.
    // The credit is the full pre-GST price of the plan the business is on now,
    // at the price it was bought at: an old Starter (₹579) credits ₹579, a new
    // one ₹799; a Silver reached by upgrading credits Silver's full price.
    if (lastPaidOrder && lastPaidOrder.amount > 0) {
      const orderForPlan = await prisma.subscriptionOrder.findFirst({
        where: { businessId, status: 'paid', tier: currentTier },
        orderBy: { paidAt: 'desc' },
      });
      creditInPaise = orderForPlan
        ? planPriceOfOrder(orderForPlan)
        : (PRICE_BEFORE_DEC_2026_IN_PAISE[currentTier] ?? lastPaidOrder.amount);
    }
  }

  const tierRanks: Record<string, number> = {
    free: 0,
    starter: 1,
    silver: 2,
    gold: 3,
    business_pro: 4,
    pro: 4,
  };
  const currentRank = tierRanks[currentTier] ?? 0;
  const targetRank = tierRanks[targetPlan.tier] ?? 0;

  // Credit applies only when upgrading to a strictly higher tier
  if (targetRank <= currentRank || !isPaidAndActive) {
    creditInPaise = 0;
  }

  creditInPaise = Math.min(creditInPaise, targetPlan.amountInPaise);
  const baseInPaise = Math.max(0, targetPlan.amountInPaise - creditInPaise);
  const gstInPaise = subscriptionGstInPaise(baseInPaise);
  const netPayableInPaise = baseInPaise + gstInPaise;

  return {
    currentTier,
    targetTier: targetPlan.tier,
    targetPriceInPaise: targetPlan.amountInPaise,
    creditInPaise,
    baseInPaise,
    gstRatePercent: SUBSCRIPTION_GST_RATE_PERCENT,
    gstInPaise,
    netPayableInPaise,
    targetPriceInInr: Math.round(targetPlan.amountInPaise / 100),
    creditInInr: Math.round(creditInPaise / 100),
    baseInInr: baseInPaise / 100,
    gstInInr: gstInPaise / 100,
    netPayableInInr: netPayableInPaise / 100,
    validityDays: 365,
    isUpgrade: creditInPaise > 0,
  };
}

/**
 * Creates an order directly with Razorpay server.
 * Guarantees price integrity by deriving amount exclusively from the verified plan catalog
 * and applying server-verified upgrade credit.
 */

function verifyHmacSignature(
  secret: string,
  message: string,
  signature: string
): boolean {
  if (!secret || typeof signature !== 'string' ||
      !/^[a-f0-9]{64}$/i.test(signature)) {
    return false;
  }

  const expected = crypto.createHmac('sha256', secret)
    .update(message)
    .digest();

  const supplied = Buffer.from(signature, 'hex');

  return supplied.length === expected.length &&
    crypto.timingSafeEqual(expected, supplied);
}

async function fetchAndValidateCapturedPayment(
  paymentId: string,
  orderId: string,
  expectedOrder: { amount: number; currency: string }
) {
  const payment = await getRazorpayClient().payments.fetch(paymentId);

  if (payment.id !== paymentId || payment.order_id !== orderId) {
    throw new Error('PAYMENT_ORDER_MISMATCH');
  }

  if (payment.status !== 'captured' || payment.captured !== true) {
    throw new Error('PAYMENT_NOT_CAPTURED');
  }

  if (
    payment.amount !== expectedOrder.amount ||
    payment.currency !== expectedOrder.currency
  ) {
    throw new Error('PAYMENT_AMOUNT_OR_CURRENCY_MISMATCH');
  }

  if ((payment.amount_refunded ?? 0) > 0) {
    throw new Error('PAYMENT_HAS_REFUND');
  }

  return payment;
}

async function applyCapturedSubscriptionPayment(params: {
  order: {
    id: string;
    orderId: string;
    businessId: string;
    tier: string;
  };
  paymentId: string;
  signature?: string;
  userId?: string;
  webhookEvent?: {
    eventId: string;
    eventType: string;
    payloadHash: string;
    status?: string;
  };
}) {
  const { order, paymentId, signature, userId, webhookEvent } = params;
  const plan = SUBSCRIPTION_PLANS[order.tier];

  if (!plan) {
    throw new Error('INVALID_SUBSCRIPTION_TIER');
  }

  const now = new Date();
  const expiresAt = new Date(
    now.getTime() + 365 * 24 * 60 * 60 * 1000
  );

  const result = await prisma.$transaction(async (tx) => {
    // Webhook receipt and subscription update commit or roll back together.
    if (webhookEvent) {
      await tx.razorpayWebhookEvent.create({
        data: {
          eventId: webhookEvent.eventId,
          eventType: webhookEvent.eventType,
          payloadHash: webhookEvent.payloadHash,
          status: webhookEvent.status || 'processed',
        },
      });
    }

    const currentOrder = await tx.subscriptionOrder.findUnique({
      where: { id: order.id },
    });

    if (!currentOrder || currentOrder.businessId !== order.businessId) {
      throw new Error('ORDER_NOT_FOUND');
    }

    if (currentOrder.status === 'paid') {
      if (currentOrder.paymentId !== paymentId) {
        throw new Error('ORDER_ALREADY_PAID_WITH_DIFFERENT_PAYMENT');
      }

      return {
        success: true,
        alreadyProcessed: true,
        tier: plan.tier,
        paymentId,
        orderId: currentOrder.orderId,
      };
    }

    if (currentOrder.status !== 'created' || currentOrder.paymentId) {
      throw new Error('ORDER_NOT_PAYABLE');
    }

    const paymentAlreadyUsed =
      await tx.subscriptionOrder.findUnique({
        where: { paymentId },
      });

    if (paymentAlreadyUsed) {
      throw new Error('PAYMENT_ALREADY_USED');
    }

    const business = await tx.business.findUnique({
      where: { id: currentOrder.businessId },
    });

    if (!business) {
      throw new Error('BUSINESS_NOT_FOUND');
    }

    // Claim the order only if it is still unpaid.
    // The database condition prevents concurrent requests from
    // granting the same order more than once.
    const claimed = await tx.subscriptionOrder.updateMany({
      where: {
        id: currentOrder.id,
        status: 'created',
        paymentId: null,
      },
      data: {
        status: 'paid',
        paymentId,
        ...(signature ? { signature } : {}),
        paidAt: now,
      },
    });

    if (claimed.count !== 1) {
      const latestOrder = await tx.subscriptionOrder.findUnique({
        where: { id: currentOrder.id },
      });

      if (
        latestOrder?.status === 'paid' &&
        latestOrder.paymentId === paymentId
      ) {
        return {
          success: true,
          alreadyProcessed: true,
          tier: plan.tier,
          paymentId,
          orderId: currentOrder.orderId,
        };
      }

      throw new Error('ORDER_STATE_CHANGED');
    }

    const updatedBusiness = await tx.business.update({
      where: { id: currentOrder.businessId },
      data: {
        subscriptionTier: plan.tier,
        subscriptionStatus: 'active',
        subscriptionExpiresAt: expiresAt,
        maxDevices: plan.limits.staffUsers === -1
          ? 99
          : plan.limits.staffUsers,
      },
    });
    clearPlanCache(currentOrder.businessId);

    await tx.auditLog.create({
      data: {
        businessId: currentOrder.businessId,
        actorId: userId || null,
        action: 'SUBSCRIPTION_UPGRADED',
        entity: 'SubscriptionOrder',
        entityId: currentOrder.id,
        before: JSON.stringify({
          tier: business.subscriptionTier,
        }),
        after: JSON.stringify({
          tier: plan.tier,
          paymentId,
          orderId: currentOrder.orderId,
          expiresAt: expiresAt.toISOString(),
        }),
      },
    });

    return {
      success: true,
      alreadyProcessed: false,
      tier: updatedBusiness.subscriptionTier,
      status: updatedBusiness.subscriptionStatus,
      expiresAt: updatedBusiness.subscriptionExpiresAt?.toISOString(),
      paymentId,
      orderId: currentOrder.orderId,
      planName: plan.name,
    };
  });
  // The plan is already granted and committed. Invoice and email run on their own and can never undo it.
  if (!result.alreadyProcessed) void invoiceAndEmail(result.orderId);
  return result;
}

export async function createSubscriptionOrder(params: {
  businessId: string;
  tier: string;
  userId?: string;
  /** Asked on Billket's own checkout screen: "Do you have a GST number?" and "Who recommended Billket?". */
  customerGstin?: string | null;
  referredBy?: string | null;
}) {
  const customerGstin = normalizeGstin(params.customerGstin);
  if (customerGstin && !isValidGstin(customerGstin)) {
    throw new Error('INVALID_GSTIN');
  }
  const referredBy = cleanReferrer(params.referredBy);
  const normalizedTier = params.tier.toLowerCase().trim().replace('-', '_');
  const plan = SUBSCRIPTION_PLANS[normalizedTier];

  if (!plan) {
    throw new Error('INVALID_PLAN_TIER');
  }

  if (plan.amountInPaise <= 0) {
    throw new Error('FREE_PLAN_CANNOT_BE_PURCHASED');
  }

  // Never substitute another business when the requested one is missing.
  const business = await prisma.business.findUnique({
    where: { id: params.businessId },
  });

  if (!business) {
    throw new Error('BUSINESS_NOT_FOUND');
  }

  const quote = await calculateUpgradeQuote(business.id, plan.tier);
  const payableAmountInPaise = quote.netPayableInPaise;

  if (!Number.isSafeInteger(payableAmountInPaise) ||
      payableAmountInPaise <= 0) {
    throw new Error('INVALID_PAYMENT_AMOUNT');
  }

  // A compact UUID keeps the Razorpay receipt unique and under 40 characters.
  const receipt = `rcpt_${crypto.randomUUID().replace(/-/g, '')}`;

  let rzpOrderId = '';

  try {
    const razorpay = getRazorpayClient();
    const order = await razorpay.orders.create({
      amount: payableAmountInPaise,
      currency: plan.currency,
      receipt,
      notes: {
        businessId: business.id,
        businessName: business.name,
        tier: plan.tier,
        planName: plan.name,
        billingCycle: plan.billingCycle,
        userId: params.userId ?? '',
        originalPrice: String(quote.targetPriceInInr),
        creditApplied: String(quote.creditInInr),
        taxableAmount: String(quote.baseInInr),
        gst: `${quote.gstRatePercent}% = ${quote.gstInInr}`,
        netPayable: String(quote.netPayableInInr),
        isUpgrade: String(quote.isUpgrade),
        // Kept in Razorpay's records too, so a payment can be matched without opening Billket.
        customerGstin: customerGstin ?? '',
        referredBy: referredBy ?? '',
      },
    });

    rzpOrderId = order.id;
  } catch (err: any) {
    console.warn('[Razorpay] Order creation failed:', err?.message || err);
    throw new Error('RAZORPAY_API_ERROR');
  }

  if (referredBy && !business.referredBy) {
    await prisma.business.update({ where: { id: business.id }, data: { referredBy } });
  }

  await prisma.subscriptionOrder.create({
    data: {
      orderId: rzpOrderId,
      businessId: business.id,
      tier: plan.tier,
      amount: payableAmountInPaise,
      currency: plan.currency,
      status: 'created',
      receipt,
      customerGstin,
      referredBy,
      notes: JSON.stringify({
        planName: plan.name,
        tier: plan.tier,
        userId: params.userId,
        targetPriceInInr: quote.targetPriceInInr,
        planPriceInPaise: quote.targetPriceInPaise,
        creditInInr: quote.creditInInr,
        baseInPaise: quote.baseInPaise,
        gstRatePercent: quote.gstRatePercent,
        gstInPaise: quote.gstInPaise,
        netPayableInInr: quote.netPayableInInr,
        isUpgrade: quote.isUpgrade,
      }),
    },
  });

  return {
    orderId: rzpOrderId,
    amount: payableAmountInPaise,
    originalAmount: quote.targetPriceInPaise,
    creditApplied: quote.creditInPaise,
    baseAmount: quote.baseInPaise,
    gstRatePercent: quote.gstRatePercent,
    gstAmount: quote.gstInPaise,
    currency: plan.currency,
    keyId: config.razorpay.keyId,
    businessName: business.name,
    businessEmail: business.email || '',
    businessPhone: business.phone || '',
    plan: {
      id: plan.id,
      name: plan.name,
      priceInInr: quote.netPayableInInr,
      originalPriceInInr: quote.targetPriceInInr,
      tier: plan.tier,
    },
  };
}

export async function verifySubscriptionPayment(params: {
  businessId: string;
  orderId: string;
  paymentId: string;
  signature: string;
  userId?: string;
}) {
  const { businessId, orderId, paymentId, signature } = params;

  if (!businessId || !orderId || !paymentId || !signature) {
    throw new Error('MISSING_VERIFICATION_PARAMETERS');
  }

  if (!config.razorpay.keySecret) {
    throw new Error('PAYMENT_GATEWAY_NOT_CONFIGURED');
  }

  const existingOrder = await prisma.subscriptionOrder.findUnique({
    where: { orderId },
  });

  if (!existingOrder) {
    throw new Error('ORDER_NOT_FOUND');
  }

  if (existingOrder.businessId !== businessId) {
    throw new Error('BUSINESS_MISMATCH');
  }

  if (!verifyHmacSignature(
    config.razorpay.keySecret,
    `${orderId}|${paymentId}`,
    signature
  )) {
    throw new Error('SIGNATURE_VERIFICATION_FAILED');
  }

  // Independently verify the payment with Razorpay's servers.
  await fetchAndValidateCapturedPayment(
    paymentId,
    orderId,
    {
      amount: existingOrder.amount,
      currency: existingOrder.currency,
    }
  );

  return applyCapturedSubscriptionPayment({
    order: existingOrder,
    paymentId,
    signature,
    userId: params.userId,
  });
}


/**
 * Safety net for payments whose confirmation never reached the server (the
 * phone lost its connection after paying, or the app was closed). Asks
 * Razorpay directly about recent unconfirmed orders and activates the plan
 * for any order that was really paid in full. Safe to run repeatedly: an
 * order is activated at most once.
 */
export async function reconcilePendingSubscriptionOrders(opts: { maxAgeDays?: number; limit?: number } = {}) {
  const result = { checked: 0, activated: 0, errors: 0 };
  if (!config.razorpay.keyId || !config.razorpay.keySecret) return result;
  const since = new Date(Date.now() - (opts.maxAgeDays ?? 7) * 24 * 60 * 60 * 1000);
  const orders = await prisma.subscriptionOrder.findMany({
    where: { status: 'created', paymentId: null, createdAt: { gte: since } },
    orderBy: { createdAt: 'asc' },
    take: opts.limit ?? 200,
  });
  for (const order of orders) {
    result.checked += 1;
    try {
      const res: any = await (getRazorpayClient().orders as any).fetchPayments(order.orderId);
      const paid = (res?.items ?? []).find((p: any) =>
        p?.order_id === order.orderId &&
        p?.status === 'captured' && p?.captured === true &&
        p?.amount === order.amount && p?.currency === order.currency &&
        !((p?.amount_refunded ?? 0) > 0));
      if (!paid) continue;
      await applyCapturedSubscriptionPayment({ order, paymentId: String(paid.id) });
      result.activated += 1;
    } catch (err: any) {
      result.errors += 1;
      console.warn('[Razorpay] reconcile failed for', order.orderId, err?.message || err);
    }
  }
  return result;
}

async function recordWebhookEventOnce(params: {
  eventId: string;
  eventType: string;
  payloadHash: string;
  status: string;
}) {
  try {
    await prisma.razorpayWebhookEvent.create({ data: params });
    return { duplicate: false };
  } catch (error: any) {
    if (error?.code !== 'P2002') throw error;

    const existing = await prisma.razorpayWebhookEvent.findUnique({
      where: { eventId: params.eventId },
    });

    if (!existing) throw error;

    if (existing.payloadHash !== params.payloadHash) {
      throw new Error('WEBHOOK_EVENT_ID_PAYLOAD_MISMATCH');
    }

    return { duplicate: true };
  }
}

export async function handleRazorpayWebhook(params: {
  rawBody: string;
  signature: string;
  eventId: string;
}) {
  const { rawBody, signature, eventId } = params;

  if (!config.razorpay.webhookSecret) {
    throw new Error('WEBHOOK_SECRET_NOT_CONFIGURED');
  }

  if (!verifyHmacSignature(
    config.razorpay.webhookSecret,
    rawBody,
    signature
  )) {
    throw new Error('INVALID_WEBHOOK_SIGNATURE');
  }

  if (
    typeof eventId !== 'string' ||
    eventId.trim().length === 0 ||
    eventId.length > 255
  ) {
    throw new Error('INVALID_WEBHOOK_EVENT_ID');
  }

  let event: any;

  try {
    event = JSON.parse(rawBody);
  } catch {
    throw new Error('INVALID_WEBHOOK_PAYLOAD');
  }

  if (!event || typeof event.event !== 'string' || !event.event) {
    throw new Error('INVALID_WEBHOOK_PAYLOAD');
  }

  const payloadHash = crypto.createHash('sha256')
    .update(rawBody)
    .digest('hex');

  const eventData = {
    eventId,
    eventType: event.event,
    payloadHash,
  };

  // Avoid repeating work for an event already committed.
  const existingEvent = await prisma.razorpayWebhookEvent.findUnique({
    where: { eventId },
  });

  if (existingEvent) {
    if (existingEvent.payloadHash !== payloadHash) {
      throw new Error('WEBHOOK_EVENT_ID_PAYLOAD_MISMATCH');
    }

    return { received: true, duplicate: true };
  }

  // Record unrelated events without granting subscriptions.
  if (
    event.event !== 'payment.captured' &&
    event.event !== 'order.paid'
  ) {
    const recorded = await recordWebhookEventOnce({
      ...eventData,
      status: 'ignored',
    });

    return {
      received: true,
      ignored: true,
      duplicate: recorded.duplicate,
    };
  }

  const payment = event.payload?.payment?.entity;
  const orderEntity = event.payload?.order?.entity;
  const orderId = orderEntity?.id || payment?.order_id;
  const paymentId = payment?.id;

  if (typeof orderId !== 'string' || typeof paymentId !== 'string') {
    throw new Error('INVALID_PAYMENT_WEBHOOK_PAYLOAD');
  }

  const dbOrder = await prisma.subscriptionOrder.findUnique({
    where: { orderId },
  });

  if (!dbOrder) {
    const recorded = await recordWebhookEventOnce({
      ...eventData,
      status: 'ignored',
    });

    return {
      received: true,
      ignored: true,
      duplicate: recorded.duplicate,
    };
  }

  // Confirm the payment directly with Razorpay before granting access.
  await fetchAndValidateCapturedPayment(paymentId, orderId, {
    amount: dbOrder.amount,
    currency: dbOrder.currency,
  });

  try {
    const result = await applyCapturedSubscriptionPayment({
      order: dbOrder,
      paymentId,
      webhookEvent: {
        ...eventData,
        status: 'processed',
      },
    });

    return {
      received: true,
      alreadyProcessed: result.alreadyProcessed,
      duplicate: false,
    };
  } catch (error: any) {
    // Another worker may have committed this event concurrently.
    if (error?.code === 'P2002') {
      const existing = await prisma.razorpayWebhookEvent.findUnique({
        where: { eventId },
      });

      if (existing) {
        if (existing.payloadHash !== payloadHash) {
          throw new Error('WEBHOOK_EVENT_ID_PAYLOAD_MISMATCH');
        }

        return { received: true, duplicate: true };
      }
    }

    // Never grant a second subscription for another payment.
    if (
      error?.message === 'ORDER_ALREADY_PAID_WITH_DIFFERENT_PAYMENT' ||
      error?.message === 'PAYMENT_ALREADY_USED'
    ) {
      console.error(
        '[Razorpay] Captured payment requires manual review',
        { orderId, paymentId, eventId, reason: error.message }
      );

      const recorded = await recordWebhookEventOnce({
        ...eventData,
        status: 'manual_review',
      });

      return {
        received: true,
        ignored: true,
        manualReview: true,
        duplicate: recorded.duplicate,
      };
    }

    throw error;
  }
}

/**
 * Returns comprehensive subscription status, active tier capabilities,
 * usage counts, and remaining allowance.
 */
export async function getBusinessSubscriptionStatus(
  businessId: string,
  db: any = prisma,
  opts: { only?: SubscriptionQuotaResource; planOnly?: boolean } = {},
) {
  const business = await db.business.findUnique({
    where: { id: businessId },
  });

  if (!business) {
    throw new Error('BUSINESS_NOT_FOUND');
  }

  const rawTier = (business.subscriptionTier || 'free').toLowerCase();
  const currentPlan = SUBSCRIPTION_PLANS[rawTier] || SUBSCRIPTION_PLANS['free'];

  // Check reviewer vs paid subscription validity
  const isPlayStoreReviewer =
    business.phone === '9999999999' ||
    business.email === 'playstore.test@billapp.in';

  const now = new Date();
  let effectiveTier: 'free' | 'starter' | 'silver' | 'gold' | 'business_pro' = 'free';
  let isExpired = false;

  if (isPlayStoreReviewer) {
    effectiveTier = 'business_pro';
  } else if (business.subscriptionExpiresAt) {
    isExpired = new Date(business.subscriptionExpiresAt).getTime() < now.getTime();
    effectiveTier = isExpired ? 'free' : currentPlan.tier;
  } else if (currentPlan.tier === 'free') {
    effectiveTier = 'free';
  } else {
    // Un-purchased non-free tier without expiry date strictly defaults to free
    effectiveTier = 'free';
  }

  const effectivePlan = SUBSCRIPTION_PLANS[effectiveTier] || SUBSCRIPTION_PLANS['free'];

  // Annual quota window:
  // - Free plan: calendar year.
  // - Paid annual plan: the current 365-day subscription period.
  // Usage uses server-created timestamps, not client-supplied transaction dates.
  const subscriptionWindowEnd =
    effectiveTier === 'free'
      ? new Date(now.getFullYear() + 1, 0, 1)
      : (business.subscriptionExpiresAt ?? new Date(now.getTime() + 365 * 24 * 60 * 60 * 1000));

  const subscriptionWindowStart =
    effectiveTier === 'free'
      ? new Date(now.getFullYear(), 0, 1)
      : new Date(subscriptionWindowEnd.getTime() - 365 * 24 * 60 * 60 * 1000);

  const annualCreatedAtFilter = {
    gte: subscriptionWindowStart,
    lt: subscriptionWindowEnd,
  };

  // A quota check (opts.only) counts just that one thing, and nothing at all
  // when the plan has no limit for it: every synced record runs this check.
  const limitOf: Record<SubscriptionQuotaResource, number> = {
    invoices: effectivePlan.limits.salesInvoicesPerYear,
    purchases: effectivePlan.limits.purchasesPerYear,
    customers: effectivePlan.limits.customers,
    suppliers: effectivePlan.limits.suppliers,
    products: effectivePlan.limits.items,
    businesses: effectivePlan.limits.companies,
  };
  const need = (r: SubscriptionQuotaResource) =>
    !opts.planOnly && (!opts.only || (opts.only === r && limitOf[r] !== -1));
  const [
    invoicesCount,
    purchasesCount,
    customersCount,
    suppliersCount,
    productsCount,
    businessesCount,
  ] = await Promise.all([
    need('invoices') ? db.invoice.count({
      where: { businessId, createdAt: annualCreatedAtFilter },
    }) : Promise.resolve(0),
    need('purchases') ? db.expense.count({
      where: {
        businessId,
        category: 'Purchase',
        createdAt: annualCreatedAtFilter,
      },
    }) : Promise.resolve(0),
    need('customers') ? db.customer.count({ where: { businessId } }) : Promise.resolve(0),
    need('suppliers') ? db.supplier.count({ where: { businessId } }) : Promise.resolve(0),
    need('products') ? db.product.count({ where: { businessId } }) : Promise.resolve(0),
    !need('businesses')
      ? Promise.resolve(0)
      : business.ownerId
        ? db.business.count({ where: { ownerId: business.ownerId } })
        : Promise.resolve(1),
  ]);

  const daysRemaining = business.subscriptionExpiresAt
    ? Math.max(
        0,
        Math.ceil(
          (new Date(business.subscriptionExpiresAt).getTime() - now.getTime()) /
            (1000 * 60 * 60 * 24)
        )
      )
    : 0;

  return {
    businessId,
    businessName: business.name,
    tier: effectiveTier,
    planName: effectivePlan.name,
    status: isExpired ? 'expired' : business.subscriptionStatus,
    isExpired,
    daysRemaining,
    expiresAt: business.subscriptionExpiresAt ? business.subscriptionExpiresAt.toISOString() : null,
    plan: effectivePlan,
    // Start of the period the yearly sales and purchase allowances count in.
    quotaWindowStart: subscriptionWindowStart.toISOString(),
    usage: {
      invoices: {
        used: invoicesCount,
        limit: effectivePlan.limits.salesInvoicesPerYear,
        exceeded:
          effectivePlan.limits.salesInvoicesPerYear !== -1 &&
          invoicesCount >= effectivePlan.limits.salesInvoicesPerYear,
      },
      purchases: {
        used: purchasesCount,
        limit: effectivePlan.limits.purchasesPerYear,
        exceeded:
          effectivePlan.limits.purchasesPerYear !== -1 &&
          purchasesCount >= effectivePlan.limits.purchasesPerYear,
      },
      businesses: {
        used: businessesCount,
        limit: effectivePlan.limits.companies,
        exceeded:
          effectivePlan.limits.companies !== -1 &&
          businessesCount >= effectivePlan.limits.companies,
      },
      customers: {
        used: customersCount,
        limit: effectivePlan.limits.customers,
        exceeded:
          effectivePlan.limits.customers !== -1 &&
          customersCount >= effectivePlan.limits.customers,
      },
      suppliers: {
        used: suppliersCount,
        limit: effectivePlan.limits.suppliers,
        exceeded:
          effectivePlan.limits.suppliers !== -1 &&
          suppliersCount >= effectivePlan.limits.suppliers,
      },
      products: {
        used: productsCount,
        limit: effectivePlan.limits.items,
        exceeded:
          effectivePlan.limits.items !== -1 &&
          productsCount >= effectivePlan.limits.items,
      },
    },
  };
}


export type SubscriptionQuotaResource =
  | 'invoices'
  | 'purchases'
  | 'customers'
  | 'suppliers'
  | 'products'
  | 'businesses';

export class SubscriptionQuotaExceededError extends Error {
  readonly code = 'SUBSCRIPTION_LIMIT_REACHED';
  readonly statusCode = 403;

  constructor(
    public readonly resource: SubscriptionQuotaResource,
    public readonly used: number,
    public readonly limit: number,
    public readonly tier: string,
  ) {
    super(`Your ${tier} plan limit for ${resource} has been reached.`);
    this.name = 'SubscriptionQuotaExceededError';
  }
}

export async function assertBusinessQuotaAvailable(
  businessId: string,
  resource: SubscriptionQuotaResource,
  db: any = prisma,
): Promise<void> {
  const status = await getBusinessSubscriptionStatus(businessId, db, { only: resource });
  const quota = status.usage[resource];

  if (quota.limit !== -1 && quota.used >= quota.limit) {
    throw new SubscriptionQuotaExceededError(
      resource,
      quota.used,
      quota.limit,
      status.tier,
    );
  }
}

export async function assertBusinessCreationQuotaAvailable(
  ownerId: string,
): Promise<void> {
  const ownedBusinesses = await prisma.business.findMany({
    where: { ownerId },
    select: { id: true },
    orderBy: { createdAt: 'asc' },
  });

  // The first business is always allowed on the Free plan.
  if (ownedBusinesses.length === 0) return;

  await assertBusinessQuotaAvailable(ownedBusinesses[0].id, 'businesses');
}


function isPostgresTestOrProduction(): boolean {
  const url = process.env.NODE_ENV === 'test'
    ? process.env.TEST_DATABASE_URL
    : process.env.DATABASE_URL;

  return Boolean(url && (
    url.startsWith('postgresql://') ||
    url.startsWith('postgres://')
  ));
}

/**
 * Serializes quota check + creation for a business.
 * PostgreSQL row lock is held until the transaction commits.
 */
/**
 * Holds a business row lock while a sync operation checks quota
 * and materializes its records.
 */
export async function withBusinessQuotaLock<T>(
  businessId: string,
  operation: (tx: any) => Promise<T>,
): Promise<T> {
  return prisma.$transaction(async (tx) => {
    if (isPostgresTestOrProduction()) {
      await tx.$queryRaw`
        SELECT "id" FROM "Business"
        WHERE "id" = ${businessId}
        FOR UPDATE
      `;
    }

    return operation(tx);
  });
}

export async function withBusinessQuotaTransaction<T>(
  businessId: string,
  resource: Exclude<SubscriptionQuotaResource, 'businesses'>,
  operation: (tx: any) => Promise<T>,
): Promise<T> {
  return prisma.$transaction(async (tx) => {
    if (isPostgresTestOrProduction()) {
      await tx.$queryRaw`
        SELECT "id" FROM "Business"
        WHERE "id" = ${businessId}
        FOR UPDATE
      `;
    }

    await assertBusinessQuotaAvailable(businessId, resource, tx);
    return operation(tx);
  });
}

/**
 * Serializes business creation for one owner.
 */
export async function withBusinessCreationQuotaTransaction<T>(
  ownerId: string,
  operation: (tx: any) => Promise<T>,
): Promise<T> {
  return prisma.$transaction(async (tx) => {
    if (isPostgresTestOrProduction()) {
      await tx.$queryRaw`
        SELECT "id" FROM "User"
        WHERE "id" = ${ownerId}
        FOR UPDATE
      `;
    }

    const owned = await tx.business.findMany({
      where: { ownerId },
      select: { id: true },
      orderBy: { createdAt: 'asc' },
    });

    if (owned.length > 0) {
      await assertBusinessQuotaAvailable(owned[0].id, 'businesses', tx);
    }

    return operation(tx);
  });
}
