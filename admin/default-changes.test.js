// node admin/default-changes.test.js
import assert from 'node:assert/strict';
import { defaultChanges } from './default-changes.js';

const base = { ranks: { prh: 1, lunar: 2 }, publishers: { 'dc:issues': 'lunar', 'dc:trades': null } };

assert.deepEqual(defaultChanges(base, base), []);
assert.deepEqual(defaultChanges({}, {}), []);

// Order first, then publishers by key, issues before trades; a missing key is null.
const target = {
  ranks: { prh: 2, lunar: 1 },
  publishers: { 'dc:issues': 'prh', 'dc:trades': 'prh', 'titan comics:issues': 'lunar' },
};
assert.deepEqual(defaultChanges(base, target), [
  { what: 'order', from: ['prh', 'lunar'], to: ['lunar', 'prh'] },
  { what: 'issues', publisher: 'dc', from: 'lunar', to: 'prh' },
  { what: 'trades', publisher: 'dc', from: null, to: 'prh' },
  { what: 'issues', publisher: 'titan comics', from: null, to: 'lunar' },
]);

// A removed choice is a change to null; a key missing on the target side counts as null.
assert.deepEqual(defaultChanges(base, { ranks: base.ranks, publishers: { 'dc:issues': null } }), [
  { what: 'issues', publisher: 'dc', from: 'lunar', to: null },
]);
assert.deepEqual(defaultChanges(base, { ranks: base.ranks, publishers: {} }), [
  { what: 'issues', publisher: 'dc', from: 'lunar', to: null },
]);

// Ties in rank fall back to the key.
assert.deepEqual(defaultChanges({ ranks: { b: 1, a: 1 } }, { ranks: { a: 2, b: 1 } }), [
  { what: 'order', from: ['a', 'b'], to: ['b', 'a'] },
]);
assert.deepEqual(defaultChanges({ ranks: { b: 1, a: 1 } }, { ranks: { a: 1, b: 1 } }), []);
