import assert from 'node:assert/strict';
import { orderingFields, changedRow, saveTitle } from './title-save.js';

const item = { id: 7, distributor: 'lunar', sku: '0127DC001', retail_price: 3.5, price: 3.5, foc_date: '2027-01-04', release_date: '2027-01-27', title: 'Batman' };
const form = (over = {}) => {
  const values = { sku: '0127DC001', retail_price: '3.50', foc_date: '2027-01-04', release_date: '2027-01-27', ...over };
  return { title: 'Batman!', hidden: false, ...orderingFields((k) => values[k]) };
};

// Fields staff didn't touch are left out; the rest of the form is always sent.
assert.deepEqual(changedRow(form(), item), { title: 'Batman!', hidden: false });
for (const [field, typed, sent] of [
  ['sku', ' 0127DC002 ', '0127DC002'], ['sku', '', null],
  ['retail_price', '4.99', 4.99], ['retail_price', '', null], ['retail_price', '0', 0],
  ['foc_date', '2027-01-11', '2027-01-11'], ['foc_date', '', null],
  ['release_date', '2027-02-03', '2027-02-03'], ['release_date', '', null],
]) assert.deepEqual(changedRow(form({ [field]: typed }), item), { title: 'Batman!', hidden: false, [field]: sent }, `${field} = "${typed}"`);

// Empty stays empty, a price of 0 isn't "no price", and spaces around a code aren't a change.
const blank = { id: 8, distributor: null, sku: null, retail_price: null, price: null, foc_date: null, release_date: null };
assert.deepEqual(changedRow(form({ sku: '', retail_price: '', foc_date: '', release_date: '' }), blank), { title: 'Batman!', hidden: false });
assert.deepEqual(changedRow(form(), blank), form(), 'filling blank fields in (as Fill In from PRH does) counts as changing them');
assert.equal('retail_price' in changedRow(form({ retail_price: '0.00' }), { ...item, retail_price: 0 }), false);
assert.equal(changedRow(form({ retail_price: '' }), { ...item, retail_price: 0 }).retail_price, null);
assert.equal('sku' in changedRow(form({ sku: ' 0127DC001 ' }), item), false);
// With a shop price and no retail price, the form shows the shop price as retail. Clearing only the shop price sends that
// retail price, so the title still has one.
assert.deepEqual(changedRow({ ...form({ retail_price: '5' }), shop_price: null }, { ...item, retail_price: null, shop_price: 5, price: 5 }),
  { title: 'Batman!', hidden: false, shop_price: null, retail_price: 5 });

/** Records each call as [table, action, filters, patch]. `stored` is the title as the database has it now (null: deleted). */
function fakeClient({ stored = item, fail = {} } = {}) {
  const calls = [];
  const start = (table, action, patch) => {
    const filters = [];
    let asked = action === 'select';
    calls.push([table, action, filters, patch]);
    const q = {
      eq: (k, v) => (filters.push(['eq', k, v]), q),
      is: (k, v) => (filters.push(['is', k, v]), q),
      select: () => ((asked = true), q),
      then: (ok) => {
        if (fail[action]) return ok({ data: null, error: { message: fail[action] } });
        const hit = stored && filters.every(([, k, v]) => stored[k] === v);
        return ok({ data: action === 'select' || asked ? (hit ? [{ id: stored.id }] : []) : null, error: null });
      },
    };
    return q;
  };
  return { calls, from: (table) => ({ select: () => start(table, 'select'), update: (p) => start(table, 'update', p), insert: (p) => start(table, 'insert', p), delete: () => start(table, 'delete') }) };
}
const actions = (sb) => sb.calls.map(([table, action]) => `${table} ${action}`);

// The code untouched: one update without it, and nothing read or deleted.
let sb = fakeClient();
assert.deepEqual(await saveTitle(sb, form({ foc_date: '2027-01-11' }), item), { saved: true });
assert.deepEqual(sb.calls, [['items', 'update', [['eq', 'id', 7]], { title: 'Batman!', hidden: false, foc_date: '2027-01-11' }]]);

// A corrected or cleared code: the old one's listing goes, only when nothing but the typed code vouches for it.
for (const [typed, sent] of [['0127DC002', '0127DC002'], ['', null]]) {
  sb = fakeClient();
  assert.deepEqual(await saveTitle(sb, form({ sku: typed }), item), { saved: true });
  assert.deepEqual(actions(sb), ['items update', 'item_listings delete']);
  assert.deepEqual(sb.calls[0][2], [['eq', 'id', 7], ['eq', 'distributor', 'lunar'], ['eq', 'sku', '0127DC001']], 'checked in the same request');
  assert.equal(sb.calls[0][3].sku, sent);
  assert.deepEqual(sb.calls[1][2], [
    ['eq', 'item_id', 7], ['eq', 'distributor', 'lunar'], ['eq', 'stock_code', '0127DC001'],
    ['eq', 'from_catalog', false], ['is', 'last_seen_on', null], ['is', 'full_title', null],
  ]);
}

// The rule moved the title while it was open: the update finds no row, so nothing is written or deleted.
for (const stored of [{ id: 7, distributor: 'prh', sku: '0127DC001' }, { id: 7, distributor: 'lunar', sku: '9781799500000' }, { id: 7, distributor: 'lunar', sku: null }]) {
  sb = fakeClient({ stored });
  assert.deepEqual(await saveTitle(sb, form({ sku: '0127DC002' }), item), { saved: false });
  assert.deepEqual(actions(sb), ['items update', 'items select']);
}

// Deleted while it was open: that is what it says.
sb = fakeClient({ stored: null });
await assert.rejects(() => saveTitle(sb, form({ sku: '0127DC002' }), item), /^Error: That title was deleted while it was open\.$/);
assert.equal(actions(sb).includes('item_listings delete'), false);

// A title without a code had no listing to remove.
sb = fakeClient({ stored: blank });
assert.deepEqual(await saveTitle(sb, form(), blank), { saved: true });
assert.deepEqual(actions(sb), ['items update']);
assert.deepEqual(sb.calls[0][2], [['eq', 'id', 8], ['is', 'distributor', null], ['is', 'sku', null]]);
// Given a code meanwhile.
sb = fakeClient({ stored: { ...blank, distributor: 'lunar', sku: 'X' } });
assert.deepEqual(await saveTitle(sb, form(), blank), { saved: false });

// A new title is inserted whole.
sb = fakeClient();
assert.deepEqual(await saveTitle(sb, { ...form(), distributor: 'other' }, { status: 'pre_order', distributor: 'other' }), { saved: true });
assert.deepEqual(sb.calls, [['items', 'insert', [], { ...form(), distributor: 'other' }]]);

// A failed delete doesn't undo the save; a failed update is a failed save, and deletes nothing.
sb = fakeClient({ fail: { delete: 'boom' } });
const left = await saveTitle(sb, form({ sku: '0127DC002' }), item);
assert.equal(left.saved, true);
assert.equal(left.deleteError.raw, 'boom');
sb = fakeClient({ fail: { update: 'boom' } });
await assert.rejects(() => saveTitle(sb, form({ sku: '0127DC002' }), item));
assert.deepEqual(actions(sb), ['items update']);

console.log('title save tests passed');
