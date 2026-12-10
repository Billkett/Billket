import assert from 'node:assert/strict';
import test from 'node:test';

import { app } from '../src/server.js';
import { givePlan } from './plan-helper.js';
import { prisma } from '../src/services/db.js';

test('GET /health is public', async () => {
  const response = await app.inject({
    method: 'GET',
    url: '/health',
  });

  assert.equal(response.statusCode, 200);
  assert.deepEqual(response.json(), {
    ok: true,
    service: 'pricepilot-bill-backend',
  });
});

test('POST /api/v1/auth/register creates a user and token', async () => {
  const email = `test.user.${Date.now()}@example.com`;
  const response = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/register',
    payload: {
      name: 'Test User',
      email,
      password: 'secret123',
    },
  });

  assert.equal(response.statusCode, 201);
  const body = response.json() as { token: string; user: { email: string } };
  assert.equal(body.user.email, email);
  assert.ok(body.token.length > 20);
});

test('GET /api/v1/businesses requires a bearer token', async () => {
  const response = await app.inject({
    method: 'GET',
    url: '/api/v1/businesses',
  });

  assert.equal(response.statusCode, 401);
  assert.equal(response.json().error, 'Missing bearer token');
});

test('POST /api/v1/auth/refresh issues fresh token from valid or expired token', async () => {
  const email = `refresh.user.${Date.now()}@example.com`;
  const regRes = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/register',
    payload: {
      name: 'Refresh Test User',
      email,
      password: 'password123',
    },
  });
  assert.equal(regRes.statusCode, 201);
  const { token } = regRes.json() as any;

  // Refresh using Authorization header
  const refreshRes = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/refresh',
    headers: {
      authorization: `Bearer ${token}`,
    },
  });
  assert.equal(refreshRes.statusCode, 200);
  const refreshed = refreshRes.json() as any;
  assert.ok(refreshed.token);
  assert.equal(refreshed.user.email, email);

  // Reject malformed/invalid token
  const invalidRes = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/refresh',
    payload: { token: 'invalid_malformed_token' },
  });
  assert.equal(invalidRes.statusCode, 401);
});

test('Full Business Flow: Entities, Sync Push & Pull', async () => {
  // 1. Register user
  const email = `flow.user.${Date.now()}@example.com`;
  const regRes = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/register',
    payload: {
      name: 'Flow User',
      email,
      password: 'secret123',
    },
  });
  const { token } = regRes.json() as { token: string };
  const authHeaders = { authorization: `Bearer ${token}` };

  // 2. Create Business
  const bizRes = await app.inject({
    method: 'POST',
    url: '/api/v1/businesses',
    headers: authHeaders,
    payload: {
      name: 'Retail Traders Hub',
      currency: 'INR',
    },
  });
  assert.equal(bizRes.statusCode, 201);
  const business = bizRes.json() as { id: string; name: string };
  await givePlan(business.id);
  const bizHeaders = { ...authHeaders, 'x-business-id': business.id };

  // 3. Create Supplier
  const supRes = await app.inject({
    method: 'POST',
    url: '/api/v1/suppliers',
    headers: bizHeaders,
    payload: {
      businessId: business.id,
      name: 'Evergreen Wholesalers',
      phone: '9876543210',
      state: 'Maharashtra',
    },
  });
  assert.equal(supRes.statusCode, 201);

  // 4. Create Bank Account & Cheque
  const bankRes = await app.inject({
    method: 'POST',
    url: '/api/v1/bank-accounts',
    headers: bizHeaders,
    payload: {
      businessId: business.id,
      bankName: 'State Bank of India',
      accountNumber: '1122334455',
      openingBalance: 50000,
    },
  });
  assert.equal(bankRes.statusCode, 201);

  const chqRes = await app.inject({
    method: 'POST',
    url: '/api/v1/cheques',
    headers: bizHeaders,
    payload: {
      businessId: business.id,
      chequeNumber: 'CHQ-9901',
      bankName: 'HDFC Bank',
      amount: 15000,
      date: new Date().toISOString(),
      type: 'in',
      status: 'Pending',
    },
  });
  assert.equal(chqRes.statusCode, 201);

  // 5. Test Sync Push (Materializes into DB)
  const pushRes = await app.inject({
    method: 'POST',
    url: '/api/v1/sync/push',
    headers: bizHeaders,
    payload: {
      businessId: business.id,
      entity: 'customer',
      entityId: `cust-sync-${Date.now()}`,
      op: 'upsert',
      payload: JSON.stringify({
        name: 'Aarav Sharma',
        phone: '9898989898',
        city: 'Pune',
      }),
      idempotencyKey: `key-cust-${Date.now()}`,
    },
  });
  assert.equal(pushRes.statusCode, 202);
  const pushBody = pushRes.json() as { accepted: boolean; record: { status: string } };
  assert.equal(pushBody.accepted, true);
  assert.equal(pushBody.record.status, 'synced');

  // 6. Test Sync Pull (Returns delta changes)
  const pullRes = await app.inject({
    method: 'GET',
    url: `/api/v1/sync/pull?since=${new Date(Date.now() - 60000).toISOString()}`,
    headers: bizHeaders,
  });
  assert.equal(pullRes.statusCode, 200);
  const pullBody = pullRes.json() as { changes: Array<{ entity: string }>; serverTime: string };
  assert.ok(Array.isArray(pullBody.changes));
  assert.ok(pullBody.changes.length >= 1);
  assert.ok(pullBody.serverTime);
});

test('GET /api/v1/gst/lookup/:gstin resolves business profile and deterministic fallback', async () => {
  // GST lookup needs a signed-in user (the Free plan counts lookups per business).
  const anon = await app.inject({ method: 'GET', url: '/api/v1/gst/lookup/29AAAAA0000A1Z5' });
  assert.equal(anon.statusCode, 401);
  const reg = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/register',
    payload: { name: 'GST User', email: `gst.user.${Date.now()}@example.com`, password: 'secret123' },
  });
  const gstHeaders = { authorization: `Bearer ${(reg.json() as any).token}` };

  // Test demo sandbox profile
  const demoRes = await app.inject({
    method: 'GET',
    url: '/api/v1/gst/lookup/29AAAAA0000A1Z5',
    headers: gstHeaders,
  });
  assert.equal(demoRes.statusCode, 200);
  const demoBody = demoRes.json() as any;
  assert.equal(demoBody.valid, true);
  assert.equal(demoBody.stateCode, '29');
  assert.equal(demoBody.state, 'Karnataka');
  assert.equal(demoBody.businessName, 'Modern Retail Store');
  assert.equal(demoBody.pan, 'AAAAA0000A');
  assert.equal(demoBody.constitution, 'Private Limited Company');

  // Test 16GPZPD6335F1ZH (Balaji Enterprise)
  const balajiRes = await app.inject({
    method: 'GET',
    url: '/api/v1/gst/lookup/16GPZPD6335F1ZH',
    headers: gstHeaders,
  });
  assert.equal(balajiRes.statusCode, 200);
  const balajiBody = balajiRes.json() as any;
  assert.equal(balajiBody.valid, true);
  assert.equal(balajiBody.stateCode, '16');
  assert.equal(balajiBody.state, 'Tripura');
  assert.equal(balajiBody.businessName, 'BALAJI ENTERPRISE');
  assert.equal(balajiBody.pan, 'GPZPD6335F');
  assert.equal(balajiBody.city, 'Dharmanagar');
  assert.equal(balajiBody.address, 'Ward No 9, Dharmanagar, North Tripura, Tripura - 799250');
  assert.equal(balajiBody.constitution, 'Sole Proprietorship');
});

test('POST /api/v1/auth/google provisions cloud tenant and issues JWT token', async () => {
  const email = `cloud.owner.${Date.now()}@gmail.com`;
  const res = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/google',
    payload: {
      email,
      name: 'Cloud Owner',
      avatarUrl: 'https://lh3.googleusercontent.com/avatar.jpg',
      businessName: 'Cloud Electronics',
    },
  });

  assert.equal(res.statusCode, 200);
  const body = res.json() as {
    token: string;
    user: { id: string; email: string; displayName: string; photoUrl: string; provider: string };
    business: { id: string; name: string };
    is_new_user: boolean;
  };

  assert.ok(body.token.length > 20);
  assert.equal(body.user.email, email);
  assert.equal(body.user.displayName, 'Cloud Owner');
  assert.equal(body.user.provider, 'google');
  assert.ok(body.business.id);
  assert.equal(body.business.name, 'Cloud Electronics');
});

test('POST /api/v1/auth/google verifies idToken and prevents unauthenticated access', async () => {
  // Test with mock_id_token
  const res = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/google',
    payload: {
      idToken: 'mock_google_id_token_secure_9999',
      businessName: 'Secure Google Merchant',
    },
  });

  assert.equal(res.statusCode, 200);
  const body = res.json() as {
    token: string;
    user: { email: string; provider: string };
    business: { name: string };
  };
  assert.ok(body.token.length > 20);
  assert.equal(body.user.provider, 'google');
  assert.equal(body.business.name, 'Secure Google Merchant');

  // Test empty payload rejection
  const badRes = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/google',
    payload: {},
  });
  assert.equal(badRes.statusCode, 400);
});


test('POST /api/v1/auth/phone/otp sends OTP and POST /api/v1/auth/phone/verify validates token', async () => {
  const phone = '9876543210';

  // 1. Request OTP
  const otpRes = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/phone/otp',
    payload: { phone },
  });
  assert.equal(otpRes.statusCode, 200);
  const otpBody = otpRes.json() as { success: boolean; sessionId?: string };
  assert.equal(otpBody.success, true);
  assert.ok(otpBody.sessionId);

  // 2. Reject incorrect OTP
  const badOtpRes = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/phone/verify',
    payload: {
      phone,
      otp: '999999',
    },
  });
  assert.equal(badOtpRes.statusCode, 401);

  // 3. Verify with valid test OTP
  const res = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/phone/verify',
    payload: {
      phone,
      otp: '1234',
      sessionId: otpBody.sessionId,
      name: 'Mobile Merchant',
    },
  });

  assert.equal(res.statusCode, 200);
  const body = res.json() as {
    token: string;
    user: { id: string; phone: string; provider: string };
    business: { id: string; name: string };
  };

  assert.ok(body.token.length > 20);
  assert.equal(body.user.phone, phone);
  assert.equal(body.user.provider, 'phone');
  assert.ok(body.business.id);
});

test('Tenant Cloud Backup Engine: Upload, List, Download, and Delete snapshots', async () => {
  // 1. Create a user and business for tenant testing
  const email = `backup.merchant.${Date.now()}@example.com`;
  const regRes = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/register',
    payload: {
      name: 'Backup Merchant',
      email,
      password: 'password123',
    },
  });
  const { token } = regRes.json() as { token: string };

  const bizRes = await app.inject({
    method: 'POST',
    url: '/api/v1/businesses',
    headers: { authorization: `Bearer ${token}` },
    payload: { name: 'Backup Test Store' },
  });
  const business = bizRes.json() as { id: string };
  await givePlan(business.id);
  const authHeaders = {
    authorization: `Bearer ${token}`,
    'x-business-id': business.id,
  };

  // 2. Upload an encrypted backup snapshot
  const mockDbContent = Buffer.from('SQLITE_CIPHER_ENCRYPTED_HEADER_TEST_BYTES_v2').toString('base64');
  const uploadRes = await app.inject({
    method: 'POST',
    url: '/api/v1/backup/upload',
    headers: authHeaders,
    payload: {
      base64Data: mockDbContent,
      filename: 'ledger_pilot_snap_001.enc',
      checksum: 'sha256-mock-12345',
      deviceName: 'OnePlus 11 5G (Main Billing Counter)',
      notes: 'Pre-EOD ledger snapshot',
    },
  });

  assert.equal(uploadRes.statusCode, 201);
  const uploadBody = uploadRes.json() as { ok: boolean; backup: { id: string; filename: string; sizeBytes: number } };
  assert.equal(uploadBody.ok, true);
  assert.equal(uploadBody.backup.filename, 'ledger_pilot_snap_001.enc');
  assert.ok(uploadBody.backup.sizeBytes > 0);

  // 3. List backups
  const listRes = await app.inject({
    method: 'GET',
    url: '/api/v1/backup/list',
    headers: authHeaders,
  });
  assert.equal(listRes.statusCode, 200);
  const listBody = listRes.json() as { ok: boolean; backups: Array<{ id: string; filename: string; deviceName: string }> };
  assert.equal(listBody.ok, true);
  assert.ok(listBody.backups.length >= 1);
  assert.equal(listBody.backups[0].filename, 'ledger_pilot_snap_001.enc');
  assert.equal(listBody.backups[0].deviceName, 'OnePlus 11 5G (Main Billing Counter)');

  // 4. Download backup
  const downloadRes = await app.inject({
    method: 'GET',
    url: `/api/v1/backup/download/${uploadBody.backup.id}`,
    headers: authHeaders,
  });
  assert.equal(downloadRes.statusCode, 200);
  const downloadBody = downloadRes.json() as { ok: boolean; backup: { base64Data: string } };
  assert.equal(downloadBody.ok, true);
  assert.equal(downloadBody.backup.base64Data, mockDbContent);

  // 5. Delete backup
  const deleteRes = await app.inject({
    method: 'DELETE',
    url: `/api/v1/backup/${uploadBody.backup.id}`,
    headers: authHeaders,
  });
  assert.equal(deleteRes.statusCode, 200);
  const deleteBody = deleteRes.json() as { ok: boolean; deleted: string };
  assert.equal(deleteBody.ok, true);
});

test('Batch Sync Push & Delta Pull: Process multiple entities and stock moves', async () => {
  const regRes = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/register',
    payload: {
      email: `batch-sync-${Date.now()}@example.com`,
      password: 'Password123!',
      name: 'Batch Sync Admin',
    },
  });
  const { token } = regRes.json() as { token: string };

  const bizRes = await app.inject({
    method: 'POST',
    url: '/api/v1/businesses',
    headers: { authorization: `Bearer ${token}` },
    payload: { name: 'Batch Store' },
  });
  const business = bizRes.json() as { id: string };
  await givePlan(business.id);
  const authHeaders = {
    authorization: `Bearer ${token}`,
    'x-business-id': business.id,
  };

  const prodId = `prod-${Date.now()}`;
  const batchRes = await app.inject({
    method: 'POST',
    url: '/api/v1/sync/push',
    headers: authHeaders,
    payload: {
      items: [
        {
          businessId: business.id,
          entity: 'product',
          entityId: prodId,
          op: 'upsert',
          payload: JSON.stringify({
            name: 'Maggi 2-Minute Noodles 70g',
            sku: 'MAG-70',
            sale_price: 1400,
            stock: 20,
          }),
        },
        {
          businessId: business.id,
          entity: 'customer',
          entityId: `cust-${Date.now()}`,
          op: 'upsert',
          payload: JSON.stringify({
            name: 'Batch Retailer',
            phone: '9888877777',
            city: 'Bengaluru',
          }),
        },
      ],
    },
  });

  assert.equal(batchRes.statusCode, 202);
  const batchBody = batchRes.json() as { accepted: boolean; count: number };
  assert.equal(batchBody.accepted, true);
  assert.equal(batchBody.count, 2);

  const pullRes = await app.inject({
    method: 'GET',
    url: `/api/v1/sync/pull?limit=50`,
    headers: authHeaders,
  });
  assert.equal(pullRes.statusCode, 200);
  const pullBody = pullRes.json() as { changes: any[]; serverTime: string };
  assert.ok(pullBody.changes.length >= 2);
  assert.ok(pullBody.changes.some((c: any) => c.entity === 'product'));
  assert.ok(pullBody.changes.some((c: any) => c.entity === 'customer'));
});

test('Sync Engine: Quotations, Orders, Challans, Returns, Purchases with items and Deletions', async () => {
  const email = `sync-ext-${Date.now()}@example.com`;
  const regRes = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/register',
    payload: { name: 'Ext Sync User', email, password: 'password123', businessName: 'Ext Sync Enterprise' },
  });
  assert.equal(regRes.statusCode, 201);
  const { token, business } = regRes.json() as any;
  assert.ok(business?.id, 'Registration should provision the initial business');
  await givePlan(business.id);
  const authHeaders = {
    authorization: `Bearer ${token}`,
    'x-business-id': business.id,
  };

  const ts = Date.now();
  const pushBatchRes = await app.inject({
    method: 'POST',
    url: '/api/v1/sync/push',
    headers: authHeaders,
    payload: {
      items: [
        {
          businessId: business.id,
          entity: 'quotation',
          entityId: `quote-${ts}`,
          op: 'upsert',
          payload: JSON.stringify({
            number: `QT-${ts}`,
            customerName: 'Quote Cust',
            total: 15000,
            items: [{ name: 'Quote Item A', quantity: 2, price: 7500 }],
          }),
        },
        {
          businessId: business.id,
          entity: 'sales_order',
          entityId: `so-${ts}`,
          op: 'upsert',
          payload: JSON.stringify({
            number: `SO-${ts}`,
            customerName: 'Order Cust',
            total: 25000,
            items: [{ name: 'Order Item A', quantity: 5, price: 5000 }],
          }),
        },
        {
          businessId: business.id,
          entity: 'purchase_order',
          entityId: `po-${ts}`,
          op: 'upsert',
          payload: JSON.stringify({
            number: `PO-${ts}`,
            supplierName: 'PO Vendor',
            total: 12000,
            items: [{ name: 'Raw Material', quantity: 10, price: 1200 }],
          }),
        },
        {
          businessId: business.id,
          entity: 'delivery_challan',
          entityId: `dc-${ts}`,
          op: 'upsert',
          payload: JSON.stringify({
            number: `DC-${ts}`,
            customerName: 'Challan Cust',
            items: [{ name: 'Shipped Item', quantity: 3 }],
          }),
        },
        {
          businessId: business.id,
          entity: 'return',
          entityId: `ret-${ts}`,
          op: 'upsert',
          payload: JSON.stringify({
            number: `CN-${ts}`,
            partyName: 'Return Cust',
            partyType: 'customer',
            total: 5000,
            items: [{ name: 'Returned Good', quantity: 1, price: 5000 }],
          }),
        },
        {
          businessId: business.id,
          entity: 'purchase',
          entityId: `pur-${ts}`,
          op: 'upsert',
          payload: JSON.stringify({
            number: `PUR-${ts}`,
            vendor: 'Supplier XYZ',
            amount: 45000,
            mode: 'Credit',
            items: [{ name: 'Stock Product A', quantity: 100, price: 450 }],
          }),
        },
      ],
    },
  });

  assert.equal(pushBatchRes.statusCode, 202);
  const pushBatchBody = pushBatchRes.json() as any;
  assert.equal(pushBatchBody.accepted, true);
  assert.equal(pushBatchBody.count, 6);

  // Pull and verify all 6 entities are retrieved
  const pullRes1 = await app.inject({
    method: 'GET',
    url: '/api/v1/sync/pull?limit=50',
    headers: authHeaders,
  });
  assert.equal(pullRes1.statusCode, 200);
  const pullBody1 = pullRes1.json() as any;
  const entities = pullBody1.changes.map((c: any) => c.entity);
  assert.ok(entities.includes('quotation'), 'Should include quotation');
  assert.ok(entities.includes('sales_order'), 'Should include sales_order');
  assert.ok(entities.includes('purchase_order'), 'Should include purchase_order');
  assert.ok(entities.includes('delivery_challan'), 'Should include delivery_challan');
  assert.ok(entities.includes('return'), 'Should include return');
  assert.ok(entities.includes('purchase'), 'Should include purchase');

  // Verify quotation items were materialized
  const quoteChange = pullBody1.changes.find((c: any) => c.entity === 'quotation');
  const quoteData = JSON.parse(quoteChange.payload);
  assert.ok(quoteData.items && quoteData.items.length > 0);
  assert.equal(quoteData.items[0].name, 'Quote Item A');

  // Verify purchase items were preserved in payload
  const purChange = pullBody1.changes.find((c: any) => c.entity === 'purchase');
  const purData = JSON.parse(purChange.payload);
  assert.ok(purData.items && purData.items.length > 0);
  assert.equal(purData.items[0].name, 'Stock Product A');

  // Now push a delete operation for the quotation
  const deletePushRes = await app.inject({
    method: 'POST',
    url: '/api/v1/sync/push',
    headers: authHeaders,
    payload: {
      businessId: business.id,
      entity: 'quotation',
      entityId: `quote-${ts}`,
      op: 'delete',
    },
  });
  assert.equal(deletePushRes.statusCode, 202);

  // Pull again and verify the delete op is reflected
  const pullRes2 = await app.inject({
    method: 'GET',
    url: '/api/v1/sync/pull?limit=50',
    headers: authHeaders,
  });
  assert.equal(pullRes2.statusCode, 200);
  const pullBody2 = pullRes2.json() as any;
  const deletedQuoteChange = pullBody2.changes.find(
    (c: any) => c.entity === 'quotation' && c.entityId === `quote-${ts}`
  );
  assert.ok(deletedQuoteChange, 'Deleted quotation must appear in pull changes');
  assert.equal(deletedQuoteChange.op, 'delete');
});

test('Sync Engine: accepts op: update, handles business and staff sync payloads without error', async () => {
  const email = `sync-biz-${Date.now()}@example.com`;
  const regRes = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/register',
    payload: { name: 'Biz Sync User', email, password: 'password123', businessName: 'Biz Sync Test' },
  });
  const { token } = regRes.json() as any;

  const bizRes = await app.inject({
    method: 'GET',
    url: '/api/v1/businesses',
    headers: { authorization: `Bearer ${token}` },
  });
  const businesses = bizRes.json() as any[];
  const business = businesses[0];
  await givePlan(business.id);
  const authHeaders = {
    authorization: `Bearer ${token}`,
    'x-business-id': business.id,
  };

  // Push batch with op: 'update' and entities: 'business' & 'staff'
  const pushBatchRes = await app.inject({
    method: 'POST',
    url: '/api/v1/sync/push',
    headers: authHeaders,
    payload: {
      items: [
        {
          businessId: business.id,
          entity: 'business',
          entityId: '1',
          op: 'update',
          payload: JSON.stringify({
            name: 'Updated Enterprise Name',
            phone: '9999888877',
            gstin: '33AAACI1607G2Z5',
          }),
        },
        {
          businessId: business.id,
          entity: 'staff',
          entityId: '1',
          op: 'create',
          payload: JSON.stringify({
            name: 'Staff Manager',
            role: 'manager',
          }),
        },
      ],
    },
  });

  assert.equal(pushBatchRes.statusCode, 202);
  const pushBody = pushBatchRes.json() as any;
  assert.equal(pushBody.accepted, true);
  assert.equal(pushBody.count, 2);
  assert.equal(pushBody.records[0].status, 'synced');
  assert.equal(pushBody.records[1].status, 'synced');

  // Verify business table was updated
  const getBizRes = await app.inject({
    method: 'GET',
    url: '/api/v1/businesses',
    headers: { authorization: `Bearer ${token}` },
  });
  const updatedBizList = getBizRes.json() as any[];
  assert.equal(updatedBizList[0].name, 'Updated Enterprise Name');
  assert.equal(updatedBizList[0].gstin, '33AAACI1607G2Z5');
});

test('Newly registered user strictly receives Free Tier subscription', async () => {
  const email = `new.freetier.${Date.now()}@example.com`;
  const regRes = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/register',
    payload: {
      name: 'Free Tier User',
      email,
      password: 'SecurePassword123!',
    },
  });
  assert.equal(regRes.statusCode, 201);
  const { token, business } = regRes.json() as any;

  // 1. Check GET /api/v1/businesses
  const bizRes = await app.inject({
    method: 'GET',
    url: '/api/v1/businesses',
    headers: { authorization: `Bearer ${token}` },
  });
  assert.equal(bizRes.statusCode, 200);
  const businesses = bizRes.json() as any[];
  assert.equal(businesses[0].subscriptionTier, 'free');
  assert.equal(businesses[0].subscriptionStatus, 'active');

  // 2. Check GET /api/v1/subscription/status/:businessId
  const subRes = await app.inject({
    method: 'GET',
    url: `/api/v1/subscription/status/${business.id}`,
    headers: { authorization: `Bearer ${token}` },
  });
  assert.equal(subRes.statusCode, 200);
  const subStatus = subRes.json() as any;
  assert.equal(subStatus.tier, 'free');
  assert.equal(subStatus.planName, 'Free Plan');
});

test('DELETE /api/v1/auth/account permanently wipes user and business data', async () => {
  const email = `account.delete.${Date.now()}@example.com`;
  const regRes = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/register',
    payload: {
      name: 'Deletion User',
      email,
      password: 'SecurePassword123!',
    },
  });
  assert.equal(regRes.statusCode, 201);
  const { token, business } = regRes.json() as any;

  // Add a customer to the business
  const custRes = await app.inject({
    method: 'POST',
    url: '/api/v1/customers',
    headers: { authorization: `Bearer ${token}` },
    payload: {
      businessId: business.id,
      name: 'Customer To Delete',
      phone: '9876543210',
    },
  });
  assert.equal(custRes.statusCode, 201);

  // Call DELETE /api/v1/auth/account (typed confirmation; the sign-in above is recent)
  const delRes = await app.inject({
    method: 'DELETE',
    url: '/api/v1/auth/account',
    headers: { authorization: `Bearer ${token}` },
    payload: { confirm: 'DELETE' },
  });
  assert.equal(delRes.statusCode, 200);
  const delBody = delRes.json() as any;
  assert.equal(delBody.success, true);

  // Attempt login with old credentials -> must fail with INVALID_CREDENTIALS
  const loginRes = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/login',
    payload: {
      email,
      password: 'SecurePassword123!',
    },
  });
  assert.equal(loginRes.statusCode, 401);
});

test('Multi-tenant isolation: User cannot access another tenant business data', async () => {
  // 1. Create User A
  const emailA = `tenant.a.${Date.now()}@example.com`;
  const regA = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/register',
    payload: { name: 'User A', email: emailA, password: 'password123' },
  });
  assert.equal(regA.statusCode, 201);
  const { token: tokenA, business: businessA } = regA.json() as any;

  // 2. Create User B
  const emailB = `tenant.b.${Date.now()}@example.com`;
  const regB = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/register',
    payload: { name: 'User B', email: emailB, password: 'password123' },
  });
  assert.equal(regB.statusCode, 201);
  const { token: tokenB } = regB.json() as any;

  // 3. User B tries to GET customers of Business A
  const getCustRes = await app.inject({
    method: 'GET',
    url: `/api/v1/customers?businessId=${businessA.id}`,
    headers: { authorization: `Bearer ${tokenB}` },
  });
  assert.equal(getCustRes.statusCode, 403);

  // 4. User B tries to POST customer into Business A
  const postCustRes = await app.inject({
    method: 'POST',
    url: '/api/v1/customers',
    headers: { authorization: `Bearer ${tokenB}` },
    payload: {
      businessId: businessA.id,
      name: 'Malicious Customer',
    },
  });
  assert.equal(postCustRes.statusCode, 403);

  // 5. User B tries to check subscription status of Business A
  const subStatusRes = await app.inject({
    method: 'GET',
    url: `/api/v1/subscription/status/${businessA.id}`,
    headers: { authorization: `Bearer ${tokenB}` },
  });
  assert.equal(subStatusRes.statusCode, 403);
});

test('Phase 3: Barcode creation gating - Free/Starter blocked, Silver/Gold allowed', async () => {
  const ts = Date.now();
  const regRes = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/register',
    payload: {
      name: 'Barcode Owner',
      email: `barcode-${ts}@test.com`,
      password: 'password123',
      businessName: 'Barcode Store',
    },
  });
  assert.equal(regRes.statusCode, 201);
  const { token, business } = regRes.json() as any;

  // 1. On Free tier, creating a product with barcodeEnabled=true or barcode returns 403
  const blockedRes = await app.inject({
    method: 'POST',
    url: '/api/v1/products',
    headers: { authorization: `Bearer ${token}`, 'x-business-id': business.id },
    payload: {
      businessId: business.id,
      name: 'Gated Barcode Item',
      barcode: '8901234567890',
      barcodeEnabled: true,
      salePrice: 100,
    },
  });
  assert.equal(blockedRes.statusCode, 403);
  const blockedBody = blockedRes.json() as any;
  assert.equal(blockedBody.code, 'TIER_UPGRADE_REQUIRED');

  // 2. On Free tier, creating a product without barcode succeeds
  const okRes = await app.inject({
    method: 'POST',
    url: '/api/v1/products',
    headers: { authorization: `Bearer ${token}`, 'x-business-id': business.id },
    payload: {
      businessId: business.id,
      name: 'Standard Item No Barcode',
      barcodeEnabled: false,
      salePrice: 50,
    },
  });
  assert.equal(okRes.statusCode, 201);

  // 3. Upgrade business to Silver
  await prisma.business.update({
    where: { id: business.id },
    data: {
      subscriptionTier: 'silver',
      subscriptionStatus: 'active',
      subscriptionExpiresAt: new Date(Date.now() + 365 * 24 * 60 * 60 * 1000),
    },
  });

  // 4. Now creating product with barcode succeeds on Silver
  const allowedRes = await app.inject({
    method: 'POST',
    url: '/api/v1/products',
    headers: { authorization: `Bearer ${token}`, 'x-business-id': business.id },
    payload: {
      businessId: business.id,
      name: 'Silver Barcode Item',
      barcode: '8901234567890',
      barcodeEnabled: true,
      salePrice: 150,
    },
  });
  assert.equal(allowedRes.statusCode, 201);
  const allowedBody = allowedRes.json() as any;
  assert.equal(allowedBody.barcodeEnabled, true);
  assert.equal(allowedBody.barcode, '8901234567890');
});






