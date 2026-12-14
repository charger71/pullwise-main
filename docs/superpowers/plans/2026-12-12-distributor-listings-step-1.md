# Distributor Listings (Rollout Step 1) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every title can carry one listing per distributor (code, price, dates), written by the importers, kept by
the hourly PRH update, and copied to every shop, while ordering stays exactly as it is today. The new table and the new
title facts (page count, rating, series type and so on) use COMET's field names from the start.

**Architecture:** A new `item_listings` table sits beside `items`. A trigger keeps each title's current
`items.distributor`/`items.sku` mirrored as a listing, so every existing write path (imports, Title edit,
`catalog_apply()`) fills listings without change. The catalog importers additionally write the listings they used to
throw away (a book another distributor already brought in), the PRH update writes PRH's dates to the PRH listing, and
`catalog-sync` copies listings to shops as their own stream. Facts about the book itself that the sheets already send
and we drop today go in new nullable columns on `items`. Nothing reads listings or the new facts yet: orders, storefront
and exports still use `items.distributor`/`items.sku` until step 2.

**Tech Stack:** Postgres (Supabase) migrations and PL/pgSQL, plain ES modules (Node tests via `node file.test.js`),
Deno Edge Functions, SQL tests via `tools/test-db.sh`.

**Spec:** `docs/superpowers/specs/2026-12-10-distributors-per-shop-design.md` (sections Data, Rollout step 1, "Code
that must change with it", "Turning it back off"), and `docs/superpowers/specs/2026-12-13-comet-catalog-format.md`
(COMET names, value mappings, and what waits).

**Later plans:** step 2 (defaults, shop overrides and the rule) and step 3 (closing and moves) get their own plans
once this ships, because they build on what this step stores.

## Global Constraints

- `npm test` passes before every commit; SQL changes also pass `tools/test-db.sh` (needs Postgres 15+
  binaries).
- Migrations: 14-digit version, lower_snake name, newer than `20270427000000`; never update/delete `pages`, `faqs` or
  `settings` (`tools/check-migrations.js`); policies call helpers as `(select public.is_staff())`.
- Every shop runs every migration (canary `demo` first). Each migration here must be safe on a shop and on the catalog,
  and must not change what any shop orders.
- `items.distributor` and `items.sku` are not changed by this step except where they already change today
  (`takesOver()`, `catalog_apply()` following the catalog).
- Writes that change nothing must not bump `item_listings.updated_at`: shops copy every listing whose `updated_at` moved.
- `last_seen_on` never bumps `updated_at` and is not copied to shops.
- New columns use COMET's names in snake_case (`stock_code`, `price_usd`, `on_sale_date`). No existing column is renamed,
  so `items.sku` ↔ `item_listings.stock_code`, `items.retail_price` ↔ `price_usd`, `items.release_date` ↔ `on_sale_date`.
- What a distributor decides (code, price, dates, sale status, its wording of the title) goes on `item_listings`; what is
  true of the book whoever sells it goes on `items`.
- A source that has no value for a new field leaves the stored one alone (`undefined`, never `null`).
- `items.publisher` and `items.mature` keep their meaning: they drive Always Skip rules and the storefront.
- Commit messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Work on a branch in a worktree
  (other sessions share this checkout).

## Review Focus

1. **The daily import re-sending the same cross-distributor book** (it is not stored under that distributor, so
   `withoutUnchanged` never filters it) must leave `updated_at` alone, or every shop recopies it daily. Pinned in Task 1
   (`unchanged upsert keeps updated_at`) and Task 4.
2. **A shop's own title already holding the same distributor code as a catalog listing for another title** must keep
   its listing; the catalog's is skipped, not moved. Pinned in Task 5.
3. **A shop's function updated before the catalog's database has `item_listings`** (one deploy migrates shops one
   by one) must skip the listings stream quietly, not fail the hourly copy. Pinned in Task 5.
4. **Lunar taking over a DC title** must keep PRH's listing (today PRH's code is lost). Pinned in Task 1.
5. **A sent order line for a title with no SKU** (hand-added, Other) must still be saved, with a null code.
   Pinned in Task 2.
6. **Restoring a backup in Replace mode** puts titles back before their listings: the mirror must not create them first,
   or the restore stops on a duplicate. A backup from before listings existed must end with listings too. Pinned in
   Task 5.
7. **A shop asking the catalog for the new title columns before the catalog has them** must still copy titles. The canary
   deploys first, so this happens on every release of this kind. Pinned in Task 7.
8. **A rating or format we don't recognise** must be kept as the source wrote it, not dropped and not fail the import.
   Pinned in Task 6.

---

### Task 1: Listings table, registry and mirror trigger

**Files:**
- Create: `supabase/migrations/20270428000000_item_listings.sql`
- Test: `supabase/tests/item_listings.test.sql`

**Interfaces:**
- Produces:
  - `public.distributors (key text primary key, name text not null, status text not null check (status in ('active','coming_soon','closed')) default 'active', closed_on date)`, seeded `('lunar','Lunar')`, `('prh','PRH')`, `('other','Other')` with `on conflict do nothing`.
  - `public.item_listings (id bigint identity primary key, item_id bigint not null references items on delete cascade, distributor text not null references distributors(key), stock_code text not null, full_title text, price_usd numeric, initial_order_date date, foc_date date, on_sale_date date, sales_status_code text, last_seen_on date, withdrawn_on date, updated_at timestamptz not null default now(), unique (distributor, stock_code))`; indexes on `(item_id)` and `(updated_at, id)`.
  - Trigger `item_listings_touch` (before update): sets `updated_at = now()` only when any column other than `last_seen_on` and `updated_at` is distinct from the old row.
  - Trigger `items_mirror_listing` (after insert or update of `distributor, sku, price, retail_price, foc_date, release_date` on `items`; `price` because `items_effective_price` turns a `price`-only update into a `retail_price` change): when `distributor` and `sku` are both non-null, `insert … on conflict (distributor, stock_code) do update set price_usd, foc_date, on_sale_date where item_listings.item_id = excluded.item_id` (from `items.sku`, `retail_price`, `foc_date`, `release_date`). Never deletes a listing. Does nothing while `current_setting('app.restoring', true) = 'on'` (set by `restore_apply_all()`). Its function is security definer, so any path that may change a title also keeps its listing.
  - `public.record_listings(p_distributor text, p_rows jsonb, p_on date) returns int` (listings matched), security definer, execute revoked from `public, anon, authenticated` (service role only). `p_rows` is an array of `{stock_code, full_title, initial_order_date, sales_status_code}`. For each listing matched by `(p_distributor, stock_code)`: `last_seen_on = p_on`, and each other field takes the row's value when it has one (`coalesce(new, stored)`). Rows with no listing are ignored.
  - `public.fill_item_listings() returns int` (listings added), service role only: one listing per item with non-null `distributor` and `sku`, `on conflict do nothing`.
  - RLS: select for `anon, authenticated` using `exists (select 1 from public.items i where i.id = item_id)` (items' own policies decide visibility); insert/update/delete for staff, `(select public.is_staff())`. `distributors`: select for everyone, no write policies.
  - Backfill in the migration: `select public.fill_item_listings()`. `comment on column` gives each COMET column its exact COMET name (`StockCode`, `FullTitle`, `PriceUSD`, `InitialOrderDate`, `FOCDate`, `OnSaleDate`, `SalesStatusCode`).

- [ ] **Step 1: Write the failing SQL test** `supabase/tests/item_listings.test.sql` (header and `begin … rollback` like `canceled_titles.test.sql`). `now()` doesn't move inside a transaction, so set `updated_at` to an old time before each "bumps" or "leaves" check, with `item_listings_touch` disabled for that statement. Assertions, each with its own message:
  - inserting an item `('lunar','L1', retail 3.99, foc d1, release d2)` creates exactly one listing with those values;
  - updating the item's `release_date` updates the listing's `on_sale_date` and bumps its `updated_at`;
  - `unchanged upsert keeps updated_at`: `insert into item_listings … on conflict (distributor, stock_code) do update` with identical values leaves `updated_at` as it was;
  - `record_listings('lunar', '[{"stock_code":"L1"},{"stock_code":"NOPE"}]', d)` returns 1, sets `last_seen_on = d`, leaves `updated_at`;
  - the same call with `"full_title":"BATMAN #1 CVR A"` and `"initial_order_date":"2026-10-22"` stores both and bumps `updated_at`; a later row without them leaves both stored;
  - with `set_config('app.restoring', 'on', true)`, inserting an item creates no listing; `fill_item_listings()` then returns 1;
  - takeover keeps PRH: item `('prh','P1')` then `update items set distributor='lunar', sku='L9'` → listings `prh/P1` and `lunar/L9` both exist on the item;
  - a listing is never moved to another title: insert a listing `('prh','P5')` directly on item A (as the catalog copy will), then give item B `distributor='prh', sku='P5'`; the listing's `item_id` is still A and no error is raised;
  - an item with `sku` null creates no listing.
- [ ] **Step 2: Run it and see it fail**
  Run: `tools/test-db.sh item_listings` — Expected: `FAIL item_listings.test.sql` (relation `item_listings` does not exist).
- [ ] **Step 3: Write the migration** with the objects in Interfaces, a header comment in the house style (what, why, link to the spec), and `comment on table` for both tables.
- [ ] **Step 4: Run the SQL tests and the repo tests**
  Run: `tools/test-db.sh` — Expected: every line `ok`. Run: `npm test` — Expected: exit 0.
- [ ] **Step 5: Commit** — `git add supabase/migrations/20270428000000_item_listings.sql supabase/tests/item_listings.test.sql && git commit -m "Distributor listings: table, registry, mirror of each title's listing"`

### Task 2: Sent order lines keep their code

**Files:**
- Create: `supabase/migrations/20270429000000_sent_line_codes.sql`
- Test: `supabase/tests/sent_line_codes.test.sql`

**Interfaces:**
- Consumes: nothing from Task 1.
- Produces: `order_submission_lines.stock_code text` (nullable); before-insert trigger `order_submission_lines_stock_code` filling it from `items.sku` when null; backfill of existing lines from `items.sku`. `staff_mark_ordered` and `staff_set_submitted` are not edited (the trigger covers both).

- [ ] **Step 1: Write the failing SQL test**: an item `('lunar','S1')` with one open reservation in a cutoff; call `staff_set_submitted(item, 3, null, null)` as an owner (set up as in `canceled_titles.test.sql`); assert the new line's `stock_code = 'S1'`; change the item's sku to `'S2'`; assert the line still says `'S1'`; an item with null sku gets a line with null `stock_code` and no error.
- [ ] **Step 2: Run it and see it fail** — `tools/test-db.sh sent_line_codes` → FAIL (column `stock_code` does not exist).
- [ ] **Step 3: Write the migration** (column, trigger function, trigger, backfill `update order_submission_lines l set stock_code = i.sku from items i where i.id = l.item_id and l.stock_code is null`, `comment on column`).
- [ ] **Step 4: Run** `tools/test-db.sh` and `npm test` — all ok.
- [ ] **Step 5: Commit** — `git commit -m "Sent order lines record the code they were sent under"`

### Task 3: The hourly PRH update writes the PRH listing

**Files:**
- Create: `supabase/migrations/20270430000000_prh_sync_listings.sql`
- Modify: `supabase/functions/prh-sync/rules.js`, `supabase/functions/prh-sync/index.ts`
- Test: `supabase/functions/prh-sync/rules.test.js`, `supabase/tests/prh_sync_listings.test.sql`

**Interfaces:**
- Consumes: `item_listings` (Task 1).
- Produces:
  - `prh_sync_titles(p_limit int)`, a new function that `index.ts` calls instead of `prh_sync_batch`, returns `(id bigint, upc text, isbn text, description text, creators text, retail_price numeric, foc_date date, release_date date, title_is_prh boolean)`. `prh_sync_batch` stays as it is: the old `index.ts` writes everything it gets to the title, so if it ever runs against the new list (between the database and function deploys, or after a code revert) it would put PRH's dates on Lunar's titles. Picks titles whose `distributor = 'prh'` **or** that have a PRH listing with `withdrawn_on is null`; same date/`checked_at` windows as today. The columns keep the `items` names, because `changes()` compares by them. For a title that isn't PRH's, they come from its PRH listing (`price_usd` as `retail_price`, `foc_date`, `on_sale_date` as `release_date`) (one row per title: `distinct on (i.id)`, lowest listing id). Its `isbn` and `upc` also come from that listing's `stock_code` (13 digits starting 978 or 979 → `isbn`, else `upc`; the other null), because Lunar's takeover may have replaced the title's own. Execute stays service-role only.
  - `splitPatch(patch: object, titleIsPrh: boolean) → { item: object, listing: object }` in `rules.js`: PRH title → `{ item: patch, listing: {} }` (the Task 1 trigger mirrors the listing); otherwise `release_date`, `foc_date`, `retail_price` go to `listing` as `on_sale_date`, `foc_date`, `price_usd`, and `description`, `creators` to `item`.
  - `index.ts`: update `items` with `item` when non-empty; update `item_listings` with `listing` `where item_id = id and distributor = 'prh' and stock_code = coalesce(isbn, upc) and withdrawn_on is null` when non-empty (a title can have two PRH listings; only the one looked up is written). The `items` update for a PRH title also filters `distributor = 'prh'`, in case Lunar took it over during the run; count `updated` once per title if either changed.

- [ ] **Step 1: Write failing tests**: in `rules.test.js`, `splitPatch({ release_date: 'a', foc_date: 'b', retail_price: 5, description: 'd', creators: 'c' }, false)` deep-equals `{ item: { description: 'd', creators: 'c' }, listing: { on_sale_date: 'a', foc_date: 'b', price_usd: 5 } }`; with `true` it deep-equals `{ item: <same patch>, listing: {} }`; `splitPatch({}, false)` → `{ item: {}, listing: {} }`. In `prh_sync_listings.test.sql`: a Lunar title with no ISBN and a PRH listing (stock code `9781302950000`, dates differing from the title's) is returned with `title_is_prh = false`, the listing's dates, `isbn = '9781302950000'` and `upc` null; a PRH title is returned with `true` and its own dates; a title whose PRH listing is withdrawn is not returned.
- [ ] **Step 2: Run them and see them fail** — `node supabase/functions/prh-sync/rules.test.js` (splitPatch is not exported); `tools/test-db.sh prh_sync_listings` (column `title_is_prh` does not exist).
- [ ] **Step 3: Implement** the migration, `splitPatch`, and the two writes in `index.ts`. Keep the existing `prh_titles` upsert as is.
- [ ] **Step 4: Run** `node supabase/functions/prh-sync/rules.test.js`, `tools/test-db.sh`, `npm test` — all pass.
- [ ] **Step 5: Commit** — `git commit -m "prh-sync keeps PRH listings current, not only PRH titles"`

### Task 4: Imports keep the listing of a book another distributor brought in

**Files:**
- Modify: `js/import/apply.js`, `js/import/left-out.js`, `tools/lunar-auto-import.mjs`, `tools/prh-auto-import.mjs`
- Test: `js/import/apply.test.js`, `js/import/left-out.test.js`

**Interfaces:**
- Consumes: `item_listings` and `record_listings` (Task 1).
- Produces:
  - `planImport` returns, besides today's fields, `listings: object[]`: unseen sheet rows whose UPC/ISBN holder is a **stored** title (`holder.id` set) **under another distributor** and that `takesOver()` doesn't claim. Each is the sheet row plus `existingTitle`. Those rows no longer appear in `duplicates`. `duplicates` keeps holders that are in the same sheet or under the same distributor.
  - `applyImport` upserts, for each of `listings`, `{ item_id: existingTitle.id, distributor, stock_code: sku, price_usd: price, foc_date, on_sale_date: release_date, last_seen_on: opts.today }` into `item_listings` with `onConflict: 'distributor,stock_code'`, in batches of 100, leaving out fields the sheet doesn't have (undefined) and grouping rows by column set the way the `items` upsert already does, so a missing price or date never blanks the stored one, and never writes `items` for them. Summary gains `listed: number` and `listedTitles: string[]` (`"${sku} ${titleName} (on ${existingTitle.distributor.toUpperCase()} title)"`).
  - `recordListings(sb, distributor: string, items: object[], on: string) → Promise<number>`: calls `sb.rpc('record_listings', { p_distributor, p_rows, p_on })` in chunks of 500 and returns the sum. Each row is `{ stock_code: i.sku, full_title: i.full_title, initial_order_date: i.initial_order_date, sales_status_code: i.sales_status_code }` without the undefined ones (the parsers fill them from Task 6 on).
  - `REASONS.duplicate` becomes `'Same UPC or ISBN as another title'` (only same-distributor duplicates remain).
  - `lunar-auto-import.mjs`: after each sheet's `applyImport` succeeds (not on dry runs), `recordListings(sb, 'lunar', parsed.items, today)` with the sheet's full parsed list (before `withoutUnchanged`); the sheet's line in the run log gains `, ${result.listed} listed on another distributor's title` when non-zero. `prh-auto-import.mjs`: the same once per run with `'prh'` and every parsed record (parse once, keep the full list before `withoutUnchanged`).
  - Sheets stored under `other` (generic spreadsheets, Funko lists) never make a listing: `other` isn't a distributor anyone orders from, and those rows' codes are often a UPC or made from the title. Their rows with a UPC or ISBN already on a title stay `duplicates`, as before. A Lunar or PRH row whose code is on an `other` title does become a listing.

- [ ] **Step 1: Write failing tests** in `apply.test.js` with the existing `fakeClient` (extend it: record `from('item_listings').upsert` batches separately and record `rpc(name, args)` calls, returning `{ data: args.p_rows.length, error: null }`):
  - a PRH sheet row whose ISBN is on stored Lunar title id 7 (Marvel, so no takeover) → `plan.listings.length === 1`, `plan.duplicates.length === 0`; `applyImport` writes one `item_listings` row `{ item_id: 7, distributor: 'prh', stock_code, last_seen_on: today, … }` and no `items` insert, upsert or update for it; `result.listed === 1`;
  - a PRH row whose UPC is on another stored **PRH** title stays in `duplicates` (the X-Men variant case) and writes no listing;
  - a Lunar DC row whose ISBN is on a stored PRH DC title is still a takeover, not a listing;
  - two PRH listing rows, one without `foc_date`: the row without it is upserted with no `foc_date` key;
  - `recordListings(fake, 'lunar', 1200 items, '2026-12-12')` makes 3 rpc calls and returns 1200; an item `{ sku: 'L1', full_title: 'X #1' }` is sent as exactly `{ stock_code: 'L1', full_title: 'X #1' }`.
  In `left-out.test.js`, update the expected reason text to `'Same UPC or ISBN as another title'`.
- [ ] **Step 2: Run and see them fail** — `node js/import/apply.test.js` → assertion on `plan.listings` (undefined).
- [ ] **Step 3: Implement** in `apply.js` (planImport's loop sorts holders into takeover / listing / duplicate; applyImport writes the listings after the takeovers), `left-out.js`, and the two tools.
- [ ] **Step 4: Run** `node js/import/apply.test.js`, `node js/import/left-out.test.js`, `node tools/lunar-auto-import.test.mjs`, `node tools/prh-auto-import.test.mjs`, `npm test` — all pass.
- [ ] **Step 5: Commit** — `git commit -m "Imports keep a second distributor's listing instead of leaving the book out"`

### Task 5: Shops copy the catalog's listings

**Files:**
- Create: `supabase/migrations/20270501000000_catalog_apply_listings.sql`
- Modify: `supabase/functions/catalog-sync/sync.js`, `supabase/functions/catalog-sync/index.ts`
- Test: `supabase/functions/catalog-sync/sync.test.js`, `supabase/tests/catalog_apply_listings.test.sql`

**Interfaces:**
- Consumes: `item_listings` (Task 1).
- Produces:
  - `STREAMS.listings = { path: 'item_listings', select: 'id,item_id,distributor,stock_code,full_title,price_usd,initial_order_date,foc_date,on_sale_date,sales_status_code,withdrawn_on,updated_at', id: 'id', rpc: 'catalog_apply_listings', label: 'Listings' }`, and `'listings'` appended to `LISTS` (last).
  - `isMissingTable(error: Error) → boolean` in `sync.js`: true for a catalog answer of 404 or a message containing `PGRST205` or `does not exist` for `item_listings`.
  - `index.ts`: the listings stream runs only when the titles stream finished (`totals.done`); if `fetchPage` throws and `isMissingTable(err)`, that stream's result is `null` (nothing logged as an error) and the run goes on.
  - `pageUrl(catalogUrl, cursor, limit, stream, until = null)` and `runSync({ …, until })`: with `until` (an ISO time) the page only has rows with `updated_at < until`. `index.ts` passes the listings stream the time the run started, before the titles were read, so a listing saved during the run waits for the next hour instead of arriving before its title, being skipped, and never being read again. Other streams pass nothing and their URLs stay exactly as they are.
  - `listingsCursor(cursor, now) → { at, id, since } | { since }` in `sync.js`: the listings stream starts over once a week. `since` is when the current read-through began; a cursor with no `since`, or one 7 or more days old, starts from the beginning with `since = now`, and every saved listings cursor keeps its `since`. A listing is passed over when its title is hidden on the catalog, failed to copy, or its distributor isn't registered yet, and this brings it in later. Unchanged listings write nothing.
  - `runLists({ catalogUrl, cursors, titlesDone, startedAt, budgetMs }, deps)` in `sync.js` holds the loop over `LISTS` that was in `index.ts`, so the rules above (listings wait for the titles, only the catalog's missing table is skipped, `until`, the weekly restart) are covered by `sync.test.js`.
  - `public.catalog_apply_listings(p_rows jsonb) returns jsonb` (`{inserted, updated, unchanged, failed, error}`, like `catalog_apply`), security definer, execute revoked from `public, anon, authenticated`. Per row: shop item = `items where catalog_id = row.item_id`; none → `unchanged`. Existing listing with the same `(distributor, stock_code)` on that item → update `full_title, price_usd, initial_order_date, foc_date, on_sale_date, sales_status_code, withdrawn_on` only if distinct (`updated`) else `unchanged`; on another item → leave it (`unchanged`). No listing → insert (`inserted`). Never deletes. `last_seen_on` is not copied.
  - Trigger `catalog_sync_state_restart` (before update of `cursor_at` on `catalog_sync_state`, when the new `cursor_at` is null): removes `listings` from `list_cursors`, deletes listings whose title no longer exists (`tools/restore.mjs` loads with triggers off, so deleting titles there doesn't delete their listings, and a new title could be given the old id), and calls `fill_item_listings()`. Both restore paths (`restore_apply_all()` and `tools/restore.mjs`) already end by clearing `cursor_at`, so neither needs editing.

- [ ] **Step 1: Write failing tests**: in `sync.test.js`, `pageUrl(url, null, 500, STREAMS.listings)` selects the listings columns and orders `updated_at.asc,id.asc`; with `until` the URL also filters `updated_at=lt.<until>`, alone and together with a cursor, and without it no URL changes; `toRow` on a listings row returns it without `updated_at`; `isMissingTable(new Error('catalog answered 404: {"code":"PGRST205"}')) === true`, `isMissingTable(new Error('catalog answered 500: boom')) === false`; `summaryAll({ items: t0, listings: { inserted: 2, updated: 0, failed: 0, done: true } })` contains `'Listings: 2 new, 0 updated'`. In `catalog_apply_listings.test.sql`: a shop item with `catalog_id = 500` gets a new `prh` listing from a row `{item_id: 500, …}` (`inserted = 1`); the same row again → `unchanged = 1` and `updated_at` unchanged; a changed `on_sale_date` → `updated = 1`; a row whose `(distributor, stock_code)` already belongs to another shop item leaves that listing's `item_id` as it was; a row for an unknown catalog id → `unchanged = 1`, no insert. For restores: with `app.restoring` on, insert an item then its listing the way Replace mode does (no `on conflict`) → no error; delete every listing, set `list_cursors = '{"listings":{"id":5},"series":{"id":"a"}}'`, then set `cursor_at = null` → the listing is back, `list_cursors` has no `listings` and still has `series`.
- [ ] **Step 2: Run and see them fail** — `node supabase/functions/catalog-sync/sync.test.js`; `tools/test-db.sh catalog_apply_listings`.
- [ ] **Step 3: Implement** the migration, `STREAMS.listings`, `LISTS`, `isMissingTable`, and the two `index.ts` changes (header comment lists the new function).
- [ ] **Step 4: Run** `node supabase/functions/catalog-sync/sync.test.js`, `tools/test-db.sh`, `npm test` — all pass.
- [ ] **Step 5: Commit** — `git commit -m "Shops copy the catalog's distributor listings"`

### Task 6: Imports keep the COMET facts the sheets already send

**Files:**
- Create: `js/import/comet.js`, `supabase/migrations/20270502000000_comet_title_facts.sql`
- Modify: `js/import/distributors.js`, `js/import/apply.js`
- Test: `js/import/comet.test.js`, `js/import/exclusions.test.js`, `js/import/prh-api.test.js`, `js/import/apply.test.js`

**Interfaces:**
- Consumes: `recordListings` reading `full_title`, `initial_order_date`, `sales_status_code` from parsed items (Task 4).
- Produces:
  - Nullable columns on `items`, no defaults, no checks: `publisher_name text, imprint_name text, page_count int, media_rating text, adult boolean, primary_format_type text, series_type text, series_frequency text, max_issue int`, each with its COMET name in `comment on column`.
  - `comet.js` (pure functions, no imports):
    - `FACTS: string[]`, the nine columns above in that order.
    - `mediaRating(text) → string | undefined`. Reads the code before any dash, ignoring case and spaces: `T` → `'Rated T'`, `T+` → `'Rated T+'`, `M` → `'Mature'`, `E` → `'All Ages'`. COMET's own words in any case (`RATED T+`, `MATURE`) become `Rated T+`, `Mature`. Anything else is returned trimmed, as written. Blank → undefined.
    - `seriesFacts({ title, issue_number, frequency }) → { series_type?, series_frequency?, max_issue? }`. `frequency` is PRH's code. `max_issue` is N from `(of N)` in `issue_number`, when it is 1 to 9999 (a bigger number would fail the whole batch). `series_type`, first match wins: `(one-shot)` in `issue_number` or "one shot" in the title → `'One-Shot'`; `(of N)` → `'Limited Series'`; the word "annual" in the title → `'Annual'`; `ON` → `'One-Shot'`; `LM` → `'Limited Series'`; `MO`, `TM` → `'Ongoing'`. `series_frequency`: `MO` → `'Monthly'`, `TM` → `'Twice-Monthly'`, `ON` → `'Once'`. Keys with no answer are left out.
    - `formatType({ code, coverType, category }) → string | undefined`. `code` (PRH's) wins; else `HARDCOVER` → `'HC'`; `SOFTCOVER` → `'CB'` for category `comics`, `'TR'` for `trades` and `omnibuses`; else undefined.
    - `pageCount(v) → number | undefined`: a whole number from 1 to 9999.
  - Parsed items gain, besides `FACTS`, `full_title` (the sheet's wording, with any "previously FOC'd on …" note removed and runs of spaces collapsed: the note comes and goes between sheets, and each change would be copied to every shop), `initial_order_date`, `sales_status_code`:

    | Field | Lunar sheet | PRH API record | PRH sheet |
    |---|---|---|---|
    | `full_title` | Title | `title` | Title |
    | `publisher_name` | Publisher, as written | `publisher.description` | – |
    | `imprint_name` | – | `imprint.description` | Imprint, as written |
    | `page_count` | NumberOfPages | `pages` | – |
    | `media_rating` | Rating | `mediaRatingDesc` | – |
    | `adult` | Adult | – | – |
    | `primary_format_type` | CoverType | `format.code` | Format |
    | series facts (category `comics` only) | title | title, `seriesFrequency.code` | title |
    | `initial_order_date` | InitialOrderDue; before 2010-01-01 is no date (Excel may show the 1/1/1900 placeholder as `1/1/00`, which reads as 2000), nor is an impossible date | – | – |
    | `sales_status_code` | – | `saleStatus` | – |

  - `columns(header, specs, required, optional = [])`: keys in `optional` are never listed in `missing`. Lunar's four new columns (InitialOrderDue, NumberOfPages, CoverType, Rating) are optional, so older sheets don't warn on the Import page.
  - `SYNCED` in `apply.js` ends with `...FACTS`, so inserts, refreshes and `withoutUnchanged` all cover them. For `publisher_name`, `imprint_name` and `media_rating`, `withoutUnchanged` treats values that differ only in case, spacing or spacing around dashes as the same: Lunar's order and release sheets are both read daily and may word them differently.

- [ ] **Step 1: Write failing tests**
  - `comet.test.js`: `mediaRating` over `['T', 'T - TEEN', 'T+ ', 'T+-Teen Plus', 'T+-Teen+', 'M - MATURE', 'E- Everyone', 'Rated T+', 'MG-Middle Grade', 'Parental Advisory', '']` deep-equals `['Rated T', 'Rated T', 'Rated T+', 'Rated T+', 'Rated T+', 'Mature', 'All Ages', 'Rated T+', 'MG-Middle Grade', 'Parental Advisory', undefined]`; `seriesFacts({ title: 'X', issue_number: '3 (of 5)', frequency: 'MO' })` deep-equals `{ series_type: 'Limited Series', series_frequency: 'Monthly', max_issue: 5 }`; `seriesFacts({ title: 'BATMAN ANNUAL', issue_number: '1' })` → `{ series_type: 'Annual' }`; `seriesFacts({ title: 'BATMAN', issue_number: '9' })` → `{}`; `formatType({ coverType: 'SOFTCOVER', category: 'comics' })` → `'CB'`, with `'trades'` → `'TR'`, with `'other'` → undefined; `pageCount('0')` → undefined, `pageCount('32')` → 32.
  - `exclusions.test.js`: a Lunar sheet with the four new columns gives one item with `full_title: 'BATMAN #1 (OF 4) CVR A'`, `publisher: 'DC'`, `publisher_name: 'DC Comics'`, `page_count: 32`, `media_rating: 'Rated T+'`, `max_issue: 4`, `initial_order_date: '2026-10-22'`; with InitialOrderDue `1/1/1900` that field is undefined; the existing header without them still gives `columnsMissing` `[]`, and `page_count` undefined.
  - `prh-api.test.js`: a record with `pages: 32, mediaRatingDesc: 'Rated T+', saleStatus: 'IP', publisher: { description: 'Marvel' }, imprint: { description: 'Marvel Universe' }, seriesFrequency: { code: 'LM' }` gives `publisher: 'Marvel'`, `publisher_name: 'Marvel'`, `imprint_name: 'Marvel Universe'`, `series_type: 'Limited Series'`, `sales_status_code: 'IP'`.
  - `apply.test.js`: a stored title with `page_count: 32` and a sheet row without `page_count` is `unchanged`; a stored title without it and a row with `page_count: 32` is refreshed, and the upsert carries `page_count: 32`; no `items` write carries `full_title`, `initial_order_date` or `sales_status_code`.
- [ ] **Step 2: Run and see them fail** — `node js/import/comet.test.js` → `comet.js` not found.
- [ ] **Step 3: Implement** the migration, `comet.js`, the three parsers and `SYNCED`. "Fill in from PRH" (`admin/sections/titles.js`) picks its fields by name, so it needs no change.
- [ ] **Step 4: Run** the four test files, `tools/test-db.sh`, `npm test` — all pass.
- [ ] **Step 5: Commit** — `git commit -m "Imports keep page count, rating, format and series facts, under COMET names"`

### Task 7: Shops copy the title facts

**Files:**
- Create: `supabase/migrations/20270503000000_catalog_apply_facts.sql`
- Modify: `supabase/functions/catalog-sync/sync.js`
- Test: `supabase/functions/catalog-sync/sync.test.js`, `supabase/tests/catalog_apply_facts.test.sql`

**Interfaces:**
- Consumes: the nine `items` columns and `FACTS` (Task 6).
- Produces:
  - `FIELDS` gains the nine columns before `updated_at`. `STREAMS.items.fallback` is the select without them.
  - `isMissingColumn(error: Error) → boolean`: the message contains `42703`.
  - `runSync`: when `fetchPage` throws, `isMissingColumn(err)` is true and the stream has a `fallback`, it asks again with that select and keeps using it for the rest of the run. Any other error is thrown as today. Compare streams by `path`, not by object, in `toRow`: the fallback stream is a copy.
  - `catalog_apply(p_rows jsonb)`, replaced: the body from `20270423000000_canceled_titles.sql` plus the nine columns. Inserts take them as sent. Updates set `coalesce(r.<col>, i.<col>)`, so a catalog without a value never clears a shop's own, and the "is anything different" test compares the same expression.

- [ ] **Step 1: Write failing tests**
  - `sync.test.js`: every name in `FACTS` (from `js/import/comet.js`) is in `FIELDS` and not in `STREAMS.items.fallback`; a fake `fetchPage` that throws `catalog answered 400: {"code":"42703"}` for any URL containing `page_count` still copies every title, and its rows carry `category_slug`; one throwing `catalog answered 500: boom` still fails the run.
  - `catalog_apply_facts.test.sql`: a new title arrives with `page_count = 32`; the same row again → `unchanged = 1`; the row with `page_count` 40 → `updated = 1` and 40 stored; a row without the fact keys → `unchanged = 1` and still 40; a row with `"status":"canceled"` still cancels the title.
- [ ] **Step 2: Run and see them fail** — `node supabase/functions/catalog-sync/sync.test.js`; `tools/test-db.sh catalog_apply_facts`.
- [ ] **Step 3: Implement** the migration and the `sync.js` changes.
- [ ] **Step 4: Run** `node supabase/functions/catalog-sync/sync.test.js`, `tools/test-db.sh`, `npm test` — all pass.
- [ ] **Step 5: Commit** — `git commit -m "Shops copy the catalog's page count, rating, format and series facts"`

### Task 8: Help follows

**Files:**
- Modify: `admin/help/articles/import.js`, `admin/sections/import.js`

- [ ] **Step 1: Help article**: in `import.js`'s Left Out paragraph, replace "titles already in from the other distributor (same UPC or ISBN)" with "titles whose UPC or ISBN is already on another title from the same distributor", and add one sentence: a book a second distributor also lists is kept as that distributor's listing on the same title, not left out.
- [ ] **Step 2: Import page**: make the same change to the Left Out hint in `admin/sections/import.js` ("already in from another distributor"), and have the import preview and its result line say how many titles gain a second listing (`plan.listings.length`, `summary.listed`), so those rows don't vanish from the counts.
- [ ] **Step 3: Run** `npm test` — exit 0.
- [ ] **Step 4: Commit** — `git commit -m "Distributor listings: help and Import page follow step 1"`

### Task 9: A ready way to take the new triggers out

A bug in a trigger would stop titles saving, imports running or orders being marked sent, and reverting code doesn't
remove a trigger. This keeps the fix written and tested before it's needed.

**Files:**
- Create: `supabase/rollback/listing_triggers_off.sql`
- Test: `supabase/tests/listing_triggers_off.test.sql`

**Interfaces:**
- Consumes: triggers `items_mirror_listing` (Task 1), `order_submission_lines_stock_code` (Task 2), `catalog_sync_state_restart` (Task 5).
- Produces: a script that drops those three triggers with `drop trigger if exists … on public.<table>`, and nothing else: no table, column, function or row is removed. It is **not** in `supabase/migrations/`, so no deploy runs it. Its header says when to use it, how (copy it into `supabase/migrations/` under the next free version and merge), and how to go back (a migration that creates the triggers again, then `select public.fill_item_listings()`).

- [ ] **Step 1: Write the failing SQL test**: `\ir ../rollback/listing_triggers_off.sql` inside the test's transaction; then, with no error: inserting an item with a distributor and sku creates no listing; changing its `release_date` works; an `order_submission_lines` row inserted for it has a null `stock_code`; setting `catalog_sync_state.cursor_at = null` leaves `list_cursors` as it was; running the script a second time raises nothing.
- [ ] **Step 2: Run it and see it fail** — `tools/test-db.sh listing_triggers_off` → FAIL (no such file).
- [ ] **Step 3: Write the script.**
- [ ] **Step 4: Run** `tools/test-db.sh` and `npm test` — all ok.
- [ ] **Step 5: Commit** — `git commit -m "Distributor listings: a tested script to take the triggers out"`

### Release (after review, by the owner)

Merge as one PR with both daily imports paused: an import that runs between the merge and the catalog's migration would
write columns that don't exist yet, and fail. GitHub starts them hours after their scheduled time, so picking a quiet
hour isn't enough.

1. `gh workflow disable prh-import.yml` and `gh workflow disable lunar-import.yml`. Check that neither is already running.
2. Merge, and wait for the deploy to finish for every shop. Import no sheets by hand meanwhile. If a shop's deploy
   fails, leave the imports paused until it's fixed.
3. `gh workflow enable` both, then `gh workflow run prh-import.yml`, and `gh workflow run lunar-import.yml` once it
   finishes. GitHub doesn't make up runs missed during the pause.

The deploy migrates `demo` first, then every shop and the catalog.

- **First hourly copy after the catalog migrates:** about 11,000 listings go to each shop. Most are `unchanged` there,
  because each shop's backfill already made the same ones.
- **First daily imports:** every title on the sheets being read gains its facts once, so shops copy those titles and
  listings once more. After that the imports are as quiet as today. A full hour's copy carries on the next hour.
- **Hand edits:** because those titles are copied again, each shop retakes the catalog's retail price, cutoff and release
  date, over anything its staff typed there (a shop's own selling price stays). Compare shops with the catalog while the
  imports are still paused, between steps 2 and 3.
- **If a shop's database step fails** and is fixed after the imports have run, it copied those titles without the facts.
  Clear its `catalog_sync_state.cursor_at` to have it read the catalog again.

Check on `demo`: Import → Recent Runs shows a "Listings:" line once and no failures; a DC trade PRH lists shows two rows
in `item_listings`; a new comic has a `page_count` and a `media_rating`.

Undo, if needed: for the importers, `prh-sync` and `catalog-sync`, revert the code; the tables and columns stay and
nothing reads them. Triggers keep running after a code revert: if one misbehaves, ship
`supabase/rollback/listing_triggers_off.sql` as a migration (Task 9).
