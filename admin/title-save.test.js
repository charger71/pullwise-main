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
// The form shows the price when there's no retail price.
assert.equal('retail_price' in changedRow(form({ retail_price: '5' }), { ...item, retail_price: null, price: 5 }), false);

/** Records each call as [table, action, filters, patch]. `stored` is the title as the database has it now. */
function fakeClient({ stored = item, fail = {} } = {}) {
  const calls = [];
  const start = (table, action, patch) => {
    const filters = [];
    calls.push([table, action, filters, patch]);
    const q = {
      eq: (k, v) => (filters.push(['eq', k, v]), q),
      is: (k, v) => (filters.push(['is', k, v]), q),
      single: () => q,
      then: (ok) => ok(fail[action] ? { data: null, error: { message: fail[action] } } : { data: action === 'select' ? stored : null, error: null }),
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
  assert.deepEqual(actions(sb), ['items select', 'items update', 'item_listings delete']);
  assert.equal(sb.calls[1][3].sku, sent);
  assert.deepEqual(sb.calls[2][2], [
    ['eq', 'item_id', 7], ['eq', 'distributor', 'lunar'], ['eq', 'stock_code', '0127DC001'],
    ['eq', 'from_catalog', false], ['is', 'last_seen_on', null], ['is', 'full_title', null],
  ]);
}

// The rule moved the title while it was open: nothing is written.
for (const stored of [{ distributor: 'prh', sku: '0127DC001' }, { distributor: 'lunar', sku: '9781799500000' }]) {
  sb = fakeClient({ stored });
  assert.deepEqual(await saveTitle(sb, form({ sku: '0127DC002' }), item), { saved: false });
  assert.deepEqual(actions(sb), ['items select']);
}

// A title without a code had no listing to remove.
sb = fakeClient({ stored: { distributor: null, sku: null } });
assert.deepEqual(await saveTitle(sb, form(), blank), { saved: true });
assert.deepEqual(actions(sb), ['items select', 'items update']);

// A new title is inserted whole.
sb = fakeClient();
assert.deepEqual(await saveTitle(sb, { ...form(), distributor: 'other' }, { status: 'pre_order', distributor: 'other' }), { saved: true });
assert.deepEqual(sb.calls, [['items', 'insert', [], { ...form(), distributor: 'other' }]]);

// A failed delete doesn't undo the save; a failed read or update is a failed save, and deletes nothing.
sb = fakeClient({ fail: { delete: 'boom' } });
const left = await saveTitle(sb, form({ sku: '0127DC002' }), item);
assert.equal(left.saved, true);
assert.equal(left.deleteError.raw, 'boom');
for (const action of ['select', 'update']) {
  sb = fakeClient({ fail: { [action]: 'boom' } });
  await assert.rejects(() => saveTitle(sb, form({ sku: '0127DC002' }), item));
  assert.equal(actions(sb).includes('item_listings delete'), false);
}

console.log('title save tests passed');
