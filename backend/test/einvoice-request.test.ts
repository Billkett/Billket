import test from 'node:test';
import assert from 'node:assert/strict';
import { buildEInvoiceInput, fillEWayBillInput, splitLineTax, stateCode, pin6 } from '../src/services/complianceRecords.js';

const business = { name: 'Billket Superstore', gstin: '29AAAAA0000A1Z5', address: '12, Residency Road', city: 'Bengaluru', pinCode: '560025', state: 'Karnataka' };
const customer = { name: 'Meera Enterprises', gstin: '29ABCDE1234F1Z5', billingAddress: '4, Church Street', shippingAddress: null, city: 'Bengaluru', pin: '560001', state: 'Karnataka' };
const invoice = { number: 'INV-0042', date: new Date('2026-12-07T20:30:00Z'), customerName: 'Meera Enterprises', taxable: 30000, tax: 5400, cgst: 2700, sgst: 2700, igst: 0, cess: 0, roundOff: 0, total: 35400 };
const items = [
  { name: 'Rice 5kg', hsn: '1006', productHsn: null, gstRate: 18, quantity: 1, price: 10001, discount: 0, taxable: 10001, tax: 1800, unit: 'pcs' },
  { name: 'Oil 1L', hsn: null, productHsn: '1512', gstRate: 18, quantity: 2, price: 9999, discount: 1, taxable: 19999, tax: 3600, unit: 'ltr' },
];

/** What app 1.0.21 sends: filler addresses, filler HSN and no per-item tax. */
const appPayload = {
  invoiceNumber: 'INV-0042', invoiceDate: '2026-12-08', sellerGstin: '29AAAAA0000A1Z5', sellerLegalName: 'Billket Superstore',
  sellerAddress: 'Commercial Premises', sellerCity: 'Commercial City', sellerPincode: '', sellerStateCode: '29',
  buyerGstin: '29ABCDE1234F1Z5', buyerLegalName: 'Meera Enterprises', buyerAddress: 'Premises', buyerCity: 'City', buyerPincode: '', buyerStateCode: '29',
  placeOfSupply: '29', taxableAmount: 30000, totalInvoiceValue: 35400,
  items: [{ productName: 'Rice 5kg', hsn: '84705000', quantity: 1, unitPrice: 10001, grossAmount: 10001, taxableAmount: 10001, gstRate: 18, totalItemValue: 11801 }],
};

test('e-invoice: built from the server records, never the app filler', () => {
  const { request, missing } = buildEInvoiceInput({ payload: appPayload, business, customer, invoice, items });
  assert.deepEqual(missing, []);
  assert.equal(request.sellerAddress, '12, Residency Road');
  assert.equal(request.sellerCity, 'Bengaluru');
  assert.equal(request.sellerPincode, '560025');
  assert.equal(request.buyerAddress, '4, Church Street');
  assert.equal(request.buyerPincode, '560001');
  assert.deepEqual(request.items.map(item => item.hsn), ['1006', '1512']); // never 84705000
  assert.equal(request.invoiceDate, '2026-12-08'); // 20:30 UTC is already 8 Dec in India
});

test('e-invoice: every line carries its tax and the lines add up to the bill', () => {
  const { request } = buildEInvoiceInput({ payload: appPayload, business, customer, invoice, items });
  const sum = (key: 'cgstAmount' | 'sgstAmount' | 'igstAmount' | 'taxableAmount') => request.items.reduce((total, item) => total + (item[key] ?? 0), 0);
  assert.equal(sum('cgstAmount'), 2700);
  assert.equal(sum('sgstAmount'), 2700);
  assert.equal(sum('igstAmount'), 0);
  assert.equal(sum('taxableAmount'), request.taxableAmount);
  for (const item of request.items) assert.equal(item.totalItemValue, item.taxableAmount + (item.cgstAmount ?? 0) + (item.sgstAmount ?? 0) + (item.igstAmount ?? 0));
  assert.equal(request.taxableAmount + request.cgstAmount! + request.sgstAmount! + (request.roundOff ?? 0) + (request.otherCharges ?? 0) - (request.invoiceDiscount ?? 0), request.totalInvoiceValue);
});

test('e-invoice: inter-state bill puts the whole tax in IGST', () => {
  const other = { ...customer, gstin: '27AAPFU0939F1ZV', state: 'Maharashtra', pin: '400007', city: 'Mumbai' };
  const bill = { ...invoice, cgst: 0, sgst: 0, igst: 5400 };
  const { request } = buildEInvoiceInput({ payload: { ...appPayload, placeOfSupply: '' }, business, customer: other, invoice: bill, items });
  assert.equal(request.placeOfSupply, '27');
  assert.equal(request.items.reduce((total, item) => total + (item.igstAmount ?? 0), 0), 5400);
  assert.ok(request.items.every(item => item.cgstAmount === 0 && item.sgstAmount === 0));
});

test('e-invoice: missing details are listed, not guessed', () => {
  const bare = { name: 'Shop', gstin: '29AAAAA0000A1Z5', address: null, city: null, pinCode: null, state: null };
  const { missing } = buildEInvoiceInput({ payload: appPayload, business: bare, customer: { ...customer, pin: null, billingAddress: null }, invoice, items: [{ ...items[0], hsn: null, productHsn: null }] });
  assert.ok(missing.includes("your business's address"));
  assert.ok(missing.includes("your business's city"));
  assert.ok(missing.includes("your business's PIN code"));
  assert.ok(missing.includes("the customer's address"));
  assert.ok(missing.includes("the customer's PIN code"));
  assert.ok(missing.some(item => item.includes('HSN/SAC code for "Rice 5kg"')));
});

test('e-invoice: filler HSN from the app is refused when the server has none', () => {
  const { missing } = buildEInvoiceInput({ payload: appPayload, business, customer, invoice, items: [] });
  assert.ok(missing.some(item => item.includes('HSN')), 'app default 84705000 must not reach the portal');
});

test('e-invoice: an unregistered buyer cannot get one', () => {
  const { missing } = buildEInvoiceInput({ payload: { ...appPayload, buyerGstin: 'URP' }, business, customer: { ...customer, gstin: null }, invoice, items });
  assert.ok(missing.some(item => item.includes("customer's GSTIN")));
});

test('e-invoice: bill-level freight is sent as other charges so the total adds up', () => {
  const { request } = buildEInvoiceInput({ payload: appPayload, business, customer, invoice: { ...invoice, total: 35900 }, items });
  assert.equal(request.otherCharges, 500);
  assert.equal(request.invoiceDiscount, 0);
});

test('line tax split nudges only rounding so lines equal the bill', () => {
  const lines = splitLineTax([{ ...items[0], tax: 101 }, { ...items[1], tax: 101 }], { cgst: 101, sgst: 101, igst: 0 }, false);
  assert.equal(lines.reduce((total, line) => total + line.cgst, 0), 101);
  assert.equal(lines.reduce((total, line) => total + line.sgst, 0), 101);
});

test('state codes and PIN codes', () => {
  assert.equal(stateCode('Karnataka'), '29');
  assert.equal(stateCode('29AAAAA0000A1Z5'), '29');
  assert.equal(stateCode('', 'nowhere', '27'), '27');
  assert.equal(pin6('560 001'), '560001');
  assert.equal(pin6('060001'), '');
  assert.equal(pin6('City'), '');
});

test('e-way bill: addresses and goods from records, transport from the request', () => {
  const payload = {
    invoiceNumber: 'INV-0042', invoiceDate: '2026-12-08', fromGstin: '29AAAAA0000A1Z5', fromTradeName: 'Shop', fromAddress: 'Commercial Premises', fromCity: 'Commercial City', fromPincode: '', fromStateCode: '29',
    toGstin: 'URP', toTradeName: 'Buyer', toAddress: 'Premises', toCity: 'City', toPincode: '562123', toStateCode: '29',
    totalValue: 1, totInvValue: 1, distanceKm: 0, transportMode: 'Road', vehicleNo: 'KA01AB1234',
  };
  const { request, missing } = fillEWayBillInput({ payload, business, customer, invoice, items });
  assert.deepEqual(missing, []);
  assert.equal(request.fromAddress, '12, Residency Road');
  assert.equal(request.fromPincode, '560025');
  assert.equal(request.toGstin, '29ABCDE1234F1Z5');
  assert.equal(request.toCity, 'Bengaluru');
  assert.equal(request.toPincode, '562123'); // ship-to PIN from the bill wins over the customer's
  assert.equal(request.totInvValue, 35400);
  assert.equal(request.vehicleNo, 'KA01AB1234');
  assert.deepEqual(request.items!.map(item => item.hsn), ['1006', '1512']);
});

test('e-way bill: missing PIN and HSN are listed', () => {
  const payload = { invoiceNumber: 'X', invoiceDate: '2026-12-08', fromGstin: '', fromTradeName: '', fromAddress: '', fromCity: '', fromPincode: '', fromStateCode: '', toGstin: '', toTradeName: '', toAddress: '', toCity: '', toPincode: '', toStateCode: '', totalValue: 0, totInvValue: 0, distanceKm: 0 };
  const { missing } = fillEWayBillInput({ payload, business: { ...business, pinCode: null }, customer: { ...customer, pin: null }, invoice, items: [{ ...items[0], hsn: null }] });
  assert.ok(missing.includes("your business's PIN code"));
  assert.ok(missing.includes('the delivery PIN code'));
  assert.ok(missing.some(item => item.includes('HSN code for "Rice 5kg"')));
});
