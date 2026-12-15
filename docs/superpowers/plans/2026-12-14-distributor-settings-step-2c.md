# Distributor Settings (Rollout Step 2c) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A shop owner chooses which distributors the shop orders from, and staff see and act on what can't be ordered.

**Architecture:** Owner-only database functions write the shop's choices, apply the rule in the same transaction and log the
change. The order functions leave out titles the shop can't order, and a new function lists them. The admin reads distributor
names and order from the database through one small module, `admin/distributors.js`.

**Tech Stack:** Postgres (Supabase) migrations, PL/pgSQL, plain ES modules, SQL tests via `tools/test-db.sh`, Node tests via
`npm test`.

**Spec:** `docs/superpowers/specs/2026-12-10-distributors-per-shop-design.md` (Rollout 2c; both amendments win). Mockups:
`docs/superpowers/mockups/distributors-shots/` 1 to 4.

Settings work only where the shop's **Distributor rule** switch is on: today, `demo`. Other shops see one sentence.

## Decisions for the owner's approval

The design leaves these open. Task 1 adds them to the design document.

1. **Distributors is its own tab in Shop Settings, and each change saves at once.** Titles move in the same second or two, so
   there is no Save button there.
2. **While a shop's rule is off, the tab says only "Distributor choices aren't turned on for this shop yet. Contact Pullwise to
   turn them on."** Choices that do nothing would mislead.
3. **A title the shop can't order leaves Store Order and Place Order**, so nobody orders it by mistake. Its reservations are in
   **Can't Order**. Titles already sent to a distributor stay in Place Order until they arrive.
4. **Can't Order has a Mark Ordered button per title**, for copies the shop gets another way. They then follow the usual path:
   Ordered, Received, Picked Up.
5. **Store copies on those titles are not ordered either.** The turn-off dialog says how many.
6. **My Pull List's estimated total leaves out Ask in store lines** not ordered yet, and says so.
7. **New shops start with the rule on.** Setup asks which distributors they use. Nothing can move, as they have no titles yet.
8. **Turning a distributor back on doesn't bring everything back.** A title that moved to another distributor, and whose cutoff
   at the first one has passed, stays where it is. The dialog says so.

## Global Constraints

- `npm test` passes before every commit; SQL changes also pass `PG_BIN=/opt/homebrew/bin tools/test-db.sh`.
- Migrations: 14-digit version newer than the newest on `main` (`20270511000000` today; renumber if needed), lower_snake
  name, policies call helpers as `(select public.is_staff())`. One that alters `items` locks it first, as `20270504000000` does.
- Start each replaced function from its current definition (`pg_get_functiondef` on a fully migrated scratch database), and
  keep its `security definer`, `search_path` and grants. New internal functions (`_name`) are revoked from
  `public, anon, authenticated`.
- **With every title on `order`, the order screens show the same rows and numbers as before.**
- Lock order: the `distributor_rule` row first, then titles. `catalog_apply` holds titles, so it never takes that row.
- Reservations are never removed or changed by a setting.
- Only overrides are stored. A missing row means the catalog default; **Use Default** deletes the override.
- Read `admin/style-guide.html` before any admin markup and update it in the same task. No inline `style`, tokens only, no bare
  colors. Headers and buttons use Title Case.
- Staff text, exactly: modes **We order from them**, **Show, ask in store**, **Don’t show**; tab **Can’t Order**.
- The repository and its Actions logs are public: no customer data, reservation counts, shop names or secrets.
- Commit messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. **Copies counted twice, or nowhere, after a distributor is turned off.** Every open copy is in exactly one of Place Order
   (or its "held" note) and Can't Order. Task 3.
2. **A setting saved while the hourly copy or a Mark Ordered is running.** One waits for the other; the result matches the last
   setting. Task 2.
3. **A distributor turned off by mistake and back on.** Every title without a passed cutoff returns to its code, price and dates,
   and the home page's newest shelves keep their order. Tasks 1 and 2.
4. **A save that fails or times out.** Nothing changed in the database, the control goes back to the saved value, and the error
   shows beside it. Task 5.
5. **Publisher names as the sheets spell them** (several spellings, `&`, quotes, blank). One row per publisher, shown safely;
   blank never listed. Tasks 2 and 5.

## Files

| File | Change |
|---|---|
| `supabase/migrations/20270512000000_rule_state_upkeep.sql` | `updated_at` stays still; new titles start in the right state |
| `supabase/migrations/20270513000000_distributor_settings.sql` | The owner's functions, the turn-off numbers, the history |
| `supabase/migrations/20270514000000_cant_order.sql` | Order functions leave unorderable titles out; Can't Order; a title's listings |
| `supabase/migrations/20270515000000_follow_preview_ask_covers.sql` | All-covers count |
| `admin/distributors.js` (new) | Names, order, wording; no DOM |
| `admin/sections/settings-distributors.js` (new) | The tab and the turn-off dialog |
| `admin/sections/cant-order.js` (new) | The Can't Order tab |
| `admin/sections/{settings,reservations,store-order,titles,staff}.js`, `admin/{filters,search,order-export}.js` | Use them |
| `js/discount.js`, `js/series-follow.js`, `js/pages/{account,series}.js` | Total, all-covers count, one-shot pages |
| `tools/{add-shop,shop-status}.mjs`, `.github/workflows/add-shop.yml`, `SETUP.md` | New shops; status email |
| `admin/help/`, `tools/help-capture/walkthroughs.mjs`, `js/demo-data.js`, `admin/smoke.js`, `admin/style-guide.html` | Help, samples, guide |

---

### Task 1: Titles keep their place and start in the right state

**Files:**
- Create: `supabase/migrations/20270512000000_rule_state_upkeep.sql`, `supabase/tests/rule_state_upkeep.test.sql`
- Modify: the design document (an amendment "2026-12-14, step 2c" with the eight decisions)

**Interfaces:**
- Produces: `_distributor_state(p_distributor text) returns text` (stable): `order` for null or `other`, or when the distributor
  is active and its mode is `order` or unset; `hide` when the shop's mode is `hide`; else `ask`.

- [ ] **Step 1: Write the failing test** (rule on, Lunar's mode `ask_in_store` written directly as the table owner). Assert:
  - `apply_order_choices()` that only changes `order_state` leaves every title's `updated_at`; one that moves a title to another
    distributor moves it; a normal title edit still moves it;
  - `catalog_apply` inserting a new Lunar title leaves it `ask` **before** any `refresh_order_choices()`; a PRH one is `order`;
    with Lunar on `hide` a new one is `hide`; with the rule off all are `order`;
  - a new Lunar title whose PRH listing then arrives is `order` with PRH after `refresh_order_choices()`;
  - `_distributor_state` for null, `other`, each mode, and a `closed` distributor without a setting (`ask`).
- [ ] **Step 2:** Run `PG_BIN=/opt/homebrew/bin tools/test-db.sh rule_state_upkeep`. Expected: FAIL.
- [ ] **Step 3: Write the migration.** Give `items_touch` its own function: it leaves `updated_at` alone when `order_state` changed
  and `distributor, sku, retail_price, foc_date, release_date` did not. Don't compare whole rows: generated columns are empty in
  a BEFORE trigger. In `catalog_apply`'s insert only, set `order_state` to `_distributor_state(<the distributor being inserted>)`
  when `v_rule`, else `order`; it reads the switch without locking it. Use the helper in `apply_order_choices` too, in place of
  its own `case`.
- [ ] **Step 4:** Run the test, then all SQL tests. Expected: all `ok`.
- [ ] **Step 5:** Add the amendment to the design document. Commit: `feat: new titles follow the shop's distributors from the start`.

### Task 2: The owner's settings in the database

**Files:**
- Create: `supabase/migrations/20270513000000_distributor_settings.sql`, `supabase/tests/distributor_settings.test.sql`,
  `supabase/tests/distributor_settings_sessions.test.sql` (copy the two-session pattern of `order_choices_sessions.test.sql`)

**Interfaces:**
- Consumes: `apply_order_choices()`, `publisher_key(text)`, `_distributor_state(text)`.
- Produces, all owner only (`42501`, `Owners only.`) and granted to `authenticated`:
  - `distributor_settings() returns jsonb`:
    `{ enabled, distributors: [{ key, name, status, titles, mode, set_mode, rank, set_rank }], publishers: [{ key, name,
    spellings: [], issues: { choice, default, set }, trades: { choice, default, set } }], last: { at, by } | null }`.
    `mode` and `rank` are in effect; `set_*` is the shop's own or null. Order: `rank`, `default_rank`, `key`, as the rule breaks
    ties; `other` left out. `choice` and `default` are a key, `ranked`, or `issues` (trades only); `set` is a boolean.
    `publishers` holds only those with a catalog default or a shop choice.
  - `distributor_publishers() returns table (key text, name text, titles int)`: every publisher in the shop's titles, by name.
    The name is the family, else the shortest spelling, as `analytics_publisher_demand` picks it.
  - `distributor_off_preview(p_distributor text) returns jsonb`: `{ titles, also: [{ name, titles }], also_total, only,
    customers, copies, store_copies, last_one }`.
  - `set_shop_distributor(p_distributor text, p_mode text)`, `set_shop_distributor_order(p_keys text[])`,
    `set_shop_publisher_choice(p_publisher text, p_format text, p_choice text)`: each returns `{ moved, settings }`, `settings`
    being `distributor_settings()`. A null mode or null keys, or choice `default`, removes the override.
  - `_title_sent(p_item bigint) returns boolean` (internal): not out yet, and the latest submission for some location has copies,
    read as `_title_locked` reads it. Copies marked ordered by hand don't count. The preview leaves these titles' reservations out.
  - History rows in `staff_audit`: `table_name` `distributor_settings`, `action` `update`, `summary`
    `[{ key, label, changed: { <mode|rank|issues|trades>: { from, to } } }]`, where an unset value is `default`.

- [ ] **Step 1: Write the failing test.** Titles: `Both` (Lunar and PRH), `Lunar Only` (reserved: 2 customers, 5 copies; 3 store
  copies saved), `Sent` (Lunar only, sent, 4 ordered copies), `Prh Only`, `DC Trade` (both; publisher `DC Black Label`).
  Assert:
  - a customer and a non-owner staff member are refused by every function; with the rule off, the three `set_*` raise
    `Distributor choices aren't turned on for this shop yet.` and write nothing, and `distributor_settings()` has `enabled: false`;
  - `distributor_off_preview('lunar')`: `titles` 4, `also` `[{"name": "PRH", "titles": 2}]`, `only` 2, `customers` 2, `copies` 5,
    `store_copies` 3 (`Sent` adds none), `last_one` false; with PRH already off, `last_one` true and `also` `[]`;
  - Lunar to `ask_in_store`: `Lunar Only` is `ask`, `DC Trade` (Lunar by default) moves to PRH, `Sent` keeps its distributor,
    reservations unchanged; then null: no row left in `shop_distributors`, and `DC Trade`'s distributor, code, price and dates are
    what they were. The same with `DC Trade`'s Lunar cutoff passed meanwhile and PRH's still ahead: it stays with PRH;
  - the order `{lunar,prh}` moves `Both` to Lunar; null restores it; keys that aren't exactly the distributors the shop orders
    from raise `The list of distributors changed. Refresh and try again.`;
  - `dc` trades to `prh` moves `DC Trade` only; `ranked` stores a null distributor; `default` deletes the row; an unknown
    publisher key (except to remove a stored choice), a `coming_soon` or unknown distributor, and a bad mode or format are refused;
  - publishers spelled `Dark Horse Comics`, `DARK HORSE` and `Dark Horse Manga` are one row `dark horse` named `Dark Horse`; a
    null or blank publisher isn't listed;
  - each change writes one history row with the right `from` and `to`; saving the value already stored writes none;
  - an error raised inside `apply_order_choices` leaves both the setting and the history as they were.
- [ ] **Step 2:** Run it. Expected: FAIL (functions missing).
- [ ] **Step 3: Write the sessions test.** Session A holds an uncommitted `refresh_order_choices()`; session B calls
  `set_shop_distributor('lunar', 'hide')`. B waits, then finishes with Lunar-only titles on `hide`. The same with A in
  `staff_mark_ordered`: the title it marked keeps its distributor.
- [ ] **Step 4: Write the migration.** Each `set_*` takes the `distributor_rule` row `for update` before reading or writing
  anything, then saves, logs and applies. A row whose mode and rank are both null is deleted. The preview works in one pass over
  `item_listings` (titles not hidden, not canceled, listing not withdrawn; `only` means no other usable distributor), never per
  title. Add `default` and `ranked` to `distributors_key_reserved`.
- [ ] **Step 5:** Run both tests, then all SQL tests. Expected: all `ok`.
- [ ] **Step 6: Time it** on 12,000 made-up titles with 5,000 Lunar-only: `set_shop_distributor('lunar','hide')` and back, the
  preview, and `distributor_settings()`. Expected: each save under 4 s and each read under 500 ms (signed-in calls stop at 8 s).
  If a save is slower, find what fires on an `order_state`-only update before going on. Put the numbers in the report.
- [ ] **Step 7:** Commit: `feat: database functions for a shop's distributor choices`.

### Task 3: Order numbers and the Can't Order list

**Files:**
- Create: `supabase/migrations/20270514000000_cant_order.sql`, `supabase/tests/cant_order.test.sql`

**Interfaces:**
- Consumes: `_title_sent(bigint)`, `distributor_off_preview(text)`.
- Produces:
  - `_order_waits(i public.items) returns boolean`: `order_state` isn't `order`, and not `_title_sent(i.id)`.
  - `staff_cant_order(p_location bigint default null) returns table (item_id bigint, title text, issue_number text, variant text,
    publisher text, release_date date, foc_date date, distributor text, customers int, copies int, line_ids bigint[])`, staff only,
    soonest release first. Open lines on titles that wait, plus open re-order lines on any title not `order`. Not canceled titles.
  - `staff_title_listings(p_item bigint) returns table (distributor text, name text, stock_code text, orders_here boolean,
    reason text)`, staff only. `reason` on the row orders go to: `rule_off`, `on_order`, `stays` (the rule picks another, but its
    cutoff has passed or its code is taken), `only`, `publisher`, `ranked`. On the others: `off`, `unlisted` (withdrawn),
    `next`, or null when the rule is off.

- [ ] **Step 1: Write the failing test.**
  - With every title on `order`, `staff_order_rows`, `staff_order_cutoffs` and `staff_line_summary` return exactly what they did
    before the migration (compare with the old bodies, created in `pg_temp`), on titles with open, ordered, arrived, held and
    store copies.
  - Lunar off. `Waits` (3 customer copies, 2 store copies saved): in no `staff_order_rows` or cutoff total, in
    `staff_cant_order` with 3 copies. `Sent` (4 sent, then 1 more open): in `staff_order_rows` with total 5, not in
    `staff_cant_order`. `Past` (out, its copies picked up): still in its past cutoff's rows.
  - **Every open copy is in exactly one place:** for customer lines that aren't re-orders, open customer
    copies in `staff_order_rows`, plus held copies (`counts_for_order` false) on titles that don't wait, plus `staff_cant_order`
    copies equals all open copies.
  - Marking one of two `Waits` lines ordered by hand leaves the other in `staff_cant_order`, and puts nothing new to order in
    `staff_order_rows`.
  - After `set_shop_distributor('lunar', 'ask_in_store')`, `staff_cant_order` holds the `copies` and `customers`
    `distributor_off_preview` gave. A location counts only its own lines. Customers are refused.
  - `staff_title_listings`: one title for each `reason`, and for every title in the file with the rule on and nothing on order or
    held, the `orders_here` row is the one `order_choices()` gives.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3: Write the migration.** In `_order_rows`, leave a waiting title out unless something was ever ordered for it (a
  submission line, or a customer or store copy ordered, arrived, received or picked up); for those, open customer copies and store
  copies not yet ordered count as 0. Ask `_order_waits` only for titles whose `order_state` isn't `order`. In
  `staff_order_cutoffs`, skip cutoffs left with no rows. In `staff_line_summary`, `open_copies` and `by_foc` leave waiting titles
  out; the money and top titles stay.
- [ ] **Step 4:** Run all SQL tests. Expected: all `ok`. Time `staff_order_cutoffs('all')` with 5,000 titles on `ask`: no more
  than 20% slower than with all on `order`.
- [ ] **Step 5:** Commit: `feat: titles a shop can't order leave the order lists`.

### Task 4: Distributor names and order from the database

**Files:**
- Create: `admin/distributors.js`, `admin/distributors.test.js`
- Modify: `admin/sections/store-order.js`, `admin/sections/reservations.js`, `admin/order-export.js` and its test

**Interfaces:**
- Produces:
  - `loadDistributors(sb): Promise<{ enabled: boolean, list: Dist[] }>` from `distributors`, `shop_distributors` and
    `distributor_rule`; `Dist = { key, name, status, mode, rank, used }`. `enabled` is the shop's rule switch.
  - `arrangeDistributors(rows, overrides, enabled): Dist[]`: rule on: by rank, then default rank, then key. Rule off: Lunar, PRH,
    then the rest by name, all active ones `used`, as today. `other` is always last and `used`.
  - `distributorName(dists, key): string` (`Unassigned` for null or an unknown key).
  - `generalGroups(rows, names, order = [])`: `order` is a list of keys; titles with no distributor come last.

- [ ] **Step 1: Write the failing tests:** rule off gives `['lunar','prh','other']`; rule on with default ranks gives
  `['prh','lunar','other']`; Lunar `hide` gives `used: false`; a third distributor, `sands`, shows its name; `coming_soon` and
  `closed` aren't used; `generalGroups` follows `order`.
- [ ] **Step 2:** Run `node admin/distributors.test.js`. Expected: FAIL. Implement. Expected: PASS.
- [ ] **Step 3: Store Order.** List the `used` distributors plus Other, and open on the first. A remembered one no longer used is
  ignored. If none but Other is used, it opens on Other.
- [ ] **Step 4: Place Order and Re-order.** Replace the fixed `DISTRIBUTORS` and `distributorName`. Both lists keep offering the
  distributors that have titles there, so a title already sent can still be followed up. Keep `FILE_DISTS`: those two have files of
  their own. In Re-order, an open title the shop can't order keeps its row with a `Can’t order` pill, and is left out of the CSV,
  the PDF and Mark Ordered.
- [ ] **Step 5:** Run `npm test` and open `admin/smoke.html` on a local server: all screens pass except `backup`, which fails on
  localhost by design. Commit: `feat: order screens list the distributors the shop uses`.

### Task 5: Shop Settings → Distributors

**Files:**
- Create: `admin/sections/settings-distributors.js`
- Modify: `admin/sections/settings.js`, `admin/sections/staff.js`, `admin/distributors.js` and its test, `admin/admin.css`,
  `admin/style-guide.html`, `admin/smoke.js`

**Interfaces:**
- Consumes: Task 2's functions.
- Produces: `mountDistributors(pane, { sb })`; in `admin/distributors.js`: `MODE_LABELS`, `changeText(row): string[]` (a history
  row in words) and `offSummary(preview, name): [label, text][]` (the dialog's lines).

- [ ] **Step 1: Write the failing tests** for the pure parts:
  - `changeText` gives `Lunar: We order from them (default) → Show, ask in store`, `DC trades: Lunar (default) → PRH`, and
    `Order: PRH, Lunar (default) → Lunar, PRH`;
  - `offSummary` for Lunar: `Lunar titles` / `3,290`; `Also at PRH` / `412 stay orderable through PRH`; `Lunar only` /
    `2,878 can no longer be added or followed`; `Already reserved` / `23 customers, 61 copies on Lunar-only titles`;
    `Store copies` / `12 already entered won’t be ordered`. Lines with 0 reserved or store copies are left out; 1 is singular.
- [ ] **Step 2:** Run. Expected: FAIL. Implement. Expected: PASS.
- [ ] **Step 3: Build the tab** (screenshot 1), outside the `<form>`, with Save Settings hidden while it shows. It loads when first
  opened. With `enabled: false` it shows only decision 2's sentence. Otherwise one static fold, **Distributors**, with:
  - the distributor table: name, titles, and a select whose first option is `Default: We order from them`. `coming_soon` shows
    `Coming soon` and no select;
  - **When More Than One Carries a Book**: the ranked list of the ones the shop orders from, with up and down buttons labeled
    `Move PRH down`; focus stays on the moved row. `Default order` or a **Use Default** button;
  - **Publisher Choices**: the publisher with up to three other spellings (`includes DC Black Label`), Issues From and Trades From, with `Default: Lunar`, `Default: Same as issues`, `First in my list
    above`, and each distributor the shop orders from; one it no longer uses shows as `Lunar (not used)`. A changed one has a
    `Changed` pill, and its row **Use Default**. **Add a Publisher** is a select filled by `distributor_publishers()`;
  - one hint: `Distributors set different cutoffs for the same book. PRH often closes a week earlier than Lunar, or gives no
    cutoff at all; those titles are under No Cutoff on Place Order.`;
  - `Last changed by … on …` and **All Changes**, a dialog listing the history newest first, 50 at a time.
- [ ] **Step 4: Saving.** Each control saves on change, the tab's controls are disabled meanwhile, and a `role="status"` line
  says `Saved. 412 titles moved to another distributor.` (or `Saved.`). On an error the control returns to the saved value and the
  message shows beside it.
- [ ] **Step 5: The turn-off dialog** (screenshot 2) opens for any choice but ordering from them, before saving; Cancel and Escape
  put the select back. Heading `Stop Ordering from Lunar?`, or `Change What Customers See?` when it is already off. It has the
  `offSummary` lines, the two radios with the picked one chosen, and this text:
  - under Don't show: `This also takes copies already on your shelf off the website.`;
  - `Existing reservations stay on customers’ lists. They’re under Ordering → Can’t Order, so you can call customers or order
    elsewhere. Titles already sent to Lunar stay on order.`;
  - `If you turn Lunar back on later, titles whose Lunar cutoff has passed stay with the distributor they moved to.`;
  - when `last_one`: `You won’t be ordering from any distributor. Customers can’t reserve any Lunar or PRH title online.` and a
    required checkbox `I understand` before the red button works.
- [ ] **Step 6:** Staff → Change Log gets `distributor_settings: 'Distributors'`. Add the ranked list, the choices table and the
  `Changed` pill to the style guide. Add smoke data for `distributor_settings` (one changed choice) and the preview.
- [ ] **Step 7: Check it in the browser** with made-up data at 375 px and 1280 px, light and dark, keyboard only: each control, the
  dialog, the last-distributor case, a failed save, a publisher named `R&D "Press" <b>`, and the rule-off sentence. Run `npm test`.
- [ ] **Step 8:** Commit: `feat: Shop Settings → Distributors`.

### Task 6: Ordering → Can't Order

**Files:**
- Create: `admin/sections/cant-order.js`
- Modify: `admin/sections/reservations.js`, `admin/sections/titles.js` (export `showWhoOrdered(ctx, itemId)` the way
  `showTitleInfo` is), `admin/smoke.js`, `admin/style-guide.html` if a piece is new

**Interfaces:**
- Consumes: `staff_cant_order`, `staff_set_line_status(p_ids, p_status, p_from)`, `loadDistributors`.
- Produces: `renderCantOrder(body, { sb, location })`.

- [ ] **Step 1: Build the tab** (screenshot 3), last in the row, shown only while the rule is on, with the number of titles as its
  count. Columns: Title (cover and `out Jan 14` underneath), Was From, Customers, Copies, then **Who Ordered** and **Mark
  Ordered**. It follows the Location picker and is remembered like the other tabs. Empty: `Every reserved title can be ordered
  from a distributor you use.`
- [ ] **Step 2: Mark Ordered** asks `Mark 7 copies of Starfall Rangers #4 as ordered? Do this once you’ve ordered them another
  way.`, then calls `staff_set_line_status(line_ids, 'ordered', ['open'])`. If it returns fewer than asked, say `5 marked. 2 are
  on hold: the customer is paused or waiting for approval.` and reload.
- [ ] **Step 3:** Place Order's note about copies on hold (`loadHeld`) leaves out the lines in `staff_cant_order`'s `line_ids`, so
  no copy is counted in both.
- [ ] **Step 4:** If the remembered tab isn't shown any more (rule off), open Reservations.
- [ ] **Step 5:** Add smoke data (two titles). Check in the browser at 375 px and 1280 px, then run `npm test`.
  Commit: `feat: Can't Order tab`.

### Task 7: Titles show and find every distributor's code

**Files:**
- Modify: `admin/filters.js` and its test, `admin/search.js`, `admin/sections/{titles,reservations}.js`, `admin/distributors.js`
  and its test, `admin/style-guide.html` (Title Info)

**Interfaces:**
- Consumes: `staff_title_listings`.
- Produces: `titleFilter(q, { codes, ids = [] })` (adds `id.in.(1,2)`); `listingIds(sb, q): Promise<number[]>` in
  `admin/filters.js`; `orderReason(row, { publisher, trades, first }): string` in `admin/distributors.js`.

- [ ] **Step 1: Write the failing tests:**
  - `titleFilter('1125DC0412', { codes: true, ids: [4, 9] })` ends with `id.in.(4,9)`; with no ids it is unchanged;
  - `listingIds` asks nothing for text under 4 characters or without a digit, else `stock_code ilike %…%`, at most 100, and
    returns `[]` if the query fails, so the ordinary search still works;
  - `orderReason`: `DC trades → Lunar` (`publisher`), `First in your order` (`ranked`), `The only one you use that lists it`
    (`only`), `Copies are on order` (`on_order`), `PRH’s cutoff has passed` (`stays`), `Next if Lunar stops listing it` (`next`),
    `You don’t order from them` (`off`), `No longer lists it` (`unlisted`).
- [ ] **Step 2:** Run. Expected: FAIL. Implement. Expected: PASS.
- [ ] **Step 3:** Use `listingIds` in the Titles list, the header search and Re-order's search. Titles works the ids out once per
  search, before paging. A late answer to an older search is dropped.
- [ ] **Step 4: Title Info** (screenshot 4): a **Distributors** table between the title and More, with Distributor, Code and Orders;
  `Orders go here` pill plus the reason. None for a title with no listing. With the rule off, the table has no reasons.
- [ ] **Step 5:** The Source line and Title edit's "Imported from …" note name distributors from the registry, and every one that
  lists the title. In the titles export, replace the ComicStore comment with one saying Distributor and SKU are the chosen
  listing's; the columns already hold it.
- [ ] **Step 6:** Check Title Info and a search by the other distributor's code in the browser. Run `npm test`. Commit:
  `feat: titles show and find every distributor's code`.

### Task 8: Storefront leftovers

**Files:**
- Create: `supabase/migrations/20270515000000_follow_preview_ask_covers.sql`
- Modify: `supabase/tests/follows_skip_unorderable.test.sql`, `js/discount.js`, `js/series-follow.js` and their tests,
  `js/pages/account.js`, `js/pages/series.js`, and every caller of `askText` and `staffAskText`

**Interfaces:**
- Produces: `series_follow_preview` also returns `ask_covers`: open covers the shop can't order, over all open issues, ratio
  covers and reprints left out. `seriesListed(items): string` in `js/series-follow.js`.

- [ ] **Step 1: Write the failing tests:**
  - SQL: an issue with covers A (`order`), B and C (`ask`), and an issue whose only cover is `hide`: `ask` 1, `ask_covers` 3;
  - `askText` for an all-covers follow: `3 more open covers: ask in store.`; main cover: unchanged. `staffAskText` likewise.
    `ask_covers` missing (old database): uses `ask`;
  - `totals`: an open line whose title is `ask` or `hide` isn't added; the same title `ordered` or `arrived` is;
  - `seriesListed`: issues 1, 1 and 2 → `2 issues listed`; two titles without a number → `2 titles listed`; one → `1 title
    listed`; none → `''`.
- [ ] **Step 2:** Run them. Expected: FAIL. Implement. Expected: PASS.
- [ ] **Step 3:** My Pull List's price note adds `Ask in store titles aren’t counted.` only when there is such a line. The series
  page says `Just announced: no issues are listed yet` only when nothing is listed.
- [ ] **Step 4:** Check in the browser with sample data: a one-shot's series page, and My Pull List with one Ask in store line.
  Run `npm test` and the SQL test. Commit: `fix: one-shot series pages, and totals without Ask in store titles`.

### Task 9: New shops choose their distributors

**Files:**
- Modify: `tools/add-shop.mjs`, `tools/shop-status.mjs` and their tests, `.github/workflows/add-shop.yml`, `SETUP.md`

**Interfaces:**
- Produces: `--distributors lunar,prh` (required unless `--catalog`), `--other-titles ask|hide` (default `ask`);
  `distributorsSql(o): string`.

- [ ] **Step 1: Write the failing tests:** without `--distributors` the error lists it; `--catalog` doesn't need it and runs no
  distributor SQL; spaces or commas both separate keys. On a scratch database, `distributorsSql({ distributors: ['prh'] })` stores
  one row (`lunar`, `ask_in_store`) and turns the rule on; with both named it stores none and turns the rule on; run again after
  the owner changed a setting, or once the shop has any catalog title, it changes nothing; an unknown or `coming_soon` key raises
  `Unknown distributor`.
- [ ] **Step 2:** Run. Expected: FAIL. Implement as part of step 5 (Shop Settings), before the functions are deployed, so nothing
  has been copied. Expected: PASS.
- [ ] **Step 3:** The workflow gets two inputs: `distributors` (required, default `lunar prh`) and `other_titles` (choice). Pass
  them through `env`, never inside the script text. Update `SETUP.md`.
- [ ] **Step 4:** The status email's rule line adds what the owner changed: `on; Lunar: ask in store`. Test it.
- [ ] **Step 5:** Run `npm test`. Commit: `feat: new shops say which distributors they order from`.

### Task 10: Help, sample data, and the whole thing end to end

**Files:**
- Modify: `admin/help/articles/{settings,place-order,ordering,receiving,titles,import}.js`, `admin/help/topics.js`,
  `tools/help-capture/walkthroughs.mjs`, `js/demo-data.js`

- [ ] **Step 1: Help.** Settings gets **Distributors** (the three choices, the order, publisher choices, who can change them, where
  the history is). Place Order and Ordering explain Can't Order and that those titles aren't in the totals. Receiving says copies
  marked there show in Received. Titles and Import explain that a title can have several distributors and how the one for orders is
  chosen. Plain words, no database terms.
- [ ] **Step 2:** Walkthroughs: a step with a screenshot for the settings tab and for Can't Order, marked `optional` where the shop
  has the rule off. Sample data: one open pre-order with `order_state: 'ask'`.
- [ ] **Step 3: End to end** on a scratch database with 12,000 made-up titles, rule on, as an owner and a customer: turn Lunar
  off, check the storefront, Place Order, Can't Order and Title Info; run the hourly copy with new Lunar titles; mark one ordered;
  turn Lunar back on. Expected: preview and Can't Order agree, no reservation changed, every title without a passed cutoff is back
  as it was, and a second hourly run writes nothing.
- [ ] **Step 4:** Run `npm test`, `tools/check-migrations.js`, all SQL tests and the admin smoke test. Commit:
  `docs: help and sample data for distributor settings`.

## Left for later

- **2d:** the catalog's Distributors screen, the reach of a default change, and the note to shops it moves.
- **Step 3:** closing a distributor (banner, dialog), withdrawn listings, publisher-moved notes. `unlisted` can't appear until then.

## Release (after review, by the owner)

1. Merge when no import is due. Each shop's database is updated before its site. Until its rule is on, a shop sees only the new
   tab's one sentence.
2. On `demo`, with the owner's OK: set Lunar to Show, ask in store. Check the storefront, Can't Order and Place Order, then Use
   Default. Check the history shows both changes.
3. After the next hourly copy, Recent Runs shows no failures.
4. Rebuild and republish the design system; capture the two new help screenshots.
5. Switch on other shops one at a time, each previewed and approved first.

**Undo:** **Distributor rule → off** for a shop puts every title back to `order`. Its choices are kept for when it goes on again.
