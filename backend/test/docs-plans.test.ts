import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { SUBSCRIPTION_PLANS } from '../src/services/subscriptionService.js';

// Billket Docs shows a plan table built from web/src/docs/data/plans.json. This keeps it
// identical to what the server actually allows, so the documentation cannot drift.
const docs = JSON.parse(fs.readFileSync(path.resolve(import.meta.dirname, '../../web/src/docs/data/plans.json'), 'utf8'));

const LEVELS: Record<string, string> = { basic: 'Basic', advanced: 'Advanced', none: '—' };
function expected(raw: unknown): unknown {
  if (typeof raw === 'boolean' || typeof raw === 'number') return raw;
  if (raw === 'none') return false;
  if (raw === 'daily' || raw === 'automatic') return true; // cloud backup files are available
  return LEVELS[String(raw)] ?? raw;
}

test('Docs plan table matches the server plans exactly', () => {
  const tiers = docs.tiers.map((t: any) => t.tier);
  for (const t of docs.tiers) {
    const plan = (SUBSCRIPTION_PLANS as any)[t.tier];
    assert.ok(plan, `unknown tier ${t.tier}`);
    assert.equal(t.price, plan.priceInInr, `${t.tier} price`);
  }
  for (const group of docs.groups) for (const row of group.rows) {
    const [kind, key] = String(row.source).split('.');
    tiers.forEach((tier: string, k: number) => {
      const raw = (SUBSCRIPTION_PLANS as any)[tier][kind][key];
      assert.notEqual(raw, undefined, `${row.source} missing on ${tier}`);
      let want = expected(raw);
      if (key === 'profitLoss') want = raw === 'none' ? '—' : raw === 'advanced' ? 'Full' : 'Basic';
      if (key === 'userPermissions') want = raw === 'none' ? '—' : LEVELS[raw];
      assert.deepEqual(row.values[k], want, `${row.label} on ${tier}`);
    });
  }
});

test('Docs never list features that are not sold', () => {
  const labels = docs.groups.flatMap((g: any) => g.rows.map((r: any) => r.label)).join(' ');
  assert.doesNotMatch(labels, /loyalty|reward|windows|desktop|offline/i);
});
