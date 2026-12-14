// Run: node admin/unorderable.test.js
import assert from 'node:assert/strict';
import { confirmUnorderable, UNORDERABLE_NOTE } from './unorderable.js';

const TEXT = 'We don’t order this from a distributor you use.\n\nAdd it anyway?';
const stand = (answer) => {
  const asked = [];
  return { asked, ask: (text) => (asked.push(text), answer) };
};

// A title the shop orders, or one with no state yet, never asks.
for (const item of [{ order_state: 'order' }, {}, { order_state: null }]) {
  const { asked, ask } = stand(false);
  assert.equal(confirmUnorderable(item, ask), true);
  assert.deepEqual(asked, []);
}

// `ask` and `hide` titles ask once, with the exact text, and return the answer.
for (const order_state of ['ask', 'hide']) {
  for (const answer of [true, false]) {
    const { asked, ask } = stand(answer);
    assert.equal(confirmUnorderable({ order_state }, ask), answer);
    assert.deepEqual(asked, [TEXT]);
  }
}

assert.equal(UNORDERABLE_NOTE, 'We don’t order this from a distributor you use.');
console.log('unorderable tests passed');
