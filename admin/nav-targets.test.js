// What the header search can find besides customers and titles: the menu's screens and their tabs.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { TABS, targetsFor, matchTargets } from './nav-targets.js';

const menu = [{ screen: 'reservations', label: 'Ordering' }, { screen: 'customers', label: 'Customers' }, { screen: 'analytics', label: 'Analytics' }];
const t = targetsFor(menu, { isOwner: false, isCatalog: false });
const names = (q) => matchTargets(q, t).map((x) => [x.tab, x.label].filter(Boolean).join(' · '));

assert.deepEqual(names('cust'), ['Customers', 'All Customers · Customers', 'Customers · Analytics']);
assert.deepEqual(names('place ord'), ['Place Order · Ordering']);
assert.deepEqual(names('PLACE'), ['Place Order · Ordering']);
assert.deepEqual(names('reorder'), ['Re-order · Ordering']);
assert.deepEqual(names('c'), [], 'one character finds nothing');
assert.ok(matchTargets('or', t).length <= 6);
assert.deepEqual(names('shop'), [], 'a screen not in the menu is not found, nor are its tabs');
assert.deepEqual(names('my acc'), ['My Account · Staff'], 'everyone has My Account');
assert.deepEqual(names('change log'), []);

const catalog = targetsFor([{ screen: 'import', label: 'Import' }], { isOwner: true, isCatalog: true });
assert.equal(matchTargets('left out', catalog).length, 1, 'the catalog has Left Out');
assert.equal(matchTargets('left out', targetsFor([{ screen: 'import', label: 'Import' }], { isOwner: true, isCatalog: false })).length, 0);

// The FOC tab reads "This Week" until Tuesday and "Next Week" from Wednesday, as the Titles screen shows it.
const titles = [{ screen: 'titles', label: 'Titles' }];
const foc = (today) => matchTargets('foc', targetsFor(titles, { today })).map((x) => x.tab);
assert.deepEqual(foc('2026-12-15'), ['FOC This Week'], 'a Tuesday');
assert.deepEqual(foc('2026-12-16'), ['FOC Next Week'], 'a Wednesday');
assert.equal(matchTargets('foc next', targetsFor(titles, { today: '2026-12-16' })).length, 1);

// The style guide's search box is named as the real one is.
const label = readFileSync(new URL('index.html', import.meta.url), 'utf8').match(/<label [^>]*for="admin-search-q">([^<]+)</)[1];
assert.ok(readFileSync(new URL('style-guide.html', import.meta.url), 'utf8').includes(`for="sg-hsearch">${label}<`), `the style guide's search box is not labelled "${label}"`);

// So is the design system's header preview (tools/design-system/admin-components.mjs).
const preview = readFileSync(new URL('../tools/design-system/admin-components.mjs', import.meta.url), 'utf8');
assert.ok(preview.includes(`for="ds-hsearch">${label}<`), `the design system's search box is not labelled "${label}"`);

for (const tab of TABS) {
  const file = readFileSync(new URL(`sections/${tab.screen}.js`, import.meta.url), 'utf8');
  const [, attr, value] = tab.selector.match(/^\[(data-[a-z]+)="(.*)"\]$/);
  assert.ok(file.includes(`${attr}="${value}"`), `${tab.screen} has no tab ${tab.selector}`);
}
console.log('nav targets ok');
