import test from 'node:test';
import assert from 'node:assert/strict';
import { ewbDate, ewbItemList, ewbTransMode, ewbUqc } from '../src/services/sandboxService';

test('e-way bill request follows the portal format', async (t) => {
  await t.test('transport mode is sent as the portal code', () => {
    assert.deepEqual(['Road', 'rail', 'Air', 'Ship', '2', undefined, 'boat'].map(ewbTransMode), ['1', '2', '3', '4', '2', '1', '1']);
  });
  await t.test('dates are dd/mm/yyyy in India time', () => {
    assert.equal(ewbDate('2026-12-06'), '06/12/2026');
    assert.equal(ewbDate('2026-12-05T20:00:00.000Z'), '06/12/2026');
    assert.equal(ewbDate('06/12/2026'), '06/12/2026');
    assert.equal(ewbDate('2026-12-06T00:00:00.000Z'), '06/12/2026');
    assert.equal(ewbDate('2026-12-05T18:30:00.000Z'), '06/12/2026');
    assert.equal(ewbDate(''), undefined);
  });
  await t.test('units become GST unit codes', () => {
    assert.deepEqual(['pc', 'Kg', 'ream', 'BOX', null].map(ewbUqc), ['NOS', 'KGS', 'OTH', 'BOX', 'NOS']);
  });
  await t.test('items carry tax rates split by state', () => {
    const items = [{ productName: 'Mouse', hsn: '8471 60', quantity: 2, unit: 'pc', taxableAmount: 100000, gstRate: 18 }];
    assert.deepEqual(ewbItemList(items, false)[0], { productName: 'Mouse', productDesc: 'Mouse', hsnCode: 847160, quantity: 2, qtyUnit: 'NOS', cgstRate: 9, sgstRate: 9, igstRate: 0, cessRate: 0, taxableAmount: 1000 });
    assert.deepEqual(ewbItemList(items, true)[0].igstRate, 18);
  });
});
