/**
 * The few `expect` matchers the money tests use, on Node's own test runner. These tests came from the
 * web repo (vitest) when the calculations moved to the server, and keep their original wording.
 */
import assert from 'node:assert/strict';
export { describe, it } from 'node:test';

function matches(actual: unknown, expected: unknown, path: string): void {
  if (expected !== null && typeof expected === 'object' && !(expected instanceof Date)) {
    assert.ok(actual !== null && typeof actual === 'object', `${path || 'value'} should be an object`);
    if (Array.isArray(expected)) {
      assert.ok(Array.isArray(actual), `${path} should be an array`);
      assert.equal((actual as unknown[]).length, expected.length, `${path} length`);
      expected.forEach((item, index) => matches((actual as unknown[])[index], item, `${path}[${index}]`));
      return;
    }
    for (const [key, value] of Object.entries(expected)) matches((actual as Record<string, unknown>)[key], value, path ? `${path}.${key}` : key);
    return;
  }
  assert.deepStrictEqual(actual, expected, path);
}

const has = (actual: unknown, item: unknown) => typeof actual === 'string' ? actual.includes(String(item)) : Array.isArray(actual) && actual.some((value) => { try { assert.deepStrictEqual(value, item); return true; } catch { return false; } });

export function expect(actual: unknown) {
  return {
    toBe: (expected: unknown) => assert.ok(Object.is(actual, expected), `expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}`),
    toEqual: (expected: unknown) => assert.deepStrictEqual(JSON.parse(JSON.stringify(actual ?? null)), JSON.parse(JSON.stringify(expected ?? null))),
    toMatchObject: (expected: unknown) => matches(actual, expected, ''),
    toContain: (item: unknown) => assert.ok(has(actual, item), `expected to contain ${JSON.stringify(item)}`),
    toBeNull: () => assert.equal(actual, null),
    toHaveLength: (length: number) => assert.equal((actual as { length: number }).length, length),
    not: { toContain: (item: unknown) => assert.ok(!has(actual, item), `expected not to contain ${JSON.stringify(item)}`) },
  };
}
