import test from 'node:test';
import assert from 'node:assert/strict';
import {
  duplicateIrnOf, ewbByIrnBody, portalError, portalPaths, readEInvoiceData,
  readEWayBillData, readPortalReply, type EWayBillGenerateInput,
} from '../src/services/sandboxService.js';

// Reply shapes from developer.sandbox.co.in (GST compliance API, read 2026-12-08).
const IRN = 'a'.repeat(64);

test('Government portal replies are read the way sandbox.co.in sends them', async (t) => {
  await t.test('e-invoice generated: the IRN sits inside data.Data', () => {
    const reply = readPortalReply({
      code: 200, transaction_id: 'x',
      data: { Status: 1, Data: { AckNo: 112010000000001, AckDt: '2026-12-08 12:00:00', Irn: IRN, SignedInvoice: 'jwt', SignedQRCode: 'qr', Status: 'ACT', EwbNo: null }, ErrorDetails: null, InfoDtls: null },
    });
    assert.equal(reply.ok, true);
    const d = readEInvoiceData(reply.data);
    assert.equal(d.irn, IRN);
    assert.equal(d.ackNo, '112010000000001');
    assert.equal(d.signedQrCode, 'qr');
    assert.equal(d.ewbNo, null);
  });

  await t.test('a portal refusal arrives as HTTP 200 with Status 0 and is reported with its reason', () => {
    const reply = readPortalReply({ code: 200, data: { Status: 0, Data: null, ErrorDetails: [{ ErrorCode: '2172', ErrorMessage: 'Invalid HSN code' }] } });
    assert.equal(reply.ok, false);
    assert.equal(reply.error, 'Invalid HSN code (error 2172)');
  });

  await t.test('duplicate IRN (2150): the existing IRN is picked up instead of failing', () => {
    const reply = readPortalReply({ code: 200, data: { Status: 0, ErrorDetails: [{ ErrorCode: '2150', ErrorMessage: 'Duplicate IRN' }], InfoDtls: [{ InfCd: 'DUPIRN', Desc: { AckNo: 1120, AckDt: '2026-12-08 10:00:00', Irn: IRN } }] } });
    assert.deepEqual(duplicateIrnOf(reply), { irn: IRN, ackNo: '1120', ackDate: '2026-12-08 10:00:00' });
    const asText = readPortalReply({ data: { Status: 0, ErrorDetails: [{ ErrorCode: '2150', ErrorMessage: 'Duplicate IRN' }], InfoDtls: [{ InfCd: 'DUPIRN', Desc: JSON.stringify({ Irn: IRN }) }] } });
    assert.equal(duplicateIrnOf(asText)?.irn, IRN);
    const other = readPortalReply({ data: { Status: 0, ErrorDetails: [{ ErrorCode: '2172', ErrorMessage: 'x' }] } });
    assert.equal(duplicateIrnOf(other), null);
  });

  await t.test('e-way bill as consignor: the number sits inside data.data', () => {
    const reply = readPortalReply({ code: 200, data: { status: '1', data: { ewayBillNo: 201010077008, ewayBillDate: '01/05/2024 07:04:00 PM', validUpto: '06/05/2024 11:59:00 PM', alert: '' } } });
    assert.equal(reply.ok, true);
    assert.deepEqual(readEWayBillData(reply.data), { ewbNo: '201010077008', ewbDate: '01/05/2024 07:04:00 PM', validUntil: '06/05/2024 11:59:00 PM' });
  });

  await t.test('e-way bill refused: the portal error codes are shown', () => {
    const reply = readPortalReply({ code: 200, data: { status: '0', error: { errorCodes: '702,' }, info: null } });
    assert.equal(reply.ok, false);
    assert.equal(reply.error, 'The e-way bill portal refused it (error code 702)');
  });

  await t.test('e-way bill made from an IRN', () => {
    const reply = readPortalReply({ data: { Status: 1, Data: { EwbNo: 391001234567, EwbDt: '2026-12-08 17:23:00', EwbValidTill: '2026-12-09 23:59:00', Remarks: null } } });
    assert.deepEqual(readEWayBillData(reply.data), { ewbNo: '391001234567', ewbDate: '2026-12-08 17:23:00', validUntil: '2026-12-09 23:59:00' });
  });

  await t.test('a Sandbox-level error (wrong key, expired token) is reported', () => {
    const reply = readPortalReply({ code: 401, message: 'Invalid access token', timestamp: 1 });
    assert.equal(reply.ok, false);
    assert.equal(reply.error, 'Invalid access token');
    assert.equal(readPortalReply(null).ok, false);
  });

  await t.test('the addresses match the documentation', () => {
    assert.equal(portalPaths.cancelIrn(IRN), `/gst/compliance/e-invoice/tax-payer/invoice/${IRN}/cancel`);
    assert.equal(portalPaths.ewbByIrn(IRN), `/gst/compliance/e-invoice/tax-payer/invoice/${IRN}/e-way-bill`);
    assert.equal(portalPaths.cancelEwb('201010077008'), '/gst/compliance/e-way-bill/consignor/bill/201010077008/cancel');
    assert.equal(portalPaths.getEwb('201010077008'), '/gst/compliance/e-way-bill/tax-payer/bill/201010077008');
    assert.equal(portalPaths.generateEwb, '/gst/compliance/e-way-bill/consignor/bill');
    assert.equal(portalPaths.generateIrn, '/gst/compliance/e-invoice/tax-payer/invoice');
  });

  await t.test('e-way bill from IRN: body uses the portal field names and dd/mm/yyyy dates', () => {
    const input = { irn: IRN, transporterId: '29AABCT1332L1ZD', transporterName: 'Fast Movers', transDocNo: 'LR-55', transDocDate: '2026-12-08', vehicleType: 'R' } as EWayBillGenerateInput;
    assert.deepEqual(ewbByIrnBody(input, '1', 'KA01AB1234', 0), {
      Irn: IRN, Distance: 0, TransMode: '1', TransId: '29AABCT1332L1ZD', TransName: 'Fast Movers',
      TransDocNo: 'LR-55', TransDocDt: '08/12/2026', VehNo: 'KA01AB1234', VehType: 'R',
    });
    const rail = ewbByIrnBody({ irn: IRN, transDocNo: 'RR-1', transDocDate: '2026-12-07' } as EWayBillGenerateInput, '2', '', 300);
    assert.deepEqual(rail, { Irn: IRN, Distance: 300, TransMode: '2', TransDocNo: 'RR-1', TransDocDt: '07/12/2026' });
  });

  await t.test('a slow portal gives a plain message', () => {
    const e = new Error('aborted'); e.name = 'AbortError';
    assert.match(portalError(e, 'e-invoice').message, /took too long to answer the e-invoice/);
  });
});
