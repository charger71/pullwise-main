import assert from 'node:assert/strict';
import { orderable, askNote } from './order-state.js';

for (const s of [undefined, null, 'order']) assert.equal(orderable({ order_state: s }), true);
for (const s of ['ask', 'hide']) assert.equal(orderable({ order_state: s }), false);

assert.equal(askNote(), '<p class="ask-note"><strong>Ask in store</strong><span>We don’t order this online</span></p>');
assert.match(askNote('Bone <1>'), /<span class="visually-hidden"> about Bone &lt;1&gt;<\/span><\/strong>/);

console.log('order state tests passed');
