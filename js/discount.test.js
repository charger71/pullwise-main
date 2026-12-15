import assert from 'node:assert/strict';
import { discountFor, followedSeries, totals, tiersFrom, DEFAULT_TIERS, askLine, askTotalsNote } from './discount.js';

assert.deepEqual(discountFor(0), { pct: 0, next: { pct: 10, more: 1 } });
assert.deepEqual(discountFor(1), { pct: 10, next: { pct: 15, more: 15 } });
assert.deepEqual(discountFor(15), { pct: 10, next: { pct: 15, more: 1 } });
assert.deepEqual(discountFor(16), { pct: 15, next: { pct: 20, more: 15 } });
assert.deepEqual(discountFor(30), { pct: 15, next: { pct: 20, more: 1 } });
assert.deepEqual(discountFor(31), { pct: 20, next: { pct: 25, more: 20 } });
assert.deepEqual(discountFor(51), { pct: 25, next: null });

const l = (series_key, status = 'open', price = 4.99, quantity = 1) => ({ status, quantity, item: { series_key, price } });
const f = (kind, key) => ({ kind, key });
assert.equal(followedSeries([f('series', 'a'), f('series', 'a'), f('series', 'b'), f('artist', 'c'), f('series', null)]), 2);
assert.equal(followedSeries(), 0);
assert.deepEqual(totals([l('a', 'open', 4.99, 2), l('b', 'open', null), l('c', 'cancelled')], 10), { subtotal: 9.98, discount: 1, total: 8.98 });

// A line the shop hasn't ordered, on a title it can't order (Ask in store, or not shown), isn't added; once ordered or in, it is.
// A missing order_state (an old database) counts as 'order'.
const st = (status, order_state, price = 2) => ({ status, quantity: 1, item: { price, order_state } });
assert.equal(totals([st('open', 'ask'), st('open', 'hide'), st('open', 'order'), st('open', undefined)], 0).subtotal, 4);
assert.equal(totals([st('ordered', 'ask'), st('reordered', 'hide'), st('arrived', 'ask')], 0).subtotal, 6);
assert.equal(askLine(st('open', 'ask')), true);
assert.equal(askLine(st('open', 'hide')), true);
assert.equal(askLine(st('open', 'order')), false);
assert.equal(askLine(st('open', undefined)), false);
assert.equal(askLine(st('ordered', 'ask')), false);
assert.equal(askLine({ status: 'open', quantity: 1, item: null }), false);
// The sentence every estimated total adds (My Pull List, Admin → Customers, the printed list), only when a line is left out.
assert.equal(askTotalsNote([st('open', 'order'), st('open', 'ask')]), 'Ask in store titles aren’t counted.');
assert.equal(askTotalsNote([st('open', 'order'), st('ordered', 'ask'), st('arrived', 'hide')]), '');
assert.equal(askTotalsNote([]), '');

// tiers come from settings; off or custom
assert.deepEqual(tiersFrom({}), DEFAULT_TIERS, 'no column → defaults');
assert.deepEqual(tiersFrom({ discount_enabled: false, discount_tiers: DEFAULT_TIERS }), []);
assert.deepEqual(tiersFrom({ discount_enabled: true, discount_tiers: [{ min: 20, pct: 20 }, { min: 5, pct: 5 }] }), [{ min: 5, pct: 5 }, { min: 20, pct: 20 }]);
assert.deepEqual(tiersFrom({ discount_tiers: [] }), []);
const custom = [{ min: 5, pct: 5 }, { min: 20, pct: 20 }];
assert.deepEqual(discountFor(4, custom), { pct: 0, next: { pct: 5, more: 1 } });
assert.deepEqual(discountFor(20, custom), { pct: 20, next: null });
assert.deepEqual(discountFor(9, []), { pct: 0, next: null });
console.log('discount tests passed');
