# Distributor Enforcement (Rollout Step 2b) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A title the shop can't order shows "Ask in store" or is left out, and no customer can add it, anywhere.

**Architecture:** `items.order_state` (`order`, `ask`, `hide`), written by step 2a, is the only source. The read policy on
`items` leaves out `hide` titles. `_pull_list_problem()` and the few paths beside it refuse `ask` and `hide`. The
storefront, app and weekly email read the same column through one small module, `js/order-state.js`.

**Tech Stack:** Postgres (Supabase) migrations, PL/pgSQL, plain ES modules, Deno Edge Functions, SQL tests via
`tools/test-db.sh`, Node tests via `npm test`.

**Spec:** `docs/superpowers/specs/2026-12-10-distributors-per-shop-design.md` (Storefront and app; Details settled after the
builder check; Rollout 2b). Mockup: `docs/superpowers/mockups/distributors-storefront.html`.

A shop notices nothing from this release: every title's `order_state` is `order` until 2c lets an owner turn a distributor off.

## Decisions for the owner's approval

The design leaves these open. Task 1 adds them to the design document.

1. **The note shows on every title the shop can't order, not only open pre-orders.** New This Wednesday goes by release
   date, so an Ask in store title would otherwise appear there as if it were on the shelf.
2. **"Don't show" also takes titles already on the shelf off the site**, because it covers browsing, search and New This
   Wednesday. 2c's dialog must say so.
3. **A customer who already reserved the title can lower the quantity or remove it, but not raise it.**
4. **A follow never swaps in another cover.** If the main cover can't be ordered, the follow skips that issue.
5. **A series whose open issues all say Ask in store shows the note instead of Follow.** Existing follows stay, and start
   adding issues again if the shop can order them later. Artists can always be followed, as their books span publishers.
6. **The Follows page says "New issues: Ask in store"**, or "Some new issues: Ask in store" when only some can't be ordered.
7. **The note appears only on reservations not ordered yet.** Copies already on order or ready for pickup never say it.
8. **The app's "Notify Me When It's In" is not offered on these titles**, and a request made earlier waits. Titles turn "new"
   by date alone, so it would announce books the shop never ordered.

## Global Constraints

- `npm test` passes before every commit; SQL changes also pass `PG_BIN=/opt/homebrew/bin tools/test-db.sh`.
- Migrations: 14-digit version newer than the newest on `main` (`20270507000000` today; renumber if needed), lower_snake
  name, never change `pages`, `faqs` or `settings`, policies call helpers as `(select public.is_staff())`.
- Start each replaced function from its current definition (`pg_get_functiondef` on a fully migrated scratch database), and
  keep its `security definer`, `search_path` and grants. New internal functions (`_name`) are revoked from `public`.
- **With every title on `order`, nothing changes**: same rows, same order, same messages, same markup.
- Existing reservations are never removed or changed by this release.
- Customer text, exactly: title **Ask in store**, line **We don’t order this online**. The shop's brand only.
- Staff text, exactly: **We don’t order this from a distributor you use.**
- A missing `order_state` (old cached pages, sample data) counts as `order`.
- Storefront markup carries no `style="…"`; CSS uses tokens only; both light and dark page colors stay readable.
- The repository and its Actions logs are public: no customer data, reservation counts, shop names or secrets.
- Commit messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. **A customer opens a title they reserved that is now hidden.** It must still open from their list, with the note. Task 1
   (own title readable) and Task 4 (details).
2. **Staff or a customer browsing while signed in.** Both can read some hidden titles, so lists must filter them too, or
   they appear in search only for those people. Task 1.
3. **A guest whose browser still holds a title that has since become unorderable.** The refusal must name the title, and the
   rest of the list must stay. Task 2.
4. **A title with copies on order whose distributor is turned off.** It reads `ask`, but an ordered or arrived copy must
   never say "Ask in store", on the site or in the email. Tasks 5 and 6.
5. **A page left open since before the change.** Pressing Add must undo itself and say why. Task 2 (message) and Task 8.

## Files

| File | Change |
|---|---|
| `supabase/migrations/20270508000000_hide_unorderable_titles.sql` | Read policies; `hide` left out of public lists |
| `supabase/migrations/20270509000000_refuse_unorderable_titles.sql` | Refusals; staff add counts them |
| `supabase/migrations/20270510000000_follows_skip_unorderable.sql` | Follows, follow preview, series state, follow notes |
| `supabase/migrations/20270511000000_stock_alerts_wait.sql` | `push_notify_tick` ignores alerts and cutoff reminders on unorderable titles |
| `js/order-state.js` (new) | `orderable()`, `askNote()`, `lineNote()`, `followNote()` |
| `js/data.js`, `worker/catalog-feed.js` | Leave out `hide`; read `order_state` |
| `js/components.js`, `js/title-modal.js`, `css/site.css` | The note on cards and in details |
| `js/pages/series.js`, `js/pages/account.js`, `js/customer.js`, `js/series-follow.js`, `js/follow-confirm.js` | Series, follows, own list |
| `supabase/functions/weekly-pull-list/`, `supabase/functions/push-notify/index.ts` | Email note; alerts |
| `admin/unorderable.js` (new), `admin/sections/{customers,titles,reservations}.js` | Confirm before a staff add |
| `tools/design-system/shop-components.mjs` | The note in the design system |

---

### Task 1: Hidden titles leave the storefront

**Files:**
- Create: `supabase/migrations/20270508000000_hide_unorderable_titles.sql`, `supabase/tests/hide_unorderable_titles.test.sql`
- Modify: `js/data.js`, `worker/catalog-feed.js`, `worker/catalog-feed.test.js`, the design document (the eight decisions)

**Interfaces:**
- Produces: `order_state` in `LIST_COLUMNS`; `getItem(id)` still returns a hidden title the reader is allowed to read.

- [ ] **Step 1: Write the failing SQL test.** Titles `Shown` (order), `Ask` (ask), `Gone` (hide), `Mine` (hide, reserved by
  customer A), and `Off` (`hidden = true`). Grant `select` to the roles inside the transaction, then assert:
  - as `anon`: `items` returns `Shown` and `Ask` only, and `item_creators` and `item_listings` return no rows of `Gone`;
  - as customer A: also `Mine`, not `Gone`; as customer B: not `Mine`; as staff: all five;
  - as customer A, `catalog_publishers` and `catalog_foc_dates` leave out a publisher and a date that only `Mine` has;
  - `top_reserved_items()` leaves out `Mine`; `rank_by_pulls` drops its id; `item_cover_artists` and `search_artists`
    don't name or count an artist found only on `Gone`.
- [ ] **Step 2:** Run `PG_BIN=/opt/homebrew/bin tools/test-db.sh hide_unorderable_titles`. Expected: FAIL, `anon` sees `Gone`.
- [ ] **Step 3: Write the migration.**
  - "public read items": `using ((not hidden and order_state <> 'hide') or (select public.is_staff()))`.
  - "own list items read": `using ((hidden or order_state = 'hide') and public._my_item(id))`.
  - Add `and i.order_state <> 'hide'` beside every `not i.hidden` in `catalog_publishers`, `catalog_foc_dates`,
    `top_reserved_items`, `rank_by_pulls`, `item_cover_artists` and `search_artists`.
  - The first two need it even though the policy covers them: without it Postgres runs `_my_item()` for every hidden title
    (measured on 10,000 hidden titles: 33 ms against 4 ms).
- [ ] **Step 4:** Run the test again. Expected: `ok`. Then run all SQL tests. Expected: all `ok`.
- [ ] **Step 5: Write the failing feed test** in `worker/catalog-feed.test.js`:

```js
assert.equal(new URLSearchParams(itemsQuery(parseParams(new URLSearchParams()), '2026-12-14')).get('order_state'), 'neq.hide');
```

- [ ] **Step 6:** Run `node worker/catalog-feed.test.js`. Expected: FAIL (`null`). Add the filter in `itemsQuery`. Expected: PASS.
  `order_state` is not added to `COLUMNS`, so it never appears in the feed.
- [ ] **Step 7: `js/data.js`.** Add `order_state` to `LIST_COLUMNS`. Add `.neq('order_state', 'hide')` in `fetchItems` and
  `getVariants`, and `i.order_state !== 'hide'` in their sample-data branches. `getItem` gets no filter, with a comment
  saying why: the read policy decides, so a customer can open a hidden title on their own list.
- [ ] **Step 8:** Run `npm test`, then commit: `feat: titles a shop chose not to show leave the storefront`.

### Task 2: The database refuses

**Files:**
- Create: `supabase/migrations/20270509000000_refuse_unorderable_titles.sql`, `supabase/tests/refuse_unorderable_titles.test.sql`

**Interfaces:**
- Produces: `_order_state_problem(item items) returns text`, null when orderable; `staff_pull_list_add()` also returns
  `unorderable` (how many of the covers are not `order`: left out when the picked cover is `order`, added when it isn't).

- [ ] **Step 1: Write the failing test.** One customer, titles in each state, a trade that is out (`ask`), assert:
  - `_order_state_problem`: null for `order`; for `ask` exactly `We don't order ASK #1 online. Ask in store.`; for `hide` exactly
    `HIDE #1 is no longer open for pre-order.`;
  - `pull_list_add` raises those messages and adds nothing;
  - a customer already holding 3 copies of a title that becomes `ask`, then `hide`: set to 2 works, 2 again works, 3 is
    refused, remove works; the same for a customer's re-order line;
  - `pull_list_add_variants` on an issue with one `order`, one `ask` and one `hide` cover returns `{"added": 1, "skipped": 1}`;
    started from the `ask` cover it raises the `ask` message;
  - `pull_list_reorder` on the trade raises `That title can't be ordered online. Please call the shop.`;
  - `create_reservation_order` with one `order` and one `ask` title raises
    `We don't order ASK #1 online. Please remove it from your list and ask in store.` and saves no order;
  - `staff_pull_list_add` on `ask` and on `hide` adds it and returns `unorderable: 1`; on `order`, `unorderable: 0`;
    `staff_reorder` for a customer on the trade works;
  - `staff_pull_list_add` with All Covers on an issue with one `order`, one `ask` and one `hide` cover: from the `order` cover it
    adds 1 and returns `unorderable: 2`; from the `ask` cover it adds all three;
  - a line that `staff_set_line_status` puts back to `open` on an `ask` title works.
- [ ] **Step 2:** Run it. Expected: FAIL, `_order_state_problem` does not exist.
- [ ] **Step 3: Write the migration.**
  - `_pull_list_problem`: after the `status`/`hidden` check, return `_order_state_problem(item)` when `skip_line` is null or
    `qty` is more than that line's quantity.
  - `pull_list_set_quantity`: the same rule for re-order lines, here and not in `_reorder_problem()`, which staff share.
  - `_reorderable`: also needs `item.order_state = 'order'`.
  - `pull_list_add_variants`: raise for an unorderable starting cover; leave `hide` covers out of the loop.
  - `create_reservation_order`: for `hide`, the existing "no longer open" message; for `ask`, the message above.
  - `staff_pull_list_add`: count `unorderable`. With All Covers, when the picked cover is `order`, leave out the other covers
    that aren't; when it isn't (staff said yes to the question), add every cover.
- [ ] **Step 4:** Run all SQL tests. Expected: all `ok`. Commit: `feat(db): refuse titles the shop can't order`.

### Task 3: Follows skip them and say so

**Files:**
- Create: `supabase/migrations/20270510000000_follows_skip_unorderable.sql`, `supabase/tests/follows_skip_unorderable.test.sql`

**Interfaces:**
- Produces:
  - `_follow_matches(p_customer bigint) returns table(subscription_id bigint, customer_id bigint, item_id bigint, quantity int, kind text, order_state text, mature boolean)`:
    the `open_items`, `subs` and `matches` parts of `apply_subscriptions`, unchanged, for every open title whatever its state.
  - `my_follow_notes() returns table(id bigint, state text)`: the signed-in customer's follows with a note, `all` or `some`.
  - `series_order_state(p_key text) returns text`, for `anon` and `authenticated`: the best state (`order`, then `ask`, then
    `hide`) of the series' pre-orders whose cutoff hasn't passed; with none open, of all its titles; with no titles, `order`.
    `hide` only when every title is `hide`: when the open pre-orders are all `hide` but another title still shows (a back
    issue, say), it is `ask`, so the series stays in search with the note. Titles with `hidden = true` never count.
  - `series_follow_preview()` also returns `ask`: how many open issues can't be ordered. `issues`, `next`, `more` and
    `covers` count orderable titles only.
  - `search_series()` also returns `order_state`.

- [ ] **Step 1: Write the failing test.** Assert:
  - a series with #1 `order`, #2 `ask`, #3 `hide`: a follow adds #1 only; preview gives `issues` 1, `ask` 2;
    `my_follow_notes()` gives `some`; after #2 becomes `order`, the next sweep adds it;
  - #4 with an `ask` main cover and an `order` Cover B: a main-cover follow adds nothing for #4; an all-covers follow adds
    Cover B;
  - a series with every open issue `ask`: the follow saves, adds nothing, note `all`, `series_order_state` `ask`;
  - an `ask` title already on the customer's list, one they removed (`pull_list_exclusions`), and a mature title for a
    customer without `mature_ok` each cause no note;
  - cover artist, writer, cover-text-only artist and artist-in-one-series follows all skip `ask`;
  - `series_order_state`: `order` for an unknown key; `hide` when every title is `hide`;
  - as a signed-in customer, `search_series` gives `ask` for an all-`ask` series and leaves out an all-`hide` one, including
    when it is on the Series list (`series_catalog`), which would otherwise read "new issues are added as they're announced";
  - with every title `order`, `apply_subscriptions()` adds the same rows as before the migration (fixed expected list).
- [ ] **Step 2:** Run it. Expected: FAIL, `my_follow_notes` does not exist.
- [ ] **Step 3: Write the migration.**
  - Partial index `items_unorderable_idx on items (id) where order_state <> 'order'`. `my_follow_notes()` returns nothing
    at once when no pre-order is unorderable, so shops with every distributor on pay nothing.
  - `apply_subscriptions` reads `_follow_matches(p_customer)` and keeps `order_state = 'order'` after matching, so the choice
    of main cover doesn't change.
  - `search_series`: drop and create (its return type changes), and grant again to `anon` and `authenticated`. Work out
    `order_state` after the text match, and filter `hide` before the limit of 20.
- [ ] **Step 4:** Run all SQL tests, including `series_follow_reprints` and `skip_followed`. Expected: all `ok`.
- [ ] **Step 5:** Time `apply_subscriptions()` on 12,000 titles and 2,000 follows before and after. Expected: within 20%.
  Commit: `feat(db): follows skip titles the shop can't order`.

### Task 4: "Ask in store" on cards and in title details

**Files:**
- Create: `js/order-state.js`, `js/order-state.test.js`
- Modify: `js/components.js` (`itemCard`), `js/title-modal.js`, `css/site.css`, `tools/design-system/shop-components.mjs`

**Interfaces:**
- Produces: `orderable(item) → boolean` (true when `order_state` is missing); `askNote(name = '') → string` of HTML, `name`
  for screen readers.

- [ ] **Step 1: Write the failing test.**

```js
import assert from 'node:assert/strict';
import { orderable, askNote } from './order-state.js';
for (const s of [undefined, null, 'order']) assert.equal(orderable({ order_state: s }), true);
for (const s of ['ask', 'hide']) assert.equal(orderable({ order_state: s }), false);
assert.equal(askNote(), '<p class="ask-note"><strong>Ask in store</strong><span>We don’t order this online</span></p>');
assert.match(askNote('Bone <1>'), /<span class="visually-hidden"> about Bone &lt;1&gt;<\/span><\/strong>/);
```

- [ ] **Step 2:** Run `node js/order-state.test.js`. Expected: FAIL, module not found. Write the module. Expected: PASS.
- [ ] **Step 3: Cards.** In `itemCard`, a title that isn't orderable and isn't `canceled` shows `askNote(itemTitle(item))` as its
  `.card__actions`, whatever the page, with no `focLabel`, no pull list button and no follow link.
- [ ] **Step 4: Details.** For the same titles `details()` shows `askNote()` once in place of all of these: `focLabel`, the
  buttons, `reorderHtml`, the "Missed the pre-order?" notice and the "In-store titles can't be held" notice. `canReorder`
  and `canAlert` also need `orderable(item)`. Cover thumbnails, calendar links, description and Share stay. A canceled
  title keeps its own notice.
  Switching from an `ask` cover to an `order` cover brings the buttons back.
- [ ] **Step 5: CSS.** `.ask-note` is a solid, centred panel in the place of the button: `--raised` fill, `--border`, `--radius`,
  `--ink` for both lines, the second at `--fs-sm`, `margin-top: auto` on a grid card, full width of the actions column in
  list view. No dashes and no button look, as it can't be pressed. Add it to the rules comment at the top of the file.
- [ ] **Step 6: Design system.** Add an Ask in store card to ShopTitleCard's preview, and one line on when the note replaces the
  buttons. Run `npm run design-system:check`. Expected: PASS.
- [ ] **Step 7:** Run `npm test`. In the browser, with a temporary `order_state: 'ask'` in `js/demo-data.js` (not committed),
  check grid, list view, title details, and a phone width, on a dark and a light page color. Commit: `feat: "Ask in store" on titles the shop can't order`.

### Task 5: Series, follows and the customer's own list

**Files:**
- Modify: `js/order-state.js` and its test, `js/series-follow.js` and its test, `js/data.js`, `js/customer.js`,
  `js/components.js`, `js/follow-confirm.js`, `js/pages/series.js`, `js/pages/account.js`, `admin/sections/customers.js`
  (`confirmSeriesFollow`)

**Interfaces:**
- Consumes: Task 3's functions; `orderable`, `askNote`.
- Produces: `lineNote(line) → string`; `followNote(state) → string`; `seriesFollowFacts()` also returns `ask` (number);
  `getSeriesOrderState(key) → Promise<string>` in `js/data.js`, `'order'` if it can't load;
  `followNotes() → Promise<Map<number, 'all' | 'some'>>` in `js/customer.js`, empty if it can't load;
  `seriesFollowActions(key, label, state = 'order')`.

- [ ] **Step 1: Write the failing tests.**

```js
const line = (status, order_state) => ({ status, item: { order_state } });
assert.equal(lineNote(line('open', 'ask')), 'Ask in store: we don’t order this online');
assert.equal(lineNote(line('open', 'hide')), 'Ask in store: we don’t order this online');
for (const s of ['ordered', 'reordered', 'arrived', 'picked_up', 'not_ordered', 'title_canceled']) assert.equal(lineNote(line(s, 'ask')), '');
assert.equal(lineNote(line('open', 'order')), '');
assert.equal(lineNote({ status: 'open', item: { title: 'Title no longer listed' } }), '');
assert.equal(followNote('all'), 'New issues: Ask in store');
assert.equal(followNote('some'), 'Some new issues: Ask in store');
assert.equal(followNote(undefined), '');
// js/series-follow.test.js
assert.equal(seriesFollowFacts({ label: 'BONE', issues: 0, next: null, more: [], ask: 2 }).ask, 2);
assert.equal(seriesFollowFacts({ label: 'BONE', issues: 0, next: null, more: [] }).ask, 0);
```

- [ ] **Step 2:** Run both test files. Expected: FAIL. Add the functions. Expected: PASS.
- [ ] **Step 3: Follow dialogs** (storefront and `admin/sections/customers.js`). Nothing open and `ask > 0`: "This shop doesn’t
  order the open issues online: ask in store. Any later issue it can order goes on your pull list." (staff: "We don’t order
  the open issues from a distributor you use. Any later issue you can order goes on their pull list.") Some open and
  `ask > 0`: add "N more open issue(s): ask in store."
- [ ] **Step 4: Series.** `seriesFollowActions` shows "✓ Following" for a follow they have, else `askNote(label)` when `state`
  isn't `order`, else today's buttons or sign-in link. `seriesCards` and the account page's series results pass
  `r.order_state`. `series.html` loads `getSeriesOrderState(key)` with its other requests; `hide` with no titles to show is
  "Series Not Found", and `ask` drops the "Follow the series…" sentences from the page and its description.
- [ ] **Step 5: Follows list.** The account page and app load `followNotes()` after drawing the list, and again after a follow
  changes; each follow shows its note under its kind as `.card__meta`. A failure shows no note and no error.
- [ ] **Step 6: Own list.** Add `order_state` to the account page's `item` columns. Both `pageRow` and `appRow` show `lineNote` as
  `.card__meta`. On such a line the quantity box's `max`, and the clamp in `onchange`, is the line's own quantity; and a line past its
  cutoff doesn't say "Order is in".
- [ ] **Step 7:** Run `npm test`, then commit: `feat: follows and pull lists say "Ask in store"`.

### Task 6: Weekly email and app notifications

**Files:**
- Create: `supabase/migrations/20270511000000_stock_alerts_wait.sql`, `supabase/tests/stock_alerts_wait.test.sql`
- Modify: `supabase/functions/weekly-pull-list/{email.js,email.test.js,index.ts}`, `supabase/functions/push-notify/index.ts`

- [ ] **Step 1: Write the failing email test.** Through `sections()`, for an item with `order_state: 'ask'`:
  - an `open` line has `note` `ask in store: we don’t order this online`; from a series follow,
    `from a series you follow · ask in store: we don’t order this online`;
  - the same item `ordered`, `reordered` and `arrived` has today's note; an item with no `order_state` is unchanged;
  - `build()` shows the note in both the HTML and the plain text.
- [ ] **Step 2:** Run `node supabase/functions/weekly-pull-list/email.test.js`. Expected: FAIL. Add the note in `sections()`, and
  `order_state` to the weekly query's `item` columns in `index.ts`. Expected: PASS.
- [ ] **Step 3: Alerts.** Failing SQL test: with only an alert on an in-stock `ask` title, `push_notify_tick()` queues no call;
  once the title is `order`, it queues one. Add `i.order_state = 'order'` to its alerts check, and
  `.eq('item.order_state', 'order')` to the `stock_alerts` query in `push-notify/index.ts`. Both are needed: the tick alone
  would keep calling a function that finds nothing. Expected: `ok`. The same two places leave these titles out of the "last day
  to change it" reminder: an `ask` line near its cutoff queues no call, and one call once it is `order`.
- [ ] **Step 4:** Run `npm test` and all SQL tests, then commit: `feat: weekly email and alerts respect titles the shop can't order`.

### Task 7: Staff confirm before adding one

**Files:**
- Create: `admin/unorderable.js`, `admin/unorderable.test.js`
- Modify: `admin/sections/customers.js`, `admin/sections/titles.js`, `admin/sections/reservations.js`

**Interfaces:**
- Consumes: `orderable` (Task 4); `unorderable` from `staff_pull_list_add` (Task 2).
- Produces: `confirmUnorderable(item, ask = (text) => confirm(text)) → boolean` in `admin/unorderable.js`: true at once when orderable; otherwise asks
  "We don’t order this from a distributor you use.\n\nAdd it anyway?".

- [ ] **Step 1: Write the failing test.** With a stand-in `ask`: an `order` item and one with no `order_state` return true and never
  ask; `ask` and `hide` items ask once with that exact text and return the answer, true or false. Run
  `node admin/unorderable.test.js`. Expected: FAIL, module not found. Write the module. Expected: PASS.
- [ ] **Step 2:** Use it before the call in the Customers screen's Add and All Covers, `addToPullList` in Titles, and the Re-order tab
  (customer or shelf). No means nothing is sent and the button works again. Add `order_state` to `ITEM_FIELDS`,
  `REORDER_ITEM` and any query whose item reaches `addToPullList`. Search results for these titles say "We don’t order
  this from a distributor you use." in their `.card__meta` line.
- [ ] **Step 3:** All Covers from an orderable cover leaves out the covers the shop can't order, and its message says so when
  `unorderable` is more than 0: "Added 1 title, left out 2 we don’t order from a distributor you use". From a cover the shop
  can't order, a yes to the question adds every cover, and the message has no such part.
- [ ] **Step 4:** Open `admin/smoke.html` (README, Admin smoke test). Expected: every screen loads. Run `npm test`, then commit: `feat(admin): confirm before adding a title the shop can't order`.

### Task 8: Prove it end to end

**Files:** none committed; a throwaway database, deleted afterwards.

- [ ] **Step 1:** On a scratch database with the rule on and about 12,000 made-up titles, set one distributor to Ask in store, then
  Don't show, then back to ordering, running `refresh_order_choices()` each time. Record in the PR description, for a guest, a
  customer holding an affected title, and staff:
  - what Pre-Orders, New Arrivals, search, a series page and a direct title link return;
  - that the held title stays on the list, with its note, and opens;
  - that a customer add from a page loaded before the change is refused with the Task 2 message;
  - that back on ordering, all of it is as before, and the next sweep adds what the follows missed.
- [ ] **Step 2:** Time the first page of Pre-Orders and the publisher filter as a signed-in customer with half the catalog
  hidden. Expected: no more than 20% over the same with nothing hidden.
- [ ] **Step 3:** Screenshots of a card, title details, the series page, the Follows list and My Pull List, at desktop and phone
  width, in the PR. Made-up titles only.

## Left for 2c

The settings themselves, the Can't Order tab, Title Info's table, the help articles and sample data. 2c's turn-off dialog must
also say that "Don't show" takes shelf copies off the site (decision 2).

Also for 2c:

- Keep `items.updated_at` still when only `order_state` changes. The home page's newest shelves sort by it, so turning a
  distributor off or on would reshuffle them.
- Apply the rule to each copied batch of new titles, so a new title from a distributor that is off is never orderable while it
  waits for the next hourly run.
- Decide whether My Pull List's estimated total leaves out Ask in store lines.
- The all-covers follow dialog counts main covers only, not every cover it would add.
- The turn-off dialog should say that titles past their cutoff that both distributors list stay with the distributor they
  moved to.

## Release (after review, by the owner)

1. Merge when no import is due. Each shop's database is updated before its site, and new columns and functions are extra, so
   an open page keeps working.
2. Check `demo`: Pre-Orders, a title's details, Follows and My Pull List look as before, and no title reads `ask` or `hide`.
3. After the next hourly copy and follow sweep, Recent Runs shows no failures.
4. Republish the design system (`tools/design-system/README.md`).

**Undo:** **Distributor rule → off** for a shop puts every title back to `order`, which switches all of this off.
