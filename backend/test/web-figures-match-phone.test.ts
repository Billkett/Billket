import test from 'node:test';
import assert from 'node:assert/strict';

import { costOfSales } from '../src/reportlib/reports.js';

// The web's Home profit must use the same cost as the phone: the cost at the time of sale.
test('profit uses the cost the phone recorded at sale time, not today\'s item cost', () => {
  const products = [{ id: 'p1', name: 'Rice', costAverage: 9000, purchasePrice: 9000 } as any];
  const sold = [{ id: 'i1', items: [{ productId: 'p1', name: 'Rice', quantity: 2, price: 12000, gstRate: 0, discount: 0, cost: 14000 }] } as any];
  assert.equal(costOfSales(sold, products), 14000, 'sale-time cost (2 x 70.00) wins over today\'s 90.00');
});

test('older bills without a recorded cost still use the item\'s cost', () => {
  const products = [{ id: 'p1', name: 'Rice', costAverage: 9000, purchasePrice: 9000 } as any];
  const sold = [{ id: 'i1', items: [{ productId: 'p1', name: 'Rice', quantity: 2, price: 12000, gstRate: 0, discount: 0 }] } as any];
  assert.equal(costOfSales(sold, products), 18000);
});
