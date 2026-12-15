import test from 'node:test';
import assert from 'node:assert/strict';
import { app } from '../src/server.js';
import { givePlan } from './plan-helper.js';

const auth = (token: string) => ({ authorization: `Bearer ${token}` });

test('Reports, Home, reminders and the sales list are built on the server', async (t) => {
  const email = `reports-${Date.now()}@example.com`;
  const reg = await app.inject({
    method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': '10.42.0.7' },
    payload: { name: 'Report Shop', email, password: 'owner-password-1', businessName: 'Report Shop' },
  });
  assert.equal(reg.statusCode, 201, reg.body);
  const token = reg.json().token as string;
  const biz = (await app.inject({ method: 'GET', url: '/api/v1/businesses', headers: auth(token) })).json()[0];
  await givePlan(biz.id);
  const headers = { ...auth(token), 'x-business-id': biz.id };
  let seq = 0;
  const push = (entity: string, op: string, payload: Record<string, any>) => app.inject({
    method: 'POST', url: '/api/v1/sync/push', headers,
    payload: { items: [{ businessId: biz.id, entity, entityId: payload.uid, op, idempotencyKey: `r${++seq}`, payload: JSON.stringify(payload) }] },
  });
  const get = async (url: string) => { const res = await app.inject({ method: 'GET', url, headers }); assert.equal(res.statusCode, 200, `${url}: ${res.body}`); return res.json(); };

  assert.equal((await push('customer', 'create', { uid: 'c-1', name: 'Ravi Stores', phone: '9876543210' })).statusCode, 202);
  assert.equal((await push('product', 'create', { uid: 'p-1', name: 'Rice', stock: 100, sale_price: 5000 })).statusCode, 202);
  for (let i = 1; i <= 60; i++) {
    const total = 1000 * i;
    const res = await push('invoice', 'create', {
      uid: `i-${i}`, number: `INV-${String(i).padStart(4, '0')}`, customer_uid: 'c-1', customer_name: 'Ravi Stores',
      date: `2026-11-${String(1 + (i % 28)).padStart(2, '0')}`, due_date: i === 5 ? '2026-12-10' : undefined,
      total, taxable: total, amount_paid: i % 2 === 0 ? total : 0, status: i % 2 === 0 ? 'Paid' : 'Unpaid',
      items: [{ product_uid: 'p-1', name: 'Rice', quantity: 1, price: total }],
    });
    assert.equal(res.statusCode, 202, res.body);
  }

  await t.test('the sales list comes 50 at a time, newest first, with totals for every bill', async () => {
    const first = await get('/api/v1/lists/invoices?offset=0&limit=50');
    assert.equal(first.items.length, 50);
    assert.equal(first.total, 60);
    assert.equal(first.nextOffset, 50);
    assert.equal(first.summary.count, 60);
    assert.equal(first.summary.totalValue, (60 * 61 / 2) * 1000);
    assert.ok(first.items[0].date >= first.items[49].date, 'newest first');
    assert.ok(first.items.every((row: any) => Array.isArray(row.items) && row.items.length === 1), 'each bill carries its lines');
    const second = await get('/api/v1/lists/invoices?offset=50&limit=50');
    assert.equal(second.items.length, 10);
    assert.equal(second.nextOffset, null);
    const ids = new Set([...first.items, ...second.items].map((row: any) => row.id));
    assert.equal(ids.size, 60, 'no bill repeated or missing across pages');
  });

  await t.test('search and status filter run on the server', async () => {
    const found = await get('/api/v1/lists/invoices?q=INV-0007');
    assert.deepEqual(found.items.map((row: any) => row.number), ['INV-0007']);
    const unpaid = await get('/api/v1/lists/invoices?status=unpaid&limit=200');
    assert.equal(unpaid.total, 30);
    assert.ok(unpaid.items.every((row: any) => row.status.toLowerCase() === 'unpaid'));
    assert.equal((await app.inject({ method: 'GET', url: '/api/v1/lists/invoices?limit=5000', headers })).statusCode, 400);
  });

  await t.test('a later receipt shows on the bill, and the cache refreshes after the save', async () => {
    const before = await get('/api/v1/lists/invoices?q=INV-0001');
    assert.equal(before.items[0].status, 'Unpaid');
    assert.equal((await push('payment', 'create', { uid: 'pay-1', party_type: 'customer', party_uid: 'c-1', amount: 1000, date: '2026-11-20', mode: 'Cash', type: 'in',
      allocations: [{ invoice_uid: 'i-1', invoice_number: 'INV-0001', amount: 1000 }] })).statusCode, 202);
    const after = await get('/api/v1/lists/invoices?q=INV-0001');
    assert.equal(after.items[0].status, 'Paid');
  });

  await t.test('invoice numbers come without the bills', async () => {
    const { numbers } = await get('/api/v1/lists/invoice-numbers');
    assert.equal(numbers.length, 60);
    assert.deepEqual(Object.keys(numbers[0]).sort(), ['id', 'number']);
  });

  await t.test('Home figures', async () => {
    const home = await get('/api/v1/reports/dashboard');
    assert.equal(home.latestInvoices.length, 5);
    assert.equal(home.customers, 1);
    assert.equal(home.activeProducts, 1);
    assert.deepEqual(Object.keys(home.snapshots).sort(), ['month', 'today', 'week', 'year']);
    assert.equal(home.months.length, 6);
    // The phone app's Home figures: sales/purchases/expenses with change pills, to collect / to pay.
    assert.deepEqual(Object.keys(home.home).sort(), ['month', 'today', 'week', 'year']);
    assert.equal(typeof home.home.month.trends.sales.formatted, 'string');
    assert.equal(typeof home.home.year.profit, 'number');
    assert.equal(home.home.year.salesHistory.length, 12);
    assert.equal(typeof home.toCollect.total, 'number');
    assert.equal(typeof home.toPay.partyCount, 'number');
  });

  await t.test('a customer deleted on a phone leaves the lists, as on the phones', async () => {
    assert.equal((await push('customer', 'create', { uid: 'c-dup', name: 'Copy Stores', phone: '9000000001' })).statusCode, 202);
    assert.ok((await get('/api/v1/customers')).some((row: any) => row.name === 'Copy Stores'));
    assert.equal((await push('customer', 'delete', { uid: 'c-dup' })).statusCode, 202);
    const names = (await get('/api/v1/customers')).map((row: any) => row.name);
    assert.ok(!names.includes('Copy Stores'), 'deleted customer still listed');
    assert.ok(names.includes('Ravi Stores'));
    assert.equal((await get('/api/v1/reports/dashboard')).customers, 1);
  });

  await t.test('a purchase cancelled on a phone leaves the web\'s purchases, as on the phones', async () => {
    const range = 'from=2026-11-01&to=2026-11-30';
    const before = (await get(`/api/v1/reports/pl?${range}`)).purchases;
    assert.equal((await push('purchase', 'create', { uid: 'pur-x', category: 'Purchase', amount: 77700, date: '2026-11-15', description: 'Purchase PUR-9' })).statusCode, 202);
    assert.equal((await get(`/api/v1/reports/pl?${range}`)).purchases, before + 77700);
    assert.equal((await push('purchase', 'delete', { uid: 'pur-x', cancelled: true, category: 'Purchase', amount: 77700 })).statusCode, 202);
    assert.equal((await get(`/api/v1/reports/pl?${range}`)).purchases, before, 'cancelled purchase still counted');
  });

  await t.test('every report answers, and dated reports need a period', async () => {
    const range = 'from=2026-11-01&to=2026-11-30';
    for (const id of ['pl', 'cashflow', 'sales', 'billprofit', 'daybook', 'party', 'gstr1', 'gstr3b', 'gstr2b', 'hsn', 'tally']) await get(`/api/v1/reports/${id}?${range}`);
    for (const id of ['balance', 'stock', 'cashbank']) await get(`/api/v1/reports/${id}`);
    const cashBank = await get('/api/v1/reports/cashbank');
    assert.equal(cashBank.total, cashBank.cash + cashBank.bankTotal);
    assert.ok(Array.isArray(cashBank.accounts));
    const custom = await get('/api/v1/reports/dashboard?from=2026-11-01&to=2026-11-30');
    assert.equal(custom.custom.comparisonLabel, 'vs prev 30 d');
    assert.equal((await get('/api/v1/reports/dashboard')).custom, undefined);
    assert.equal((await app.inject({ method: 'GET', url: '/api/v1/reports/dashboard?from=2026-12-05&to=2026-12-01', headers })).statusCode, 400);
    const pl = await get(`/api/v1/reports/pl?${range}`);
    assert.equal(pl.grossSales, (60 * 61 / 2) * 1000);
    const party = await get(`/api/v1/reports/party?${range}&partyType=customer`);
    assert.equal(party.party.name, 'Ravi Stores');
    assert.equal((await app.inject({ method: 'GET', url: '/api/v1/reports/pl', headers })).statusCode, 400);
    assert.equal((await app.inject({ method: 'GET', url: '/api/v1/reports/nope?from=2026-11-01&to=2026-11-30', headers })).statusCode, 404);
  });

  await t.test('reminders list bills due soon', async () => {
    const reminders = await get('/api/v1/reports/reminders?today=2026-12-08&expiry=0');
    assert.equal(reminders.items.length, 1);
    assert.equal(reminders.items[0].invoice.number, 'INV-0005');
    assert.equal(reminders.items[0].customer.phone, '9876543210');
  });

  await t.test('settings log returns only settings records', async () => {
    await push('txn_app_lock', 'create', { uid: 'lock-1', pin_hash: 'abc' });
    const { changes } = await get('/api/v1/lists/settings-log');
    assert.deepEqual(changes.map((change: any) => change.entity), ['txn_app_lock']);
  });

  await t.test('the web forms get their bill maths from the server', async () => {
    const calc = async (body: Record<string, unknown>) => { const res = await app.inject({ method: 'POST', url: '/api/v1/calc', headers, payload: body }); assert.equal(res.statusCode, 200, res.body); return res.json(); };
    // 2 × ₹100 at 18% within the state: ₹200 + ₹18 CGST + ₹18 SGST.
    const invoice = await calc({ op: 'invoice', lines: [{ quantity: 2, price: 10000, gstRate: 18 }], businessState: 'Karnataka', customerState: 'Karnataka', amountPaid: 5000 });
    assert.equal(invoice.quote.taxable, 20000);
    assert.equal(invoice.quote.cgst, 1800);
    assert.equal(invoice.quote.sgst, 1800);
    assert.equal(invoice.quote.total, 23600);
    assert.equal(invoice.status, 'Partially paid');
    assert.equal(invoice.balance, 18600);
    assert.equal(invoice.sameState, true);
    const inter = await calc({ op: 'invoice', lines: [{ quantity: 1, price: 10000, gstRate: 18 }], businessState: 'Karnataka', customerState: 'Kerala' });
    assert.equal(inter.quote.igst, 1800);
    const doc = await calc({ op: 'document', kind: 'quotation', gst: true, businessState: 'Karnataka', partyState: 'Kerala', lines: [{ productUid: 'p-1', name: 'Rice', quantity: 3, price: 5000, gstRate: 5, discountPercent: 10 }] });
    assert.equal(doc.totals.taxable, 13500);
    assert.equal(doc.totals.igst, 675);
    assert.equal(doc.totals.total, 14175);
    assert.equal(doc.items[0].discount, 1500);
    const purchase = await calc({ op: 'purchase', lines: [{ quantity: 2, price: 5000, gstRate: 12 }], amountPaid: 10000 });
    assert.deepEqual(purchase.totals, { subtotal: 10000, tax: 1200, total: 11200 });
    assert.equal(purchase.balance, 1200);
    const split = await calc({ op: 'allocate', amount: 1500, bills: [{ id: 'a', outstanding: 1000 }, { id: 'b', outstanding: 1000 }] });
    assert.deepEqual(split, { allocations: [{ id: 'a', amount: 1000 }, { id: 'b', amount: 500 }], advance: 0 });
    assert.equal((await app.inject({ method: 'POST', url: '/api/v1/calc', headers, payload: { op: 'invoice', lines: [] } })).statusCode, 400);
    assert.equal((await app.inject({ method: 'POST', url: '/api/v1/calc', headers, payload: { op: 'invoice', lines: [{ quantity: -1, price: 100 }] } })).statusCode, 400);
  });

  await t.test('documents, purchases, payments, balances and party statements come from the server', async () => {
    await push('txn_quotation', 'upsert', { uid: 'q-1', number: 'EST-0007', customer_uid: 'c-1', customer_name: 'Ravi Stores', date: '2026-11-20', total: 11800, items: [{ product_uid: 'p-1', name: 'Rice', quantity: 2, price: 5000, gst_rate: 18, discount: 0, taxable: 10000, tax: 1800 }] });
    const docs = await get('/api/v1/lists/documents?kind=quotation');
    assert.deepEqual(docs.numbers, ['EST-0007']);
    assert.equal(docs.nextNumber, 'EST-0008');
    assert.equal(docs.counts.quotation, 1);
    assert.equal(docs.counts.sales_order, 0);
    assert.equal(docs.docs[0].draftLines[0].quantity, 2);
    assert.deepEqual(docs.docs[0].lineAmounts, [11800]);
    assert.equal(docs.docs[0].taxableValue, 10000);
    assert.equal((await get('/api/v1/lists/documents?kind=sales_order')).nextNumber, 'SO-0001');
    assert.equal((await app.inject({ method: 'GET', url: '/api/v1/lists/documents?kind=nope', headers })).statusCode, 400);

    const purchases = await get('/api/v1/lists/purchases');
    assert.ok(Array.isArray(purchases.bills));
    assert.match(purchases.nextNumber, /^PUR-\d{4}$/);
    assert.ok(Array.isArray((await get('/api/v1/lists/payments')).payments));

    const { balances } = await get('/api/v1/lists/invoice-balances');
    const inv5 = Object.values(balances as Record<string, any>).find((row: any) => row.outstanding === 5000);
    assert.ok(inv5, 'unpaid INV-0005 owes ₹50');

    const parties = await get('/api/v1/lists/parties?type=customer');
    const [[customerId, owed]] = Object.entries(parties.balances as Record<string, number>);
    assert.ok(owed > 0);
    const statement = await get(`/api/v1/lists/party-statement?type=customer&partyId=${encodeURIComponent(customerId)}`);
    assert.equal(statement.closing, owed);
    assert.equal(statement.lines.filter((line: any) => line.particulars === 'Sale').length, 60);
    assert.equal((await app.inject({ method: 'GET', url: '/api/v1/lists/party-statement?type=customer&partyId=nope', headers })).statusCode, 404);
  });

  await t.test('a receipt settling bills later is counted once, not twice', async () => {
    await push('customer', 'create', { uid: 'c-9', name: 'Kiran Traders', phone: '9876500009' });
    // ₹100 bill with ₹20 taken at billing, and a ₹40 bill left unpaid.
    await push('invoice', 'create', { uid: 'k-1', number: 'INV-0101', customer_uid: 'c-9', customer_name: 'Kiran Traders', date: '2026-11-15', total: 10000, taxable: 10000, amount_paid: 2000, status: 'Partially paid', items: [{ product_uid: 'p-1', name: 'Rice', quantity: 1, price: 10000 }] });
    await push('invoice', 'create', { uid: 'k-2', number: 'INV-0102', customer_uid: 'c-9', customer_name: 'Kiran Traders', date: '2026-11-16', total: 4000, taxable: 4000, amount_paid: 0, status: 'Unpaid', items: [{ product_uid: 'p-1', name: 'Rice', quantity: 1, price: 4000 }] });
    const receipt = (uid: string, amount: number, allocations: { uid: string; number: string; amount: number }[]) => push('payment', 'create', {
      uid, party_type: 'customer', party_uid: 'c-9', party_name: 'Kiran Traders', amount, mode: 'Cash', date: '2026-11-20', type: 'in', reference: 'receipt',
      invoice_uid: allocations.at(-1)!.uid, invoice_number: allocations.at(-1)!.number,
      allocations: allocations.map((part) => ({ invoice_uid: part.uid, invoice_number: part.number, amount: part.amount })),
    });
    // ₹30 later on the first bill, then ₹60 split: ₹50 clears the first bill, ₹10 goes on the second.
    assert.equal((await receipt('pay-k1', 3000, [{ uid: 'k-1', number: 'INV-0101', amount: 3000 }])).statusCode, 202);
    let balances = (await get('/api/v1/lists/invoice-balances')).balances as Record<string, any>;
    const k1 = Object.keys(balances).find((id) => id.endsWith('_k-1'))!;
    assert.deepEqual(balances[k1], { paid: 5000, outstanding: 5000, status: 'Partially paid' });
    assert.equal((await receipt('pay-k2', 6000, [{ uid: 'k-1', number: 'INV-0101', amount: 5000 }, { uid: 'k-2', number: 'INV-0102', amount: 1000 }])).statusCode, 202);
    balances = (await get('/api/v1/lists/invoice-balances')).balances as Record<string, any>;
    const k2 = Object.keys(balances).find((id) => id.endsWith('_k-2'))!;
    assert.deepEqual(balances[k1], { paid: 10000, outstanding: 0, status: 'Paid' });
    assert.deepEqual(balances[k2], { paid: 1000, outstanding: 3000, status: 'Partially paid' });

    // Money in for this customer: ₹20 with the bill + ₹30 + ₹60, nothing counted twice.
    const payments = (await get('/api/v1/lists/payments')).payments as any[];
    const mine = payments.filter((pay) => pay.partyName === 'Kiran Traders');
    assert.equal(mine.reduce((sum, pay) => sum + pay.amount, 0), 11000);
    assert.equal(mine.find((pay) => pay.reference === 'initial_sale')?.amount, 2000);

    // Party balance and statement agree with the bills: ₹30 still owed.
    const parties = (await get('/api/v1/lists/parties?type=customer')).balances as Record<string, number>;
    const kiran = Object.keys(parties).find((id) => id.endsWith('_c-9'))!;
    assert.equal(parties[kiran], 3000);
    const statement = await get(`/api/v1/lists/party-statement?type=customer&partyId=${encodeURIComponent(kiran)}`);
    assert.equal(statement.closing, 3000);
  });

  await t.test('another account cannot read this business', async () => {
    const other = await app.inject({
      method: 'POST', url: '/api/v1/auth/register', headers: { 'x-real-ip': '10.42.0.8' },
      payload: { name: 'Other', email: `other-${Date.now()}@example.com`, password: 'owner-password-1', businessName: 'Other' },
    });
    const otherHeaders = { ...auth(other.json().token), 'x-business-id': biz.id };
    for (const url of ['/api/v1/lists/invoices', '/api/v1/reports/dashboard', '/api/v1/reports/pl?from=2026-11-01&to=2026-11-30', '/api/v1/lists/settings-log', '/api/v1/lists/purchases', '/api/v1/lists/payments', '/api/v1/lists/documents?kind=quotation', '/api/v1/lists/invoice-balances', '/api/v1/lists/parties?type=customer']) {
      const res = await app.inject({ method: 'GET', url, headers: otherHeaders });
      assert.ok(res.statusCode === 403 || res.statusCode === 404, `${url} gave ${res.statusCode}`);
    }
  });
});
