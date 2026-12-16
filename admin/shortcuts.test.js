// The menu's keyboard shortcuts: which key counts, the off switch, and a letter for every menu item.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const store = {};
globalThis.localStorage = { getItem: (k) => store[k] ?? null, setItem: (k, v) => (store[k] = v), removeItem: (k) => delete store[k] };
const { KEYS, plainKey, setShortcuts, shortcutsOn } = await import('./shortcuts.js');

const press = (key, more = {}) => ({ key, target: { closest: () => null }, ...more });
assert.equal(plainKey(press('m')), 'm');
assert.equal(plainKey(press('M')), 'm', 'Caps Lock');
assert.equal(plainKey(press('?', { shiftKey: true })), '?');
assert.equal(plainKey(press('Escape')), '', 'only single characters');
for (const mod of ['ctrlKey', 'metaKey', 'altKey', 'defaultPrevented', 'repeat']) assert.equal(plainKey(press('m', { [mod]: true })), '', mod);
assert.equal(plainKey(press('m', { target: { closest: () => ({}) } })), '', 'in a field or dialog');

assert.equal(shortcutsOn(), true);
setShortcuts(false);
assert.equal(shortcutsOn(), false);
assert.equal(plainKey(press('m')), '');
setShortcuts(true);
assert.equal(plainKey(press('m')), 'm');

globalThis.document = { querySelector: () => ({}), querySelectorAll: () => [], body: { classList: { toggle() {} } } };
assert.equal(plainKey(press('m')), '', 'a dialog is open, wherever the focus is');
globalThis.document = undefined;

const html = readFileSync(new URL('index.html', import.meta.url), 'utf8');
const screens = [...html.slice(html.indexOf('id="admin-nav-list"'), html.indexOf('admin-nav__shade')).matchAll(/href="#([a-z]+)"/g)].map((m) => m[1]);
assert.ok(screens.length > 15, 'the menu was found');
assert.deepEqual(Object.keys(KEYS).sort(), [...screens].sort(), 'every menu item has a letter');
assert.equal(new Set(Object.values(KEYS)).size, screens.length, 'no letter twice');
console.log('shortcuts ok');
