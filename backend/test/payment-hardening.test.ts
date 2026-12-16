import test from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import Razorpay from 'razorpay';

import { config } from '../src/config.js';
import { prisma } from '../src/services/db.js';
import { reconcilePendingSubscriptionOrders,
  createSubscriptionOrder,
  verifySubscriptionPayment,
  handleRazorpayWebhook,
  calculateUpgradeQuote,
} from '../src/services/subscriptionService.js';

test('Isolated payment hardening tests with mocked Razorpay', async (t) => {
  const originalAddResources = (Razorpay as any).prototype.addResources;
  const oldConfig = {
    keyId: config.razorpay.keyId,
    keySecret: config.razorpay.keySecret,
    webhookSecret: config.razorpay.webhookSecret,
  };

  const testKeySecret = 'local-test-key-secret-only';
  const testWebhookSecret = 'local-test-webhook-secret-only';

  const payments = new Map<string, any>();
  const orderRequests: any[] = [];
  const businessIds: string[] = [];
  const orderIds: string[] = [];

  let mockOrderSequence = 0;
  let paymentFetchCalls = 0;

  function signPayment(orderId: string, paymentId: string) {
    return crypto
      .createHmac('sha256', testKeySecret)
      .update(`${orderId}|${paymentId}`)
      .digest('hex');
  }

  function signWebhook(body: string) {
    return crypto
      .createHmac('sha256', testWebhookSecret)
      .update(body)
      .digest('hex');
  }

  async function makeBusiness(tier = 'free', expiresAt: Date | null = null) {
    const business = await prisma.business.create({
      data: {
        name: `Payment Test ${crypto.randomUUID()}`,
        subscriptionTier: tier,
        subscriptionStatus: 'active',
        subscriptionExpiresAt: expiresAt,
      },
    });
    businessIds.push(business.id);
    return business;
  }

  async function makeOrder(
    businessId: string,
    tier: string,
    amount: number,
    status = 'created'
  ) {
    const orderId = `order_test_${crypto.randomUUID().replace(/-/g, '')}`;
    const order = await prisma.subscriptionOrder.create({
      data: {
        orderId,
        businessId,
        tier,
        amount,
        currency: 'INR',
        status,
      },
    });
    orderIds.push(orderId);
    return order;
  }

  function mockPayment(
    paymentId: string,
    orderId: string,
    amount: number,
    overrides: Record<string, unknown> = {}
  ) {
    payments.set(paymentId, {
      id: paymentId,
      entity: 'payment',
      order_id: orderId,
      amount,
      currency: 'INR',
      status: 'captured',
      captured: true,
      amount_refunded: 0,
      ...overrides,
    });
  }

  try {
    (config.razorpay as any).keyId = 'local_dummy_key';
    (config.razorpay as any).keySecret = testKeySecret;
    (config.razorpay as any).webhookSecret = testWebhookSecret;

    // Every newly constructed Razorpay client gets local mock methods.
    (Razorpay as any).prototype.addResources = function (this: any) {
      this.orders = {
        create: async (request: any) => {
          orderRequests.push(request);
          mockOrderSequence += 1;
          return { id: `order_mock_${mockOrderSequence}` };
        },
        fetchPayments: async (orderId: string) => ({
          items: [...payments.values()].filter((p: any) => p.order_id === orderId),
        }),
      };

      this.payments = {
        fetch: async (paymentId: string) => {
          paymentFetchCalls += 1;
          const payment = payments.get(paymentId);
          if (!payment) {
            throw new Error('MOCK_PAYMENT_NOT_FOUND');
          }
          return { ...payment };
        },
      };
    };

    await t.test('creates an order through mocked Razorpay only', async () => {
      const business = await makeBusiness();

      const result = await createSubscriptionOrder({
        businessId: business.id,
        tier: 'silver',
      });

      assert.equal(result.orderId, 'order_mock_1');
      // Silver ₹1699 + 18% GST ₹305.82 = ₹2004.82
      assert.equal(result.amount, 200482);
      assert.equal(result.baseAmount, 169900);
      assert.equal(result.gstAmount, 30582);
      assert.equal(result.currency, 'INR');
      assert.equal(orderRequests.length, 1);

      const saved = await prisma.subscriptionOrder.findUnique({
        where: { orderId: result.orderId },
      });

      assert.equal(saved?.status, 'created');
      assert.equal(saved?.amount, 200482);
      assert.equal(saved?.businessId, business.id);

      orderIds.push(result.orderId);
    });

    await t.test('rejects missing business without selecting another business', async () => {
      const countBefore = await prisma.business.count();

      await assert.rejects(
        createSubscriptionOrder({
          businessId: `missing_${crypto.randomUUID()}`,
          tier: 'silver',
        }),
        /BUSINESS_NOT_FOUND/
      );

      assert.equal(await prisma.business.count(), countBefore);
    });

    await t.test('rejects invalid payment signature before contacting Razorpay', async () => {
      const business = await makeBusiness();
      const order = await makeOrder(business.id, 'silver', 149900);
      const callsBefore = paymentFetchCalls;

      await assert.rejects(
        verifySubscriptionPayment({
          businessId: business.id,
          orderId: order.orderId,
          paymentId: 'pay_invalid_signature',
          signature: 'invalid',
        }),
        /SIGNATURE_VERIFICATION_FAILED/
      );

      assert.equal(paymentFetchCalls, callsBefore);
      assert.equal(
        (await prisma.subscriptionOrder.findUnique({
          where: { id: order.id },
        }))?.status,
        'created'
      );
    });

    await t.test('rejects a captured payment with the wrong amount', async () => {
      const business = await makeBusiness();
      const order = await makeOrder(business.id, 'silver', 149900);
      const paymentId = `pay_wrong_amount_${crypto.randomUUID()}`;

      mockPayment(paymentId, order.orderId, 149899);

      await assert.rejects(
        verifySubscriptionPayment({
          businessId: business.id,
          orderId: order.orderId,
          paymentId,
          signature: signPayment(order.orderId, paymentId),
        }),
        /PAYMENT_AMOUNT_OR_CURRENCY_MISMATCH/
      );

      assert.equal(
        (await prisma.subscriptionOrder.findUnique({
          where: { id: order.id },
        }))?.status,
        'created'
      );

      assert.equal(
        (await prisma.business.findUnique({
          where: { id: business.id },
        }))?.subscriptionTier,
        'free'
      );
    });

    await t.test('rejects an authorised but uncaptured payment', async () => {
      const business = await makeBusiness();
      const order = await makeOrder(business.id, 'silver', 149900);
      const paymentId = `pay_uncaptured_${crypto.randomUUID()}`;

      mockPayment(paymentId, order.orderId, 149900, {
        status: 'authorized',
        captured: false,
      });

      await assert.rejects(
        verifySubscriptionPayment({
          businessId: business.id,
          orderId: order.orderId,
          paymentId,
          signature: signPayment(order.orderId, paymentId),
        }),
        /PAYMENT_NOT_CAPTURED/
      );
    });

    await t.test('accepts a captured payment and processes a retry only once', async () => {
      const business = await makeBusiness();
      const order = await makeOrder(business.id, 'silver', 149900);
      const paymentId = `pay_success_${crypto.randomUUID()}`;

      mockPayment(paymentId, order.orderId, 149900);

      const params = {
        businessId: business.id,
        orderId: order.orderId,
        paymentId,
        signature: signPayment(order.orderId, paymentId),
      };

      const first = await verifySubscriptionPayment(params);
      assert.equal(first.success, true);
      assert.equal(first.alreadyProcessed, false);
      assert.equal(first.tier, 'silver');

      const second = await verifySubscriptionPayment(params);
      assert.equal(second.success, true);
      assert.equal(second.alreadyProcessed, true);

      const savedOrder = await prisma.subscriptionOrder.findUnique({
        where: { id: order.id },
      });
      const savedBusiness = await prisma.business.findUnique({
        where: { id: business.id },
      });

      assert.equal(savedOrder?.status, 'paid');
      assert.equal(savedOrder?.paymentId, paymentId);
      assert.equal(savedBusiness?.subscriptionTier, 'silver');
      assert.equal(savedBusiness?.subscriptionStatus, 'active');
    });

    await t.test('rejects reusing a payment ID on another order', async () => {
      const business = await makeBusiness();
      const order = await makeOrder(business.id, 'starter', 57900);
      const reusedPaymentId = `pay_reused_${crypto.randomUUID()}`;

      mockPayment(reusedPaymentId, order.orderId, 57900);

      await verifySubscriptionPayment({
        businessId: business.id,
        orderId: order.orderId,
        paymentId: reusedPaymentId,
        signature: signPayment(order.orderId, reusedPaymentId),
      });

      const secondBusiness = await makeBusiness();
      const secondOrder = await makeOrder(secondBusiness.id, 'business_pro', 499900);

      // Simulate a malicious/inconsistent gateway response. The database
      // uniqueness constraint must still reject the already-used payment ID.
      mockPayment(reusedPaymentId, secondOrder.orderId, 499900);

      await assert.rejects(
        verifySubscriptionPayment({
          businessId: secondBusiness.id,
          orderId: secondOrder.orderId,
          paymentId: reusedPaymentId,
          signature: signPayment(secondOrder.orderId, reusedPaymentId),
        }),
        /PAYMENT_ALREADY_USED/
      );

      assert.equal(
        (await prisma.business.findUnique({
          where: { id: secondBusiness.id },
        }))?.subscriptionTier,
        'free'
      );
    });

    await t.test('processes a valid captured webhook and accepts its duplicate', async () => {
      const business = await makeBusiness();
      const order = await makeOrder(business.id, 'gold', 299900);
      const paymentId = `pay_webhook_${crypto.randomUUID()}`;

      mockPayment(paymentId, order.orderId, 299900);

      const body = JSON.stringify({
        event: 'payment.captured',
        payload: {
          payment: {
            entity: {
              id: paymentId,
              order_id: order.orderId,
            },
          },
          order: {
            entity: {
              id: order.orderId,
            },
          },
        },
      });

      const signature = signWebhook(body);
      const eventId = `evt_webhook_${crypto.randomUUID()}`;

      const first = await handleRazorpayWebhook({
        rawBody: body,
        signature,
        eventId,
      });

      assert.equal(first.received, true);
      assert.equal(first.alreadyProcessed, false);
      assert.equal(first.duplicate, false);

      const second = await handleRazorpayWebhook({
        rawBody: body,
        signature,
        eventId,
      });

      assert.equal(second.received, true);
      assert.equal(second.duplicate, true);

      const savedEvent = await prisma.razorpayWebhookEvent.findUnique({
        where: { eventId },
      });

      assert.equal(savedEvent?.eventType, 'payment.captured');
      assert.equal(savedEvent?.status, 'processed');
      assert.equal(
        savedEvent?.payloadHash,
        crypto.createHash('sha256').update(body).digest('hex')
      );

      const changedBody = body.replace('payment.captured', 'order.paid');

      await assert.rejects(
        handleRazorpayWebhook({
          rawBody: changedBody,
          signature: signWebhook(changedBody),
          eventId,
        }),
        /WEBHOOK_EVENT_ID_PAYLOAD_MISMATCH/
      );

      const savedBusiness = await prisma.business.findUnique({
        where: { id: business.id },
      });

      assert.equal(savedBusiness?.subscriptionTier, 'gold');
    });

    await t.test('rejects an invalid webhook signature', async () => {
      await assert.rejects(
        handleRazorpayWebhook({
          rawBody: '{"event":"payment.captured","payload":{}}',
          signature: 'invalid',
          eventId: `evt_invalid_${crypto.randomUUID()}`,
        }),
        /INVALID_WEBHOOK_SIGNATURE/
      );
    });

    await t.test('credits Gold customers correctly when upgrading to Business Pro', async () => {
      const expiry = new Date(Date.now() + 100 * 24 * 60 * 60 * 1000);
      const business = await makeBusiness('gold', expiry);

      await prisma.subscriptionOrder.create({
        data: {
          orderId: `order_paid_gold_${crypto.randomUUID()}`,
          businessId: business.id,
          tier: 'gold',
          amount: 299900,
          currency: 'INR',
          status: 'paid',
          paidAt: new Date(),
        },
      });

      const quote = await calculateUpgradeQuote(
        business.id,
        'business_pro'
      );

      assert.equal(quote.targetPriceInPaise, 499900);
      assert.equal(quote.creditInPaise, 299900);
      assert.equal(quote.baseInPaise, 200000);
      assert.equal(quote.gstInPaise, 36000);
      assert.equal(quote.netPayableInPaise, 236000);
      assert.equal(quote.isUpgrade, true);
    });

    await t.test('new prices with 18% GST; existing subscribers keep the price they bought at', async () => {
      const expiry = new Date(Date.now() + 100 * 24 * 60 * 60 * 1000);

      // A new customer buying Starter: ₹799 + ₹143.82 GST.
      const fresh = await makeBusiness();
      const starterQuote = await calculateUpgradeQuote(fresh.id, 'starter');
      assert.equal(starterQuote.baseInPaise, 79900);
      assert.equal(starterQuote.gstInPaise, 14382);
      assert.equal(starterQuote.netPayableInPaise, 94282);

      // An existing Starter bought at ₹579 (old order, no price recorded):
      // credit ₹579 → Silver ₹1699 − ₹579 = ₹1120 + ₹201.60 GST.
      const oldStarter = await makeBusiness('starter', expiry);
      await prisma.subscriptionOrder.create({
        data: { orderId: `order_old_starter_${crypto.randomUUID()}`, businessId: oldStarter.id, tier: 'starter',
          amount: 57900, currency: 'INR', status: 'paid', paidAt: new Date() },
      });
      const oldQuote = await calculateUpgradeQuote(oldStarter.id, 'silver');
      assert.equal(oldQuote.creditInPaise, 57900);
      assert.equal(oldQuote.baseInPaise, 112000);
      assert.equal(oldQuote.gstInPaise, 20160);
      assert.equal(oldQuote.netPayableInPaise, 132160);

      // A Starter bought at the new ₹799 (+GST) credits ₹799 (GST is not credited).
      const newStarter = await makeBusiness('starter', expiry);
      await prisma.subscriptionOrder.create({
        data: { orderId: `order_new_starter_${crypto.randomUUID()}`, businessId: newStarter.id, tier: 'starter',
          amount: 94282, currency: 'INR', status: 'paid', paidAt: new Date(),
          notes: JSON.stringify({ planPriceInPaise: 79900, gstInPaise: 14382 }) },
      });
      const newQuote = await calculateUpgradeQuote(newStarter.id, 'silver');
      assert.equal(newQuote.creditInPaise, 79900);
      assert.equal(newQuote.baseInPaise, 90000);
      assert.equal(newQuote.netPayableInPaise, 106200);

      // Downgrades are allowed and charged in full (+GST).
      const down = await calculateUpgradeQuote(newStarter.id, 'starter');
      assert.equal(down.creditInPaise, 0);
      assert.equal(down.netPayableInPaise, 94282);
    });

    await t.test('a paid order whose confirmation never arrived is activated by the server check, once', async () => {
      const paidBiz = await makeBusiness();
      const lost = await makeOrder(paidBiz.id, 'silver', 200482);
      mockPayment(`pay_lost_${crypto.randomUUID()}`, lost.orderId, 200482);
      const short = await makeBusiness();
      const wrong = await makeOrder(short.id, 'silver', 200482);
      mockPayment(`pay_short_${crypto.randomUUID()}`, wrong.orderId, 100);
      const unpaid = await makeBusiness();
      await makeOrder(unpaid.id, 'starter', 94282);

      const first = await reconcilePendingSubscriptionOrders();
      assert.ok(first.activated >= 1);
      const saved = await prisma.subscriptionOrder.findUnique({ where: { orderId: lost.orderId } });
      assert.equal(saved?.status, 'paid');
      assert.equal((await prisma.business.findUnique({ where: { id: paidBiz.id } }))?.subscriptionTier, 'silver');
      assert.equal((await prisma.subscriptionOrder.findUnique({ where: { orderId: wrong.orderId } }))?.status, 'created',
        'a payment of the wrong amount is never accepted');
      assert.equal((await prisma.business.findUnique({ where: { id: unpaid.id } }))?.subscriptionTier, 'free');

      const again = await reconcilePendingSubscriptionOrders();
      assert.equal((await prisma.subscriptionOrder.count({ where: { orderId: lost.orderId, status: 'paid' } })), 1);
      assert.ok(again.checked >= 0);
    });

    console.log('All payment-hardening test cases completed.');
  } finally {
    try {
      if (businessIds.length > 0) {
        await prisma.auditLog.deleteMany({
          where: { businessId: { in: businessIds } },
        });
        await prisma.subscriptionInvoice.deleteMany({
          where: { businessId: { in: businessIds } },
        });
        await prisma.subscriptionOrder.deleteMany({
          where: { businessId: { in: businessIds } },
        });
        await prisma.business.deleteMany({
          where: { id: { in: businessIds } },
        });
      }
    } finally {
      (Razorpay as any).prototype.addResources = originalAddResources;
      (config.razorpay as any).keyId = oldConfig.keyId;
      (config.razorpay as any).keySecret = oldConfig.keySecret;
      (config.razorpay as any).webhookSecret = oldConfig.webhookSecret;
      await prisma.$disconnect();
    }
  }
});
