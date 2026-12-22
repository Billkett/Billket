import test from 'node:test';
import assert from 'node:assert';
import { app } from '../src/server.js';
import { prisma } from '../src/services/db.js';
import crypto from 'node:crypto';
import { setFieldKeyForTesting } from '../src/lib/field_crypto.js';

// NIC portal passwords are only ever saved encrypted; give the tests a key.
setFieldKeyForTesting(crypto.randomBytes(32));

test('Sandbox Service & Compliance Engine Endpoints', async (t) => {
  // Setup authenticated business with Silver tier
  const regRes = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/register',
    payload: {
      name: 'Compliance User',
      email: `compliance-${Date.now()}@test.com`,
      password: 'password123',
      businessName: 'Modern Retail Enterprises Pvt Ltd',
    },
  });
  const { token, business } = regRes.json() as any;
  await prisma.business.update({
    where: { id: business.id },
    data: {
      subscriptionTier: 'silver',
      subscriptionStatus: 'active',
      subscriptionExpiresAt: new Date(Date.now() + 365 * 24 * 60 * 60 * 1000),
    },
  });
  const authHeaders = {
    authorization: `Bearer ${token}`,
    'x-business-id': business.id,
  };
  // The compliance routes file against an invoice that exists in the business.
  await prisma.invoice.create({
    data: {
      businessId: business.id,
      number: 'INV-2026-9001',
      customerName: 'Apex Electronics',
      date: new Date('2026-10-10'),
      subtotal: 5000000,
      total: 5900000,
      items: { create: [{ name: 'Laptop', hsn: '8471', gstRate: 18, quantity: 10, price: 500000, taxable: 5000000, tax: 900000, unit: 'pc' }] },
    },
  });

  await t.test('GET /api/v1/gst/lookup/:gstin returns complete Billbook fields', async () => {
    // 1. Pre-configured enterprise profile
    const res = await app.inject({
      method: 'GET',
      url: '/api/v1/gst/lookup/29AAAAA0000A1Z5',
      headers: authHeaders,
    });
    assert.strictEqual(res.statusCode, 200);
    const body = JSON.parse(res.body);
    assert.strictEqual(body.valid, true);
    assert.strictEqual(body.tradeName, 'Modern Retail Store');
    assert.strictEqual(body.legalName, 'Modern Retail Enterprises Pvt Ltd');
    assert.strictEqual(body.pan, 'AAAAA0000A');
    assert.strictEqual(body.stateCode, '29');
    assert.strictEqual(body.state, 'Karnataka');
    assert.strictEqual(body.city, 'Bengaluru');
    assert.strictEqual(body.pinCode, '560001');
    assert.strictEqual(body.constitution, 'Private Limited Company');
    assert.strictEqual(body.taxpayerType, 'Regular');
    assert.strictEqual(body.isComposition, false);
    assert.strictEqual(body.status, 'Active');
    assert.strictEqual(body.shippingAddress, 'Modern Retail Store, 104, MG Road, Brigade Junction, Bengaluru, Karnataka - 560001');

    // 1b. Indian Bank institutional profile
    const resBank = await app.inject({
      method: 'GET',
      url: '/api/v1/gst/lookup/33AAACI1607G2Z5',
      headers: authHeaders,
    });
    assert.strictEqual(resBank.statusCode, 200);
    const bodyBank = JSON.parse(resBank.body);
    assert.strictEqual(bodyBank.valid, true);
    assert.strictEqual(bodyBank.tradeName, 'Indian Bank');
    assert.strictEqual(bodyBank.legalName, 'Indian Bank');
    assert.strictEqual(bodyBank.stateCode, '33');
    assert.strictEqual(bodyBank.state, 'Tamil Nadu');
    assert.strictEqual(bodyBank.city, 'Chennai');
    assert.strictEqual(bodyBank.pinCode, '600014');
    assert.strictEqual(bodyBank.isOnlineFetched, true);
    assert.ok(bodyBank.address.includes('Royapettah, Chennai'));

    // 2. Deterministic fallback for any valid Indian GSTIN
    const res2 = await app.inject({
      method: 'GET',
      url: '/api/v1/gst/lookup/27ABCFE1234F1Z5',
      headers: authHeaders,
    });
    assert.strictEqual(res2.statusCode, 200);
    const body2 = JSON.parse(res2.body);
    assert.strictEqual(body2.valid, true);
    assert.strictEqual(body2.pan, 'ABCFE1234F');
    assert.strictEqual(body2.stateCode, '27');
    assert.strictEqual(body2.state, 'Maharashtra');
    assert.strictEqual(body2.constitution, 'Partnership / LLP');
    assert.ok(body2.shippingAddress && body2.shippingAddress.includes('Enterprise ABCFE'));
  });

  await t.test('POST /api/v1/einvoice/generate generates compliant IRN, Ack and Signed QR Code', async () => {
    const payload = {
      invoiceNumber: 'INV-2026-9001',
      invoiceDate: '2026-10-10',
      supplyType: 'B2B',
      sellerGstin: '29AAAAA0000A1Z5',
      sellerLegalName: 'Modern Retail Enterprises Pvt Ltd',
      sellerTradeName: 'Modern Retail Store',
      sellerAddress: '104, MG Road, Brigade Junction',
      sellerCity: 'Bengaluru',
      sellerStateCode: '29',
      sellerPincode: '560001',
      buyerGstin: '27AAPFU0939F1ZV',
      buyerLegalName: 'Apex Electronics & Trade LLP',
      buyerTradeName: 'Apex Electronics',
      buyerAddress: 'Shop 12, Lamington Road',
      buyerCity: 'Mumbai',
      buyerStateCode: '27',
      buyerPincode: '400007',
      placeOfSupply: '27',
      items: [
        {
          itemNo: 1,
          productName: 'Commercial Thermal POS System',
          hsn: '84705000',
          quantity: 2,
          unit: 'NOS',
          unitPrice: 2500000,
          grossAmount: 5000000,
          discount: 0,
          taxableAmount: 5000000,
          gstRate: 18,
          igstAmount: 900000,
          totalItemValue: 5900000,
        },
      ],
      taxableAmount: 5000000,
      igstAmount: 900000,
      totalInvoiceValue: 5900000,
    };

    const res = await app.inject({
      method: 'POST',
      url: '/api/v1/einvoice/generate',
      headers: authHeaders,
      payload: { ...payload, businessId: business.id },
    });

    assert.strictEqual(res.statusCode, 200);
    const body = JSON.parse(res.body);
    assert.strictEqual(body.success, true);
    assert.strictEqual(body.status, 'ACT');
    assert.strictEqual(body.nicSchemaVersion, '1.03');
    // IRN must be 64 hexadecimal characters
    assert.strictEqual(typeof body.irn, 'string');
    assert.strictEqual(body.irn.length, 64);
    assert.match(body.irn, /^[0-9a-f]{64}$/);
    // AckNo must be 15 digits
    assert.strictEqual(typeof body.ackNo, 'string');
    assert.strictEqual(body.ackNo.length, 15);
    // Signed QR Code string must be present
    assert.ok(body.signedQrCode && body.signedQrCode.length > 50);

    // Test E-Invoice cancellation within 24h
    const cancelRes = await app.inject({
      method: 'POST',
      url: '/api/v1/einvoice/cancel',
      headers: authHeaders,
      payload: {
        businessId: business.id,
        irn: body.irn,
        reason: '3', // Order Cancelled
        remarks: 'Client cancelled transaction',
      },
    });
    assert.strictEqual(cancelRes.statusCode, 200);
    const cancelBody = JSON.parse(cancelRes.body);
    assert.strictEqual(cancelBody.success, true);
    assert.strictEqual(cancelBody.irn, body.irn);
    assert.strictEqual(cancelBody.status, 'CNL');
  });

  await t.test('POST /api/v1/ewaybill/generate takes the goods from the stored invoice when the app sends none', async () => {
    await prisma.invoice.create({ data: { businessId: business.id, number: 'INV-APP-1', customerName: 'Walk-in', date: new Date('2026-10-11'), total: 118000, items: { create: [{ name: 'Rice', hsn: '1006', gstRate: 5, quantity: 2, price: 50000, taxable: 100000, unit: 'kg' }] } } });
    const base = { businessId: business.id, invoiceNumber: 'INV-APP-1', invoiceDate: '2026-10-11', fromGstin: '29AAAAA0000A1Z5', fromTradeName: 'Store', fromAddress: 'MG Road', fromCity: 'Bengaluru', fromPincode: '560001', fromStateCode: '29', toGstin: 'URP', toTradeName: 'Walk-in', toAddress: 'Market', toCity: 'Bengaluru', toPincode: '560002', toStateCode: '29', totalValue: 100000, totInvValue: 105000, distanceKm: 12, vehicleNo: 'ka 01 ab 1234', transportMode: 'Road' };
    const res = await app.inject({ method: 'POST', url: '/api/v1/ewaybill/generate', headers: authHeaders, payload: base });
    assert.strictEqual(res.statusCode, 200, res.body);
    assert.strictEqual(JSON.parse(res.body).vehicleNo, 'KA01AB1234');
    const saved = await prisma.invoice.findFirst({ where: { businessId: business.id, number: 'INV-APP-1' } });
    assert.strictEqual(saved?.ewbTransportMode, 'Road');
    const rail = await app.inject({ method: 'POST', url: '/api/v1/ewaybill/generate', headers: authHeaders, payload: { ...base, invoiceNumber: 'INV-2026-9001', vehicleNo: '', transportMode: 'Rail' } });
    assert.strictEqual(rail.statusCode, 400);
    assert.match(JSON.parse(rail.body).error, /transport document number/);
  });

  await t.test('POST /api/v1/ewaybill/generate generates authentic 12-digit E-Way Bill and slip', async () => {
    const payload = {
      businessId: business.id,
      invoiceNumber: 'INV-2026-9001',
      invoiceDate: '2026-10-10',
      subSupplyType: '1',
      docType: 'INV',
      fromGstin: '29AAAAA0000A1Z5',
      fromTradeName: 'Modern Retail Store',
      fromAddress: '104, MG Road, Brigade Junction',
      fromCity: 'Bengaluru',
      fromPincode: '560001',
      fromStateCode: '29',
      toGstin: '27AAPFU0939F1ZV',
      toTradeName: 'Apex Electronics',
      toAddress: 'Shop 12, Lamington Road',
      toCity: 'Mumbai',
      toPincode: '400007',
      toStateCode: '27',
      totalValue: 5000000,
      igstValue: 900000,
      totInvValue: 5900000,
      distanceKm: 980,
      vehicleNo: 'KA01AB1234',
      vehicleType: 'R',
      transportMode: 'Road',
      transporterName: 'VRL Logistics',
      items: [{ productName: 'Laptop', hsn: '8471', quantity: 10, unit: 'pc', taxableAmount: 5000000, gstRate: 18 }],
    };

    const res = await app.inject({
      method: 'POST',
      url: '/api/v1/ewaybill/generate',
      headers: authHeaders,
      payload,
    });

    assert.strictEqual(res.statusCode, 200);
    const body = JSON.parse(res.body);
    assert.strictEqual(body.success, true);
    assert.strictEqual(body.status, 'ACT');
    // E-Way Bill Number must be exactly 12 digits
    assert.strictEqual(typeof body.ewbNo, 'string');
    assert.strictEqual(body.ewbNo.length, 12);
    assert.match(body.ewbNo, /^[0-9]{12}$/);
    assert.strictEqual(body.vehicleNo, 'KA01AB1234');
    assert.strictEqual(body.distanceKm, 980);
    assert.ok(body.validUntil);

    // Test E-Way Bill cancellation
    const cancelRes = await app.inject({
      method: 'POST',
      url: '/api/v1/ewaybill/cancel',
      headers: authHeaders,
      payload: {
        businessId: business.id,
        ewbNo: body.ewbNo,
        reason: '2', // Order Cancelled
        remarks: 'Order cancelled by buyer',
      },
    });
    // Test E-Way Bill Verification via Sandbox.co.in GSP
    const verifyRes = await app.inject({
      method: 'GET',
      url: `/api/v1/ewaybill/verify/${body.ewbNo}`,
      headers: authHeaders,
    });
    assert.strictEqual(verifyRes.statusCode, 200);
    const verifyBody = JSON.parse(verifyRes.body);
    assert.strictEqual(verifyBody.success, true);
    assert.strictEqual(verifyBody.valid, true);
    assert.strictEqual(verifyBody.isGenuine, true);
    assert.strictEqual(verifyBody.ewbNo, body.ewbNo);
    assert.strictEqual(verifyBody.status, 'ACT');
    assert.ok(verifyBody.verifiedVia);

    // Reject 11-digit random fake number
    const fakeRes = await app.inject({
      method: 'GET',
      url: '/api/v1/ewaybill/verify/58575885788',
      headers: authHeaders,
    });
    assert.strictEqual(fakeRes.statusCode, 400);
    const fakeBody = JSON.parse(fakeRes.body);
    assert.strictEqual(fakeBody.valid, false);
    assert.strictEqual(fakeBody.isGenuine, false);
    assert.ok(fakeBody.error);
  });

  await t.test('GET & POST /api/v1/compliance/credentials manages NIC portal credentials', async () => {
    // 1. Initial check - not configured
    const getRes1 = await app.inject({
      method: 'GET',
      url: '/api/v1/compliance/credentials',
      headers: authHeaders,
    });
    assert.strictEqual(getRes1.statusCode, 200);
    const getBody1 = JSON.parse(getRes1.body);
    assert.strictEqual(getBody1.configured, false);
    assert.strictEqual(getBody1.username, '');

    // 2. Set credentials
    const postRes = await app.inject({
      method: 'POST',
      url: '/api/v1/compliance/credentials',
      headers: authHeaders,
      payload: {
        username: 'nic_user_test',
        password: 'nic_password_123',
        gstin: '29AAAAA0000A1Z5',
      },
    });
    assert.strictEqual(postRes.statusCode, 200);
    const postBody = JSON.parse(postRes.body);
    assert.strictEqual(postBody.success, true);
    assert.ok(postBody.expiresAt);

    // 3. Verify configured state
    const getRes2 = await app.inject({
      method: 'GET',
      url: '/api/v1/compliance/credentials',
      headers: authHeaders,
    });
    assert.strictEqual(getRes2.statusCode, 200);
    const getBody2 = JSON.parse(getRes2.body);
    assert.strictEqual(getBody2.configured, true);
    assert.strictEqual(getBody2.username, 'nic_user_test');
    assert.strictEqual(getBody2.hasSession, true);
    // The e-way bill portal is separate: not connected until it is saved on its own.
    assert.strictEqual(getBody2.ewb.configured, false);
  });

  await t.test('POST /api/v1/compliance/credentials with portal=ewb saves the e-way bill API user separately', async () => {
    const postRes = await app.inject({
      method: 'POST',
      url: '/api/v1/compliance/credentials',
      headers: authHeaders,
      payload: { portal: 'ewb', username: 'ewb_api_user_test', password: 'ewb_password_123', gstin: '29AAAAA0000A1Z5' },
    });
    assert.strictEqual(postRes.statusCode, 200);
    const postBody = JSON.parse(postRes.body);
    assert.strictEqual(postBody.success, true);
    assert.strictEqual(postBody.portal, 'ewb');

    const getRes = await app.inject({ method: 'GET', url: '/api/v1/compliance/credentials', headers: authHeaders });
    const body = JSON.parse(getRes.body);
    assert.strictEqual(body.ewb.configured, true);
    assert.strictEqual(body.ewb.username, 'ewb_api_user_test');
    assert.strictEqual(body.ewb.hasSession, true);
    // The e-invoice login is untouched.
    assert.strictEqual(body.username, 'nic_user_test');
    // The password never comes back, and it is stored encrypted.
    assert.ok(!getRes.body.includes('ewb_password_123'));
    const stored = await prisma.business.findFirst({ where: { ewbUsername: 'ewb_api_user_test' }, select: { ewbPassword: true, ewbSessionToken: true } });
    assert.ok(stored?.ewbPassword && stored.ewbPassword !== 'ewb_password_123');
    assert.ok(stored?.ewbSessionToken && !stored.ewbSessionToken.startsWith('mock_ewb_session_'));
  });
});
