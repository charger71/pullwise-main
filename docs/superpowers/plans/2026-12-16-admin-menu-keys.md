# Admin menu shortcuts and screens in search: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Staff reach any admin screen from the keyboard: by typing its name in the header search, or with `m` then a letter.

**Architecture:** Two small pure modules hold the decisions (`admin/nav-targets.js`: what search can find; `admin/shortcuts.js`: which key does what), each with a Node test. `search.js` and `admin.js` wire them to the page. No screen file changes except My Account.

**Tech Stack:** Vanilla ES modules, no new dependencies, `npm test` (plain `node:assert` files).

**Spec:** `docs/superpowers/specs/2026-12-16-admin-menu-keys-design.md`

## Global Constraints

- Read `admin/style-guide.html` first and update it in the same change (CLAUDE.md).
- No `style="…"` in markup; CSS uses the existing tokens (`consistency.test.js` enforces both).
- The two new modules import nothing from `lib.js` (Node tests must load them).
- Never edit `admin/version.js` by hand. Run `npm test` before every commit.
- Headers and buttons are Title Case, matching the admin.

## Review Focus

1. Unsaved changes, then picking a tab in search and answering Cancel: stay put, click nothing.
2. A tab name that exists on the screen being left (`data-tab="log"` is on Staff, Backup and Emails): click only after the new screen has mounted.
3. Caps Lock or Shift held (`M`, `C`): works as the lower-case letter.
4. Typing `m` in a field, the editor, a select or an open dialog: types or does nothing, never opens the menu.
5. Groups unfolded by the `m` key: folded again on close, and the saved fold choice unchanged.

---

### Task 0: Set the unrelated change aside

The worktree holds an uncommitted Phone/Email sorting change that also touches `admin/style-guide.html`.

- [ ] **Step 1:** `git switch -c contact-columns`, commit `admin/sections/{analytics,customers,events,titles}.js` and `admin/style-guide.html` as `fix(admin): Phone and Email columns are not sortable`.
- [ ] **Step 2:** `git switch menu-keys`. Expected: `git status --short` shows nothing but `admin/version.js`, if that.

It gets its own pull request, when the person asks for one.

### Task 1: What search can find

**Files:** Create `admin/nav-targets.js`, `admin/nav-targets.test.js`

**Interfaces (produces):**
- `TABS`: `[{ screen, label, selector, only? }]`, `only` is `'owner'`, `'catalog'` or `'anyone'`.
- `targetsFor(screens, { isOwner, isCatalog })` where `screens` is `[{ screen, label }]` from the menu → `[{ screen, label, tab: null | label, selector: null | string }]`, screens first. A tab is listed only if its screen is in `screens` and `only` allows it; `'anyone'` is listed regardless.
- `matchTargets(q, targets, limit = 6)` → the matching targets.

**The tabs** (selector is the attribute on the screen's tab button):

| Screen | Tabs (label → value) | Attribute |
|---|---|---|
| reservations | Reservations→orders, Store Order→storeorder, Place Order→toorder, Received→ready, Re-order→reorder | `data-view` |
| titles | All Titles→all, Out This Week→release, FOC This Week→foc | `data-weektab` |
| customers | All Customers→"", New This Week→new_week, Needs Attention→to_fix, Unclaimed→unclaimed | `data-show` |
| analytics | Sales→sales, Customers→customers, Searches→searches | `data-tab` |
| dashboard | Today→today, Trends→trends, System→system | `data-tab` |
| series | All Series→list, Add Active Series→add, Creatives→artists | `data-tab` |
| emails | Email Settings→settings, Send→send, Email Log→log | `data-tab` |
| notifications | Send→send, Sent→sent | `data-tab` |
| pages | All Pages→pages, Menu Order→order | `data-tab` |
| import | Import Files→files, Pull Lists→pulls, Always Skip→skip, Recent Runs→runs, Left Out→left (`catalog`) | `data-tab` |
| settings | Shop→shop, Logo, Colors & Fonts→look, Online→online, Pre-Orders & Stock→stock, Distributors→distributors, Pickups & Accounts→trust | `data-tab` |
| backup | Backups→backups, Restore→restore, Customers→customers, Log→log | `data-tab` |
| staff | My Account→me (`anyone`), Staff List→access, Add a Staff Member→add, Change Log→log (all `owner`) | `data-tab` |

Left out on purpose, as a shop may not have them: Can't Order, Approvals, the per-location dashboard tabs.

- [ ] **Step 1: Write the failing test**

```js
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
for (const tab of TABS) {
  const file = readFileSync(new URL(`sections/${tab.screen}.js`, import.meta.url), 'utf8');
  const [, attr, value] = tab.selector.match(/^\[(data-[a-z]+)="(.*)"\]$/);
  assert.ok(file.includes(`${attr}="${value}"`), `${tab.screen} has no tab ${tab.selector}`);
}
console.log('nav targets ok');
```

- [ ] **Step 2:** `node admin/nav-targets.test.js`. Expected: FAIL, module not found.
- [ ] **Step 3:** Implement. Matching: from 2 characters; every word of the query starts a word of the tab label (of the screen label for a screen row). Ignore case and apostrophes; a hyphenated word also counts joined ("Re-order" → "re", "order", "reorder"). A tab row for a screen that is not in the menu (`anyone`) uses the screen label "Staff".
- [ ] **Step 4:** Run it again. Expected: `nav targets ok`.
- [ ] **Step 5:** `git add admin/nav-targets.js admin/nav-targets.test.js && git commit -m "feat(admin): list the screens and tabs search can find"`

### Task 2: The Go To group in search

**Files:** Modify `admin/search.js`, `admin/admin.js`, `admin/index.html` (the search label and `aria-label`: "Search customers, titles and screens"), `admin/style-guide.html` (Header Search paragraph), `admin/help/articles/getting-started.js`

**Interfaces:**
- Consumes Task 1.
- `admin.js` `route()` dispatches `window.dispatchEvent(new CustomEvent('admin:screen', { detail: name }))` after a screen has mounted (beside the final `el.focus`).

- [ ] **Step 1:** In `search.js`, build the menu list at search time from `#admin-nav-list a[href^="#"]` that have no `li[hidden]` ancestor (label: its first `span` that is not the badge).
- [ ] **Step 2:** `render()` puts a "Go To" group above Customers. Rows read "Place Order · Ordering" or "Ordering". The status line counts them ("2 screens, …"). Screen rows show without waiting for the database, and "Nothing found" appears only when all three are empty.
- [ ] **Step 3:** `openTarget(target)`: if the address is not `#<screen>`, set it and wait once for `admin:screen`; then, only if the address is `#<screen>` (Review Focus 1 and 2), click `#section [role="tab"]<selector>` if it is there. If the screen is already open, click at once.
- [ ] **Step 4:** Add the guide and help text. `npm test` passes.
- [ ] **Step 5:** In the browser at 1400px and 375px, on `admin/smoke.html`'s fake data or the live demo: "place order" + Enter lands on Ordering → Place Order; "log" opens the right screen's log from Staff; no console errors.
- [ ] **Step 6:** Commit those files: `feat(admin): search finds screens and tabs`

### Task 3: Menu key and letters

**Files:** Create `admin/shortcuts.js`, `admin/shortcuts.test.js`. Modify `admin/admin.js`, `admin/search.js` (the `/` handler), `admin/sections/staff.js` (My Account), `admin/admin.css`, `admin/style-guide.html`, `admin/help/articles/getting-started.js`

**Interfaces (produces):**
- `KEYS`: screen → letter, exactly the table in the spec.
- `shortcutsOn()` / `setShortcuts(on)`: `localStorage['admin-shortcuts'] = 'off'` when off; on by default, and on if storage throws.
- `plainKey(e)` → the lower-cased key, or `''` when shortcuts are off, Ctrl, Meta or Alt is held, `e.defaultPrevented`, `e.repeat`, or the target is inside `input, textarea, select, [contenteditable="true"], .ql-editor, dialog[open]`.

- [ ] **Step 1: Write the failing test**

```js
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const store = {};
globalThis.localStorage = { getItem: (k) => store[k] ?? null, setItem: (k, v) => (store[k] = v), removeItem: (k) => delete store[k] };
const { KEYS, plainKey, setShortcuts, shortcutsOn } = await import('./shortcuts.js');

const press = (key, more = {}) => ({ key, target: { closest: () => null }, ...more });
assert.equal(plainKey(press('m')), 'm');
assert.equal(plainKey(press('M')), 'm', 'Caps Lock');
assert.equal(plainKey(press('?', { shiftKey: true })), '?');
for (const mod of ['ctrlKey', 'metaKey', 'altKey', 'defaultPrevented', 'repeat']) assert.equal(plainKey(press('m', { [mod]: true })), '', mod);
assert.equal(plainKey(press('m', { target: { closest: () => ({}) } })), '', 'in a field or dialog');

assert.equal(shortcutsOn(), true);
setShortcuts(false);
assert.equal(plainKey(press('m')), '');
setShortcuts(true);
assert.equal(plainKey(press('m')), 'm');

const html = readFileSync(new URL('index.html', import.meta.url), 'utf8');
const screens = [...html.slice(html.indexOf('id="admin-nav-list"'), html.indexOf('admin-nav__shade')).matchAll(/href="#([a-z]+)"/g)].map((m) => m[1]);
assert.deepEqual(Object.keys(KEYS).sort(), [...screens].sort(), 'every menu item has a letter');
assert.equal(new Set(Object.values(KEYS)).size, screens.length, 'no letter twice');
console.log('shortcuts ok');
```

- [ ] **Step 2:** `node admin/shortcuts.test.js`. Expected: FAIL, module not found.
- [ ] **Step 3:** Implement `shortcuts.js`; run the test. Expected: `shortcuts ok`.
- [ ] **Step 4:** `admin.js`: append `<kbd class="admin-nav__key" aria-hidden="true">` to each menu link and set `aria-keyshortcuts`. On keydown, signed in only (`!$('#app').hidden`):
  - menu closed and key `m`: open it, unfold every group without remembering (`setGroup(btn, true, false)`), focus the current item;
  - menu open and the key is a letter of a link with no `li[hidden]` ancestor: `preventDefault()` and `link.click()` (the click already closes the menu);
  - closing the menu puts groups opened this way back (Review Focus 5).
- [ ] **Step 5:** `search.js`: the `/` handler uses `plainKey(e) === '/'`. My Account gets a "Keyboard Shortcuts" select (On / Off, hint: "On this device: m opens the menu, / the search box.") that calls `setShortcuts` and toggles `body.keys-off`; `admin.js` sets that class at start. CSS hides `.admin-nav__key` under `body.keys-off` and `@media (hover: none)`.
- [ ] **Step 6:** Add the guide and help text. `npm test` passes.
- [ ] **Step 7:** In the browser: `m` `c` opens Customers; `m` then Esc restores the folded groups; typing "m" in search types it; with the switch Off neither `m` nor `/` does anything; `admin/smoke.html` shows only the Backup failure it already has locally.
- [ ] **Step 8:** Commit those files: `feat(admin): open any screen with m and a letter`

After a merge, rebuild and republish the design system (`tools/design-system/README.md`).
