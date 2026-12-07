import test from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import { app } from '../src/server.js';
import { prisma } from '../src/services/db.js';
import { config } from '../src/config.js';
import Razorpay from 'razorpay';

// Payment verification now re-fetches the payment from Razorpay's servers.
// Tests must never call the real gateway, so payments.fetch answers from a
// local table of "captured" payments keyed by payment id.
const mockPayments = new Map<string, any>();
function mockCapturedPayment(paymentId: string, orderId: string, amount: number) {
  mockPayments.set(paymentId, {
    id: paymentId,
    entity: 'payment',
    order_id: orderId,
    amount,
    currency: 'INR',
    status: 'captured',
    captured: true,
    amount_refunded: 0,
  });
}
const originalAddResources = (Razorpay as any).prototype.addResources;
(Razorpay as any).prototype.addResources = function (this: any, ...args: any[]) {
  originalAddResources.apply(this, args);
  this.payments = {
    ...this.payments,
    fetch: async (paymentId: string) => {
      const payment = mockPayments.get(paymentId);
      if (!payment) throw new Error('MOCK_PAYMENT_NOT_FOUND');
      return { ...payment };
    },
  };
};

test('Subscription & Razorpay Engine Suite', async (t) => {
  const testEmail = `sub-test-${Date.now()}@example.com`;
  let authToken = '';
  let businessId = '';

  await t.test('Setup: Register test business owner', async () => {
    const res = await app.inject({
      method: 'POST',
      url: '/api/v1/auth/register',
      payload: {
        name: 'FinTech Owner',
        email: testEmail,
        password: 'password123',
        businessName: 'Apex Sub Enterprises',
      },
    });

    assert.equal(res.statusCode, 201);
    const body = JSON.parse(res.body);
    authToken = body.token;
    businessId = body.business.id;
    assert.ok(authToken);
    assert.ok(businessId);
  });

  await t.test('GET /api/v1/subscription/plans returns canonical 5 tiers', async () => {
    const res = await app.inject({
      method: 'GET',
      url: '/api/v1/subscription/plans',
    });

    assert.equal(res.statusCode, 200);
    const body = JSON.parse(res.body);
    assert.ok(Array.isArray(body.plans));

    const tiers = body.plans.map((p: any) => p.tier);
    assert.ok(tiers.includes('free'));
    assert.ok(tiers.includes('starter'));
    assert.ok(tiers.includes('silver'));
    assert.ok(tiers.includes('gold'));
    assert.ok(tiers.includes('business_pro'));

    // Check pricing exact match with PDF
    const starter = body.plans.find((p: any) => p.tier === 'starter');
    const silver = body.plans.find((p: any) => p.tier === 'silver');
    const gold = body.plans.find((p: any) => p.tier === 'gold');
    const businessPro = body.plans.find((p: any) => p.tier === 'business_pro');

    assert.equal(starter.priceInInr, 799);
    assert.equal(silver.priceInInr, 1699);
    assert.equal(gold.priceInInr, 2999);
    assert.equal(businessPro.priceInInr, 4999);
  });

  await t.test('GET /api/v1/subscription/status/:businessId returns usage and plan details', async () => {
    const res = await app.inject({
      method: 'GET',
      url: `/api/v1/subscription/status/${businessId}`,
      headers: {
        authorization: `Bearer ${authToken}`,
      },
    });

    assert.equal(res.statusCode, 200);
    const body = JSON.parse(res.body);
    assert.equal(body.businessId, businessId);
    assert.equal(body.tier, 'free');
    assert.equal(body.plan.tier, 'free');
    assert.ok(body.plan);
    assert.ok(body.usage);
    assert.equal(typeof body.usage.invoices.used, 'number');
  });

  await t.test('POST /api/v1/subscription/create-order creates verified Razorpay order', async () => {
    const res = await app.inject({
      method: 'POST',
      url: '/api/v1/subscription/create-order',
      headers: {
        authorization: `Bearer ${authToken}`,
      },
      payload: {
        businessId,
        tier: 'silver',
      },
    });

    assert.equal(res.statusCode, 201);
    const body = JSON.parse(res.body);
    assert.ok(body.orderId);
    assert.equal(body.amount, 200482); // Silver ₹1,699 + 18% GST, in paise
    assert.equal(body.currency, 'INR');
    assert.equal(body.plan.tier, 'silver');
  });

  await t.test('POST /api/v1/subscription/verify-payment rejects tampered signature', async () => {
    // Generate valid test order in DB
    const fakeOrderId = `order_test_${Date.now()}`;
    await prisma.subscriptionOrder.create({
      data: {
        orderId: fakeOrderId,
        businessId,
        tier: 'silver',
        amount: 149900,
        currency: 'INR',
        status: 'created',
      },
    });

    const res = await app.inject({
      method: 'POST',
      url: '/api/v1/subscription/verify-payment',
      headers: {
        authorization: `Bearer ${authToken}`,
      },
      payload: {
        businessId,
        orderId: fakeOrderId,
        paymentId: 'pay_test_tampered',
        signature: 'invalid_sha256_hash_here_123',
      },
    });

    assert.equal(res.statusCode, 400);
    const body = JSON.parse(res.body);
    assert.ok(body.error.includes('SIGNATURE_VERIFICATION_FAILED'));
  });

  await t.test('POST /api/v1/subscription/verify-payment accepts valid HMAC and upgrades business', async () => {
    const validOrderId = `order_valid_${Date.now()}`;
    const validPaymentId = `pay_valid_${Date.now()}`;

    await prisma.subscriptionOrder.create({
      data: {
        orderId: validOrderId,
        businessId,
        tier: 'gold',
        amount: 299900,
        currency: 'INR',
        status: 'created',
      },
    });

    // Compute legitimate HMAC SHA-256 signature
    const validSignature = crypto
      .createHmac('sha256', config.razorpay.keySecret)
      .update(`${validOrderId}|${validPaymentId}`)
      .digest('hex');

    mockCapturedPayment(validPaymentId, validOrderId, 299900);
    const res = await app.inject({
      method: 'POST',
      url: '/api/v1/subscription/verify-payment',
      headers: {
        authorization: `Bearer ${authToken}`,
      },
      payload: {
        businessId,
        orderId: validOrderId,
        paymentId: validPaymentId,
        signature: validSignature,
      },
    });

    assert.equal(res.statusCode, 200);
    const body = JSON.parse(res.body);
    assert.equal(body.success, true);
    assert.equal(body.tier, 'gold');
    assert.ok(body.expiresAt);

    // Verify database record upgraded
    const dbBusiness = await prisma.business.findUnique({
      where: { id: businessId },
    });
    assert.equal(dbBusiness?.subscriptionTier, 'gold');
    assert.equal(dbBusiness?.subscriptionStatus, 'active');
  });

  await t.test('POST /api/v1/subscription/verify-payment prevents duplicate replay attack', async () => {
    const secondOrderId = `order_replay_${Date.now()}`;
    const reusedPaymentId = `pay_reused_${Date.now()}`;

    // First order and payment succeeds
    await prisma.subscriptionOrder.create({
      data: {
        orderId: secondOrderId,
        businessId,
        tier: 'starter',
        amount: 57900,
        currency: 'INR',
        status: 'created',
      },
    });

    const signature1 = crypto
      .createHmac('sha256', config.razorpay.keySecret)
      .update(`${secondOrderId}|${reusedPaymentId}`)
      .digest('hex');

    mockCapturedPayment(reusedPaymentId, secondOrderId, 57900);
    const res1 = await app.inject({
      method: 'POST',
      url: '/api/v1/subscription/verify-payment',
      headers: { authorization: `Bearer ${authToken}` },
      payload: {
        businessId,
        orderId: secondOrderId,
        paymentId: reusedPaymentId,
        signature: signature1,
      },
    });
    assert.equal(res1.statusCode, 200);

    // Attacker tries to reuse the same paymentId for a different third order
    const thirdOrderId = `order_attacker_${Date.now()}`;
    await prisma.subscriptionOrder.create({
      data: {
        orderId: thirdOrderId,
        businessId,
        tier: 'business_pro',
        amount: 499900,
        currency: 'INR',
        status: 'created',
      },
    });

    const attackerSignature = crypto
      .createHmac('sha256', config.razorpay.keySecret)
      .update(`${thirdOrderId}|${reusedPaymentId}`)
      .digest('hex');

    const res2 = await app.inject({
      method: 'POST',
      url: '/api/v1/subscription/verify-payment',
      headers: { authorization: `Bearer ${authToken}` },
      payload: {
        businessId,
        orderId: thirdOrderId,
        paymentId: reusedPaymentId,
        signature: attackerSignature,
      },
    });

    assert.equal(res2.statusCode, 400);
    const body2 = JSON.parse(res2.body);
    // Razorpay reports the payment's real order, so the reuse is refused either
    // as an order mismatch or as an already-used payment.
    assert.ok(
      body2.error.includes('PAYMENT_ALREADY_USED') || body2.error.includes('PAYMENT_ORDER_MISMATCH'),
      body2.error,
    );
  });

  await t.test('Upgrade Quote: an existing ₹579 Starter -> Silver credits 579, pays 1120 + 18% GST', async () => {
    // Put business on active paid Starter plan
    const oneYearLater = new Date(Date.now() + 180 * 24 * 60 * 60 * 1000); // 6 months remaining
    await prisma.business.update({
      where: { id: businessId },
      data: {
        subscriptionTier: 'starter',
        subscriptionStatus: 'active',
        subscriptionExpiresAt: oneYearLater,
      },
    });

    await prisma.subscriptionOrder.create({
      data: {
        orderId: `order_starter_${Date.now()}`,
        businessId,
        tier: 'starter',
        amount: 57900,
        currency: 'INR',
        status: 'paid',
        paidAt: new Date(),
      },
    });

    // Check quote for Silver (1,499)
    const quoteRes = await app.inject({
      method: 'GET',
      url: `/api/v1/subscription/quote?tier=silver&businessId=${businessId}`,
      headers: { authorization: `Bearer ${authToken}` },
    });

    assert.equal(quoteRes.statusCode, 200);
    const quote = JSON.parse(quoteRes.body);
    assert.equal(quote.currentTier, 'starter');
    assert.equal(quote.targetTier, 'silver');
    assert.equal(quote.targetPriceInInr, 1699);
    assert.equal(quote.creditInInr, 579);
    assert.equal(quote.baseInInr, 1120); // 1,699 - 579
    assert.equal(quote.gstInInr, 201.6);
    assert.equal(quote.netPayableInPaise, 132160); // 1,120 + 18% GST
    assert.equal(quote.isUpgrade, true);
    assert.equal(quote.validityDays, 365);

    // Check quote for Gold (2,999) from Starter (579)
    const goldQuoteRes = await app.inject({
      method: 'GET',
      url: `/api/v1/subscription/quote?tier=gold&businessId=${businessId}`,
      headers: { authorization: `Bearer ${authToken}` },
    });

    assert.equal(goldQuoteRes.statusCode, 200);
    const goldQuote = JSON.parse(goldQuoteRes.body);
    assert.equal(goldQuote.targetPriceInInr, 2999);
    assert.equal(goldQuote.creditInInr, 579);
    assert.equal(goldQuote.baseInInr, 2420); // 2,999 - 579
    assert.equal(goldQuote.netPayableInPaise, 285560); // + 18% GST
  });

  await t.test('Upgrade Quote: Silver -> Gold credits 1,499, payable is 1,500', async () => {
    // Put business on active paid Silver plan
    const futureDate = new Date(Date.now() + 200 * 24 * 60 * 60 * 1000);
    await prisma.business.update({
      where: { id: businessId },
      data: {
        subscriptionTier: 'silver',
        subscriptionStatus: 'active',
        subscriptionExpiresAt: futureDate,
      },
    });

    await prisma.subscriptionOrder.create({
      data: {
        orderId: `order_silver_${Date.now()}`,
        businessId,
        tier: 'silver',
        amount: 149900,
        currency: 'INR',
        status: 'paid',
        paidAt: new Date(),
      },
    });

    const quoteRes = await app.inject({
      method: 'GET',
      url: `/api/v1/subscription/quote?tier=gold&businessId=${businessId}`,
      headers: { authorization: `Bearer ${authToken}` },
    });

    assert.equal(quoteRes.statusCode, 200);
    const quote = JSON.parse(quoteRes.body);
    assert.equal(quote.currentTier, 'silver');
    assert.equal(quote.targetTier, 'gold');
    assert.equal(quote.targetPriceInInr, 2999);
    assert.equal(quote.creditInInr, 1499); // existing Silver keeps its ₹1499 credit
    assert.equal(quote.baseInInr, 1500);
    assert.equal(quote.netPayableInPaise, 177000); // 1,500 + 18% GST
    assert.equal(quote.isUpgrade, true);
  });

  await t.test('Validity resets to exactly 1 year on upgrade payment', async () => {
    const upgradeOrderId = `order_upg_${Date.now()}`;
    const upgradePayId = `pay_upg_${Date.now()}`;

    await prisma.subscriptionOrder.create({
      data: {
        orderId: upgradeOrderId,
        businessId,
        tier: 'gold',
        amount: 150000,
        currency: 'INR',
        status: 'created',
      },
    });

    const signature = crypto
      .createHmac('sha256', config.razorpay.keySecret)
      .update(`${upgradeOrderId}|${upgradePayId}`)
      .digest('hex');

    mockCapturedPayment(upgradePayId, upgradeOrderId, 150000);
    const beforePayment = Date.now();
    const res = await app.inject({
      method: 'POST',
      url: '/api/v1/subscription/verify-payment',
      headers: { authorization: `Bearer ${authToken}` },
      payload: {
        businessId,
        orderId: upgradeOrderId,
        paymentId: upgradePayId,
        signature,
      },
    });

    assert.equal(res.statusCode, 200);
    const body = JSON.parse(res.body);
    const expiresAt = new Date(body.expiresAt).getTime();
    const expectedExpiry = beforePayment + 365 * 24 * 60 * 60 * 1000;

    // Must be within 5 seconds of now + 365 days (resetting validity)
    assert.ok(Math.abs(expiresAt - expectedExpiry) < 5000);
  });
});
