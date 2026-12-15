// node admin/default-changes.test.js
import assert from 'node:assert/strict';
import { changeText } from './distributors.js';
import { activeRanks, changeAudit, defaultChanges, noteText, reachState, reachRow, reachTotal, withPublisher } from './default-changes.js';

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

// noteText
const dists = [{ key: 'prh', name: 'PRH' }, { key: 'lunar', name: 'Lunar' }, { key: 'ss', name: 'Simon & Schuster' }];
const publishers = [{ key: 'dc', name: 'DC' }];
const ctx = (order) => ({ dists, publishers, effective: { order } });
assert.equal(
  noteText({ what: 'trades', publisher: 'dc', from: null, to: 'prh' }, ctx([])),
  'Pullwise changed the default for DC trades to PRH; your DC trades now go to PRH.');
assert.equal(
  noteText({ what: 'issues', publisher: 'dc', from: 'lunar', to: null }, ctx([])),
  'Pullwise removed the default for DC issues; your DC issues now go to the first distributor in your list that carries them.');
assert.equal(
  noteText({ what: 'trades', publisher: 'dc', from: 'prh', to: null }, ctx([])),
  'Pullwise removed the default for DC trades; your DC trades now go where your DC issues go.');
const order = { what: 'order', from: ['lunar', 'prh'], to: ['prh', 'lunar'] };
assert.equal(noteText(order, ctx(['prh', 'lunar'])), 'Pullwise changed the default order: PRH now comes before Lunar.');
assert.equal(noteText(order, ctx(['prh', 'lunar', 'ss'])),
  'Pullwise changed the default order: yours is now PRH, Lunar, Simon & Schuster.');
// Names fall back to the keys.
assert.equal(
  noteText({ what: 'issues', publisher: 'titan comics', from: null, to: 'zzz' }, ctx([])),
  'Pullwise changed the default for titan comics issues to zzz; your titan comics issues now go to zzz.');
assert.equal(noteText(order, ctx(['qq', 'prh'])), 'Pullwise changed the default order: qq now comes before PRH.');

// reachState
const draft = { version: 3 };
const at = '2026-12-15T10:00:00Z';
const min = (n) => new Date(Date.parse(at) + n * 60000);
assert.equal(reachState({ draft, reach: null, now: min(1) }), 'none');
const waiting = { version: null, at: null, started_at: at, shops: null };
assert.equal(reachState({ draft, reach: waiting, now: min(9.98) }), 'running');
assert.equal(reachState({ draft, reach: waiting, now: min(10.02) }), 'failed');
const done = { version: 3, at: min(2).toISOString(), started_at: at, shops: [] };
assert.equal(reachState({ draft, reach: done, now: min(30) }), 'ready');
assert.equal(reachState({ draft, reach: done, now: min(63) }), 'old');
// A reach for an older version is not ready.
assert.equal(reachState({ draft, reach: { ...done, version: 2 }, now: min(5) }), 'running');
assert.equal(reachState({ draft, reach: { ...done, version: 2 }, now: min(15) }), 'failed');
// A newer check started after the last reach is running again.
assert.equal(reachState({ draft, reach: { ...done, started_at: min(20).toISOString() }, now: min(25) }), 'running');

// reachRow
const shop = { id: 's', name: 'Shop', ok: true, rule_on: true, reached: ['order'], titles: 4, customers: 2, copies: 7 };
assert.deepEqual(reachRow(shop), { name: 'Shop', rule: 'On', follows: 'Yes', titles: 4, customers: 2, copies: 7 });
assert.equal(reachRow({ ...shop, reached: [] }).follows, 'No');
assert.deepEqual(reachRow({ ...shop, rule_on: false }), {
  name: 'Shop', rule: 'Off', follows: 'Rule off: nothing moves now; follows the new default when switched on.',
  titles: '', customers: '', copies: '' });
assert.equal(reachRow({ ...shop, ok: false, error: 'timeout' }).follows, "Couldn't check");

// activeRanks: the places in use are handed out again in the new order, so a closed distributor's place isn't disturbed.
assert.deepEqual(activeRanks(['prh', 'lunar'], { prh: 1, closed: 2, lunar: 3 }), { prh: 1, lunar: 3 });
assert.deepEqual(activeRanks(['lunar', 'prh'], { prh: 1, closed: 2, lunar: 3 }), { lunar: 1, prh: 3 });
// One without a place, or two sharing one, can't be saved as they are: numbered from 1.
assert.deepEqual(activeRanks(['prh', 'lunar'], { prh: 4, lunar: null }), { prh: 1, lunar: 2 });
assert.deepEqual(activeRanks(['prh', 'lunar'], { prh: 2, lunar: 2 }), { prh: 1, lunar: 2 });

// withPublisher: sets the formats named, leaves the rest, and changes nothing it was given.
const pubs = { 'dc:issues': 'lunar', 'dc:trades': null };
assert.deepEqual(withPublisher(pubs, 'dc', { trades: 'prh' }), { 'dc:issues': 'lunar', 'dc:trades': 'prh' });
assert.deepEqual(withPublisher(pubs, 'dc', { issues: null, trades: null }), { 'dc:issues': null, 'dc:trades': null });
assert.deepEqual(pubs, { 'dc:issues': 'lunar', 'dc:trades': null });

// changeAudit: a waiting change reads as the history will read once it is applied.
const names = [{ key: 'prh', name: 'PRH' }, { key: 'lunar', name: 'Lunar' }];
const says = (c) => changeText(changeAudit(c, [{ key: 'dc', name: 'DC' }]), names);
assert.deepEqual(says({ what: 'order', from: ['prh', 'lunar'], to: ['lunar', 'prh'] }), ['Order: PRH, Lunar → Lunar, PRH']);
assert.deepEqual(says({ what: 'issues', publisher: 'dc', from: 'lunar', to: null }), ['DC issues: Lunar → First in the list']);
assert.deepEqual(says({ what: 'trades', publisher: 'dc', from: null, to: 'prh' }), ['DC trades: Same as issues → PRH']);
assert.deepEqual(says({ what: 'issues', publisher: 'gone', from: null, to: 'prh' }), ['gone issues: First in the list → PRH']);

// reachTotal: adds up the shops where something moves; one with the rule off, or not checked, adds nothing.
assert.equal(
  reachTotal([shop, { ...shop, titles: 1, customers: 0, copies: 0 }, { ...shop, rule_on: false, titles: 50 }, { name: 'Gone', ok: false }]),
  "Total: 5 titles move, 2 customers, 7 copies. 2 of 4 shops follow this. 1 shop couldn't be checked.",
);
assert.equal(reachTotal([{ ...shop, titles: 1, customers: 1, copies: 1 }]), 'Total: 1 title moves, 1 customer, 1 copy. 1 of 1 shop follows this.');
