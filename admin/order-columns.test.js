import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

// Read as text: order-columns.js imports lib.js, which needs a browser.
const read = (f) => readFileSync(new URL(f, import.meta.url), 'utf8');
const order = [...read('order-columns.js').split('const COLUMNS')[1].split('};')[0].matchAll(/^ {2}(\w+): \[/gm)].map((m) => m[1]);

test('the Ordering lists take their headings from the shared columns', () => {
  assert.deepEqual(order, ['title', 'publisher', 'distributor', 'out', 'customers', 'store', 'copies', 'sent', 'change']);
  const reservations = read('sections/reservations.js');
  const storeOrder = read('sections/store-order.js');
  assert.equal(storeOrder.match(/orderHead\(/g)?.length, 1, 'Store Order');
  assert.equal(reservations.match(/orderHead\(/g)?.length, 5, 'Place Order (two lists), Past orders, Received, Re-order');
  assert.equal(storeOrder.match(/\$\{titleCell\(/g)?.length, 1, 'the code goes under the title');
  assert.equal(reservations.match(/\$\{titleCell\(/g)?.length, 5, 'the code goes under the title');
  for (const src of [reservations, storeOrder]) assert.doesNotMatch(src, /<th[^>]*>(UPC \/ SKU|Pub\.|Dist\.|Cust\.|Store|Shelf)</, 'a heading written by hand');
});

test('the Ordering lists share one phone card', () => {
  for (const f of ['sections/reservations.js', 'sections/store-order.js']) {
    const tables = read(f).match(/<table class="[^"]*"[^>]*>\s*<thead><tr>[^\n]*orderHead\(/g);
    for (const t of tables) assert.match(t, /\border-cards\b/, f);
  }
});
