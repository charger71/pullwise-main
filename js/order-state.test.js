import assert from 'node:assert/strict';
import { orderable, asksInStore, askNote, lineNote, followNote } from './order-state.js';

for (const s of [undefined, null, 'order']) assert.equal(orderable({ order_state: s }), true);
for (const s of ['ask', 'hide']) assert.equal(orderable({ order_state: s }), false);

assert.equal(askNote(), '<p class="ask-note"><strong>Ask in store</strong><span>We don’t order this online</span></p>');
assert.match(askNote('Bone <1>'), /<span class="visually-hidden"> about Bone &lt;1&gt;<\/span><\/strong>/);

// Cards and title details: the note stands in for the buttons, except on a canceled title, which says that instead.
for (const s of ['ask', 'hide']) {
  assert.equal(asksInStore({ status: 'pre_order', order_state: s }), true);
  assert.equal(asksInStore({ status: 'new_this_wednesday', order_state: s }), true);
  assert.equal(asksInStore({ status: 'canceled', order_state: s }), false);
}
assert.equal(asksInStore({ status: 'pre_order', order_state: 'order' }), false);
assert.equal(asksInStore({ status: 'pre_order' }), false);

// A customer's own line says it only while the shop hasn't ordered the copy.
const line = (status, order_state) => ({ status, item: { order_state } });
assert.equal(lineNote(line('open', 'ask')), 'Ask in store: we don’t order this online');
assert.equal(lineNote(line('open', 'hide')), 'Ask in store: we don’t order this online');
for (const s of ['ordered', 'reordered', 'arrived', 'picked_up', 'not_ordered', 'title_canceled']) assert.equal(lineNote(line(s, 'ask')), '');
assert.equal(lineNote(line('open', 'order')), '');
assert.equal(lineNote({ status: 'open', item: { title: 'Title no longer listed' } }), '');
assert.equal(lineNote({ status: 'open', item: { status: 'canceled', order_state: 'ask' } }), '');

assert.equal(followNote('all'), 'New issues: Ask in store');
assert.equal(followNote('some'), 'Some new issues: Ask in store');
assert.equal(followNote(undefined), '');

console.log('order state tests passed');
