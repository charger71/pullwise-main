# The Distributor Rule (Rollout Step 2a) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A shop's database can work out which distributor each title is ordered from (catalog defaults, then the shop's
own choices), behind a per-shop switch that starts off.

**Architecture:** In a shop's database the title's existing `distributor`, `sku`, `retail_price`, `foc_date` and
`release_date` *become* the chosen listing, so order screens, order files, the storefront and the date triggers keep
working unchanged. `order_choices()` is the rule; `apply_order_choices()` writes its answer onto titles after each
hourly copy. With the switch off, `catalog_apply()` behaves exactly as today.

**Tech Stack:** Postgres (Supabase) migrations and PL/pgSQL, plain ES modules (Node tests via `node file.test.js`), Deno
Edge Functions, SQL tests via `tools/test-db.sh`, GitHub Actions.

**Spec:** `docs/superpowers/specs/2026-12-10-distributors-per-shop-design.md`, as amended by "Changes to the design" below.

## Step 2 is four releases

Step 2 of the design covers the rule, enforcement, settings and the catalog screen. Each part ships alone, in this order,
and gets its own plan when the one before it is live. A shop must not be able to turn a distributor off (2c) before the
database and storefront respect it (2b).

| | Contents | What a shop notices |
|---|---|---|
| **2a (this plan)** | Defaults, the rule, the hourly copy, the per-shop switch | Nothing; a few titles move when its switch goes on |
| **2b** | The database refuses titles the shop can't order; "Ask in store" or hidden on the storefront, app, weekly email and catalog feed; follows skip them and say so | Nothing, until a setting changes |
| **2c** | Shop Settings → Distributors, the turn-off dialog, Can't Order, Title Info's table, distributor lists in Place Order and Reservations, staff code search, titles export, history, new-shop setup, help and demo | The owner can choose |
| **2d** | The catalog's Distributors screen, the reach of a default change, the note to affected shops | Pullwise can change defaults |

## Changes to the design

For the owner's approval. Task 1 updates the design document to match.

1. **The chosen listing lives in the title's existing fields**, not in new columns beside them. Everything that reads a
   title's distributor, code, price or dates is then right without being changed.
2. **Publishers are grouped by the functions the database already has** (`publisher_group`, `publisher_family`), not a new
   synced table. "DC Black Label" already becomes `dc`. A new imprint that needs grouping takes a small migration.
3. **The settings history uses the existing staff audit log**, not a new table (2c).
4. **A title already sent stays wholly with its distributor until it arrives.** The design also said copies added later
   would go to the new distributor, which would split one title over two order files.
5. **A title already out takes only the new distributor and code** (for re-orders), not its dates or price.
6. **A shop's hand-typed date or price stays until that same field changes in the catalog.** Today any change to the
   title puts all of them back. This also makes it safe to have a shop re-read the whole catalog, which settles the
   late-deploy point left open by step 1.
7. **A listing the catalog moves to another title moves in shops too**, which settles the other open point.

What the live catalog shows (2026-12-13, 118 titles with two listings):

- The first defaults move **four titles**, not none: three Titan books go from PRH to Lunar, and one DC comic entered by
  hand under Other goes to Lunar.
- The choice moves real dates. Where Lunar and PRH both list a book, PRH gives **no cutoff on 33** and an **earlier
  cutoff on 67** (usually a week). A shop choosing PRH for DC trades will see those without a cutoff under "No cutoff".
  2c's settings must say so.
- PRH's order file needs no change: its code matches the listing's code on all 3,489 PRH titles and every shared book.

## Global Constraints

- `npm test` passes before every commit; SQL changes also pass `tools/test-db.sh` (on this Mac: `PG_BIN=/opt/homebrew/bin tools/test-db.sh`).
- Migrations: 14-digit version, lower_snake name, newer than `20270503000000`; never update/delete `pages`, `faqs` or
  `settings` (`tools/check-migrations.js`); policies call helpers as `(select public.is_staff())`.
- Every database runs every migration: `demo` first, then every shop and the catalog. Each must be safe on all of them.
- **With the switch off, nothing a shop orders, shows or exports changes.**
- The switch is never turned on in the catalog, and nothing here writes to the catalog's titles.
- A title is *locked* while copies are on order: the rule never changes its distributor or code. Date and price changes
  from its own distributor still reach it.
- Writes that change nothing must write nothing: no `updated_at` bumps on an hour with no news.
- The repository and its Actions logs are public: no customer data, reservation counts or shop secrets in either.
- Commit messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Work on a branch in a worktree.

## Review Focus

1. **A shop's hand-typed cutoff, when the switch goes on and at the weekly re-read of listings.** It must survive both;
   losing it can close a title to customers. Pinned in Task 2 (`same choice writes nothing`) and Task 3.
2. **Lunar taking over a title in the catalog that a shop orders from PRH.** The shop's title must keep PRH's code *and*
   PRH's dates, never one distributor's code with the other's cutoff. Pinned in Task 3.
3. **A title sent to one distributor when the choice changes.** It must not move, or the change file goes to the wrong
   distributor. Pinned in Task 2.
4. **Turning the switch off again** must put back titles whose original distributor is Other, and the shop's own titles,
   not only the catalog's Lunar and PRH ones. Pinned in Task 2.
5. **A shop updated before the catalog** asks for tables and columns that aren't there yet. The copy must carry on.
   Pinned in Task 4.

---

### Task 1: Defaults, choices and the switch

**Files:**
- Create: `supabase/migrations/20270504000000_distributor_choices.sql`
- Modify: `docs/superpowers/specs/2026-12-10-distributors-per-shop-design.md`
- Test: `supabase/tests/distributor_choices.test.sql`

**Interfaces:**
- Produces:
  - `distributors` gains `default_rank int` and `updated_at timestamptz not null default now()`. Seeds: `prh` 1, `lunar` 2, `other` null. Index on `(updated_at, key)`.
  - `distributor_publisher_defaults (id bigint identity primary key, publisher_key text not null, format text not null check (format in ('issues','trades')), distributor text null references distributors, updated_at timestamptz not null default now(), unique (publisher_key, format))`. A null distributor means "no default", so a removed default still reaches shops. Seeds: `dc` and `titan`, both formats → `lunar`.
  - On both, a before-update trigger moves `updated_at` only when another column changed.
  - `shop_distributors (distributor text primary key references distributors, mode text null check (mode in ('order','ask_in_store','hide')), rank int null)`: the shop's own settings; null means "use the default".
  - `shop_publisher_choices (publisher_key text, format text check as above, distributor text null references distributors, primary key (publisher_key, format))`. A row with a null distributor means "no choice, follow the ranked order".
  - `distributor_rule (id smallint primary key default 1 check (id = 1), enabled boolean not null default false, changed_at timestamptz)`, one row, off.
  - `items` gains `home_distributor text`, `home_sku text` (what the title has when the rule is off), `catalog_category text` (the catalog's category slug) and `order_state text not null default 'order' check (order_state in ('order','ask','hide'))`. Backfill for titles with a `catalog_id`: `home_*` from `distributor`/`sku`, `catalog_category` from the title's category.
  - `items_distributor_check` becomes a foreign key to `distributors(key)`. `order_submissions_distributor_check` is dropped; `_order_check()` accepts any key in `distributors`, plus `none` and `all` as today.
  - RLS: everyone reads `distributors` and `distributor_publisher_defaults` (shops read the catalog's with its public key); staff read the other three. No write policies yet: the screens come in 2c and 2d.

- [ ] **Step 1: Write the failing SQL test** (header and `begin … rollback` like `item_listings.test.sql`). Assert:
  - the seeds above, and `distributor_rule.enabled` is false;
  - updating a default to the same distributor leaves `updated_at`; to `prh` moves it (set it to an old time first with the trigger disabled, as `item_listings.test.sql` does);
  - inserting an item with distributor `nope` fails with `foreign_key_violation`; after adding `('sns','Simon & Schuster')` to `distributors`, an item with `sns` saves and `staff_order_cutoffs('sns')` runs as staff;
  - `staff_order_cutoffs('nope')` still raises `Pick a distributor.`; `staff_set_submitted` on a title with no distributor still saves a submission with `none`;
  - as `anon`, `distributor_publisher_defaults` returns rows and `shop_distributors` returns none after one is inserted.
- [ ] **Step 2: Run it and see it fail** — `tools/test-db.sh distributor_choices` → FAIL (column `default_rank` does not exist).
- [ ] **Step 3: Write the migration**, with a header comment in the house style and `comment on` every table and new column.
- [ ] **Step 4: Update the design document** with "Changes to the design" above, and its Rollout section with the four releases.
- [ ] **Step 5: Run** `tools/test-db.sh` and `npm test` — all ok.
- [ ] **Step 6: Commit** — `git commit -m "Distributor rule: defaults, shop choices and the per-shop switch"`

### Task 2: The rule

**Files:**
- Create: `supabase/migrations/20270505000000_order_choices.sql`
- Test: `supabase/tests/order_choices.test.sql`

**Interfaces:**
- Consumes: Task 1's tables and columns.
- Produces:
  - `publisher_key(p_name text) returns text`, immutable: `publisher_group(coalesce(publisher_family(publisher_group(p_name)), p_name))`.
  - `order_choices(p_items bigint[] default null) returns table (item_id bigint, distributor text, stock_code text, order_state text)`: one row per title with a listing from a distributor other than `other`, whether or not the switch is on. Null `p_items` is every title. Distributor and code are null when the shop can't order it. Titles with no such listing return no row and always stay orderable.
  - `_title_locked(p_item bigint) returns boolean`: true when the title has a reservation with status `ordered` or `reordered`, a `shop_order_lines` or `stock_reorders` row with status `ordered`, or (while its status is `pre_order`, `coming_soon` or `new_this_wednesday`) a latest `order_submission_lines` row at any location with a quantity over 0.
  - `apply_order_choices(p_items bigint[] default null) returns int` (titles moved). Returns 0 when the switch is off. A choice with no distributor never changes the title's distributor, code, price or dates. For each other choice that differs from the title's `(distributor, sku)`, unless the title is locked or another title holds that pair:
    - status `pre_order`, `coming_soon` or `new_this_wednesday`: take the listing's distributor, code, price (kept if the listing has none), cutoff (as it is, null included) and release date (kept if the listing has none);
    - any other status: distributor and code only;
    - a title with no `home_distributor` records its old pair there first.
    It also sets `order_state` where it differs. A locked title's state comes from the distributor it is with now: `order` while the shop uses it, otherwise that distributor's mode.
  - `refresh_order_choices() returns jsonb` (`{"moved": n}`): calls the above; allowed for staff and the service role.
  - `set_order_rule(p_on boolean) returns int` (titles moved), service role only. On: refuses with `This database has no catalog titles.` when no item has a `catalog_id`; sets the switch; applies. Off: clears the switch; puts every unlocked title whose *distributor* differs from its `home_distributor` back to its `home_*` pair, by the same field rules, reading values from the home listing when there is one (a title still with its home distributor is never touched, whatever its code: the shop may have typed it, or the catalog corrected it); skips a pair another title holds; sets every `order_state` to `order`; clears `home_*` on titles without a `catalog_id`.
  - `order_rule_preview() returns table (title text, from_distributor text, from_code text, to_distributor text, to_code text, locked boolean)`, service role only: what turning it on would move.
  - Execute on every function here is revoked from `public, anon, authenticated` except `refresh_order_choices` (authenticated) and `publisher_key`.

The rule itself was tried on 11,000 titles with 14,000 listings: 0.7 s for all of them, 3 ms for three. A version with a
lookup per title took 5 s, so keep the single pass:

```sql
with d as (   -- each distributor as this shop treats it
  select d.key, coalesce(s.mode, case when d.status = 'active' then 'order' else 'ask_in_store' end) as mode,
         d.status = 'active' and coalesce(s.mode, 'order') = 'order' as usable,
         coalesce(s.rank, d.default_rank) as rank, d.default_rank
  from distributors d left join shop_distributors s on s.distributor = d.key where d.key <> 'other'
), pc as (    -- publisher choices: the shop's where it has one, else the default
  select coalesce(s.publisher_key, p.publisher_key) as publisher_key, coalesce(s.format, p.format) as format,
         case when s.publisher_key is not null then s.distributor else p.distributor end as distributor,
         s.publisher_key is not null or p.distributor is not null as set_here
  from shop_publisher_choices s
  full join distributor_publisher_defaults p on p.publisher_key = s.publisher_key and p.format = s.format
), cand as (
  select l.item_id, l.id, l.distributor, l.stock_code, d.mode, d.rank, d.default_rank,
         d.usable and l.withdrawn_on is null as usable,
         i.distributor = l.distributor and i.sku = l.stock_code as is_now, l.stock_code = i.home_sku as is_home,
         i.publisher, coalesce(i.catalog_category, k.slug) in ('trades', 'omnibuses') as trades,
         min(l.distributor) over w <> max(l.distributor) over w as several
  from item_listings l join d on d.key = l.distributor join items i on i.id = l.item_id
  left join categories k on k.id = i.category_id
  where p_items is null or l.item_id = any (p_items)
  window w as (partition by l.item_id)
), keyed as (
  select c.*, case when several then publisher_key(c.publisher) end as pk from cand c
), picked as ( -- trades use their own row when there is one, else the issues row
  select k.*, case when k.trades and t.set_here then t.distributor else n.distributor end as wanted
  from keyed k
  left join pc t on t.publisher_key = k.pk and t.format = 'trades'
  left join pc n on n.publisher_key = k.pk and n.format = 'issues'
), st as (
  select item_id, case when bool_or(usable) then 'order' when bool_and(mode = 'hide') then 'hide' else 'ask' end as order_state
  from picked group by item_id
)
select distinct on (p.item_id) p.item_id, case when p.usable then p.distributor end,
       case when p.usable then p.stock_code end, st.order_state
from picked p join st using (item_id)
order by p.item_id, p.usable desc, (p.distributor = p.wanted) desc nulls last, p.rank nulls last,
         p.default_rank nulls last, p.distributor, p.is_now desc nulls last, p.is_home desc nulls last, p.id desc
```

- [ ] **Step 1: Write the failing SQL test.** Set up linked titles (`catalog_id` set), each with a `lunar` and a `prh` listing whose prices and dates differ: a DC comic, a DC trade, a Titan trade and an Image comic. Assert:
  - `publisher_key` gives `dc` for `DC Comics` and `DC Black Label`, `titan` for `Titan Books`, `boom` for `BOOM! Studios`;
  - the defaults choose `lunar` for DC and Titan and `prh` for Image; a title with only a `lunar` listing chooses `lunar`; a title with only an `other` listing returns no row;
  - with the shop's choice `('dc','trades','prh')` the trade goes to `prh` and the comic stays `lunar`; with a shop row `('dc','trades',null)` the trade goes to the first in rank (`prh`);
  - with no trades row anywhere for `image`, the issues choice `('image','issues','lunar')` also decides an Image trade;
  - `withdrawn_on` on the chosen listing moves the choice to the other distributor; on both gives a null distributor and `ask`;
  - `lunar` set to `hide` gives `hide` for a Lunar-only title; `lunar` `hide` with `prh` `ask_in_store` gives `ask` for a title on both;
  - `apply_order_choices()` returns 0 and changes nothing while the switch is off;
  - `set_order_rule(true)` with no linked titles raises; with them, the Image comic has `prh`, PRH's code, price, cutoff and release date, and `home_distributor = 'lunar'`;
  - `same choice writes nothing`: a title already on its chosen listing, whose `foc_date` was typed by hand to differ from the listing's, keeps it, and its `updated_at`, through `set_order_rule(true)` and `apply_order_choices()`;
  - a PRH listing with a null cutoff gives the title a null cutoff and keeps it open for pre-order;
  - locked: a title with a submission line of 3 copies, and another with one `ordered` reservation, don't move; after the first's status becomes `available` and its line is `arrived`, it takes the new distributor and code and keeps its dates and price;
  - a locked title whose distributor the shop turned off gets `order_state = 'ask'`;
  - a choice whose `(distributor, sku)` another title holds is skipped without an error;
  - a title with its home distributor under a code that differs from `home_sku` is unchanged by `set_order_rule(true)` and by `set_order_rule(false)`;
  - `set_order_rule(false)` puts back all of: the Image comic, a linked title whose home is `other`, and the shop's own title (no `catalog_id`), whose `home_*` is then null;
  - `order_rule_preview()` lists the same titles that turning it on then moves.
- [ ] **Step 2: Run it and see it fail** — `tools/test-db.sh order_choices` → FAIL (function `publisher_key` does not exist).
- [ ] **Step 3: Write the migration.**
- [ ] **Step 4: Run** `tools/test-db.sh` and `npm test` — all ok.
- [ ] **Step 5: Commit** — `git commit -m "Distributor rule: choose each title's distributor, behind a switch"`

### Task 3: The hourly copy respects the rule

**Files:**
- Create: `supabase/migrations/20270506000000_catalog_apply_rule.sql`
- Test: `supabase/tests/catalog_apply_rule.test.sql`; existing `catalog_apply_facts`, `canceled_titles`, `restore_resync` must pass unedited, `catalog_apply_listings` changes only where it said a code held by another catalog title stays put

**Interfaces:**
- Consumes: Tasks 1 and 2.
- Produces:
  - `items_mirror_listing()`: for a title with a `catalog_id`, adds a missing listing but never changes an existing one. The catalog's copy is the authority there, so a shop's hand edit stays on the title and doesn't look like a catalog change later. Titles without a `catalog_id` (the catalog's own, a shop's own) mirror as today.
  - `catalog_apply(p_rows)`: the body from `20270503000000_catalog_apply_facts.sql`, plus:
    - always: `home_distributor`, `home_sku` and `catalog_category` follow the catalog's row, and take part in the "is anything different" test. A row with no distributor or code leaves `home_*` alone;
    - always: after the match on `distributor` + `sku`, an unlinked title the rule moved is also matched by the pair it remembers (`home_distributor`, `home_sku`). Never through a listing: one stays behind when staff correct a code, so another book could overwrite the title;
    - switch on, and the row has a distributor and code: add that listing when the shop has none, with the row's price and dates. Never write `distributor` or `sku` on a title that has both. Leave `retail_price`, `foc_date` and `release_date` alone, and out of the "different" test, in two cases: the title is with a *different* distributor than the row's, neither of them `other` (its own listing brings its dates); or it is on exactly the row's `(distributor, sku)` and that listing is on this title (`catalog_apply_listings` brings the changes). In every other case write them as today: the title is under `other` or has no code, or it is with the row's distributor under another code (a code the shop typed, the catalog corrected, or another title holds), where no listing would ever bring its dates;
    - switch off: unchanged.
  - `catalog_apply_listings(p_rows)`, plus:
    - a code held by a different title *with a `catalog_id`* moves to the title the catalog names, unless the holder is locked; one held by a shop's own title stays, as today;
    - switch on, and the title's `(distributor, sku)` is this listing: each of price, cutoff and release date that differs between the stored listing and the row is written to the title. Fields that didn't change aren't.
  - `catalog_apply_distributors(p_rows)` upserts on `key` (`name`, `status`, `closed_on`, `default_rank`); `catalog_apply_publisher_defaults(p_rows)` upserts on `(publisher_key, format)` (`distributor`). Both return `{inserted, updated, unchanged, failed, error}`, write nothing when nothing differs, never delete, and are service role only.
  - `catalog_sync_state_restart()` also drops the `distributors` and `publisher_defaults` cursors.
  - The migration drops the `listings` cursor from `list_cursors`, so each shop's listings match the catalog's before any switch goes on.

- [ ] **Step 1: Write the failing SQL test.** Assert, with the switch **off**: a catalog row moving a title from `prh` to `lunar` moves the shop's title, as today, and updates `home_*`; a hand-typed cutoff on a linked title leaves its listing unchanged. With the switch **on**:
  - a title the shop orders from `prh`, whose catalog row now says `lunar` with Lunar's dates: the title keeps PRH's code and dates, has a new `lunar` listing with Lunar's dates, and `home_distributor = 'lunar'`;
  - a new description in the catalog's row reaches the title and leaves a hand-typed cutoff alone;
  - the same listing row sent again with a hand-typed cutoff on the title: `unchanged = 1`, cutoff kept;
  - a listing row with a new release date reaches the title it is ordered from, the hand-typed cutoff stays, and an open reservation gets `delayed_from`;
  - that listing row for a title ordered from the *other* distributor changes only the listing;
  - a locked title still gets its own distributor's new release date;
  - a listing row naming another catalog title moves the listing; `apply_order_choices()` then gives each title its own code; the same for a locked holder leaves it in place;
  - a title the catalog has under `other` with no code takes its dates from the row, as today;
  - the catalog corrects a Lunar code (`S1` → `S2`) and the release date in the same row: the shop's title keeps `S1`, as today, and gets the new release date, also when it is locked;
  - each new apply function: insert, then the same rows again give `unchanged`, then a changed rank or a null distributor gives `updated = 1`;
  - after `cursor_at = null`, `list_cursors` has none of `listings`, `distributors`, `publisher_defaults`.
- [ ] **Step 2: Run it and see it fail** — `tools/test-db.sh catalog_apply_rule` → FAIL (function `catalog_apply_distributors` does not exist).
- [ ] **Step 3: Write the migration.**
- [ ] **Step 4: Run** `tools/test-db.sh` and `npm test` — all ok.
- [ ] **Step 5: Commit** — `git commit -m "Distributor rule: the hourly copy keeps a shop's chosen distributor"`

### Task 4: Shops copy the defaults, then apply the rule

**Files:**
- Modify: `supabase/functions/catalog-sync/sync.js`, `supabase/functions/catalog-sync/index.ts`
- Test: `supabase/functions/catalog-sync/sync.test.js`

**Interfaces:**
- Consumes: the apply functions (Task 3), `refresh_order_choices()` (Task 2).
- Produces:
  - `STREAMS.distributors` (`path: 'distributors'`, `select: 'key,name,status,closed_on,default_rank,updated_at'`, `id: 'key'`, `rpc: 'catalog_apply_distributors'`, `label: 'Distributors'`) and `STREAMS.publisher_defaults` (`path: 'distributor_publisher_defaults'`, `select: 'id,publisher_key,format,distributor,updated_at'`, `id: 'id'`, `rpc: 'catalog_apply_publisher_defaults'`, `label: 'Publisher defaults'`). Both, and `listings`, carry `optional: true`.
  - `LISTS` = `['series', 'series_merges', 'artists', 'artist_renames', 'distributors', 'publisher_defaults', 'listings']`: distributors come before the listings that refer to them.
  - `isMissingTable(error, path = 'item_listings')`: the "does not exist" test looks for `path`. `runLists` skips an `optional` stream (null, no cursor saved) when its fetch fails with `isMissingTable` or `isMissingColumn`; every other error is thrown, as today.
  - `summaryAll(byStream, moved = 0)`: appends `Distributor choices: 3 titles moved` (`1 title moved`) when `moved` is over 0, also when nothing else changed.
  - `index.ts`: after the lists, when the titles finished and the listings aren't null, call `refresh_order_choices` and pass `moved` to `summaryAll`. An error from it is logged as the run's failure, after the cursors are saved.

- [ ] **Step 1: Write failing tests**: the `LISTS` order; a catalog answering `400 {"code":"42703"}` for `distributors` and `404` for `distributor_publisher_defaults` gives null for both, saves no cursor for them and still copies listings; `500` for `distributors` throws; a shop-database error naming a missing function still throws; `pageUrl` for `distributors` after a cursor quotes the key (`key.gt."lunar"`); `summaryAll` with `moved` 0, 1 and 3.
- [ ] **Step 2: Run and see them fail** — `node supabase/functions/catalog-sync/sync.test.js`.
- [ ] **Step 3: Implement**, and update the header comments in both files.
- [ ] **Step 4: Run** the test file, `npm test`, and `deno check supabase/functions/catalog-sync/index.ts` — all pass.
- [ ] **Step 5: Commit** — `git commit -m "Shops copy distributor defaults and apply the rule each hour"`

### Task 5: A shop's own imports respect the rule

**Files:**
- Modify: `js/import/apply.js`, `admin/sections/import.js`
- Test: `js/import/apply.test.js`

**Interfaces:**
- Consumes: `distributor_rule`, `refresh_order_choices()`.
- Produces:
  - `planImport(sb, { distributor, items, rule = false })`: with `rule`, `takesOver()` is not consulted, so a DC row whose book is on a PRH title comes back in `listings`.
  - `applyImport(sb, parsed, opts)`: `opts.rule` is passed to both `planImport` calls; with it, `sb.rpc('refresh_order_choices')` runs once after everything is written, and the summary gains `moved: number`.
  - The Import page reads `distributor_rule.enabled` once per preview, passes it to the preview's `planImport` and to `applyImport`, and adds `, 2 moved to the distributor you order from` to its result line when `moved` is over 0. `tools/lunar-auto-import.mjs` and `tools/prh-auto-import.mjs` (the catalog's) pass nothing and don't change.

- [ ] **Step 1: Write failing tests** with the existing `fakeClient`: a Lunar DC row whose ISBN is on a stored PRH title gives one takeover without `rule`, and one listing and no takeover with it; `applyImport` with `rule` writes that `item_listings` row, makes no `items` write for it, and calls `refresh_order_choices` once; without `rule` the rpc is never called.
- [ ] **Step 2: Run and see them fail** — `node js/import/apply.test.js`.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `node js/import/apply.test.js` and `npm test` — all pass.
- [ ] **Step 5: Commit** — `git commit -m "A shop's imports follow its distributor choices"`

### Task 6: A button to preview and flip the switch

**Files:**
- Create: `tools/order-rule.mjs`, `.github/workflows/order-rule.yml`
- Modify: `tools/shop-status.mjs`
- Test: `tools/order-rule.test.mjs`, `tools/shop-status.test.mjs`

**Interfaces:**
- Consumes: `order_rule_preview()`, `set_order_rule()`.
- Produces:
  - `node tools/order-rule.mjs <shop-id> preview|on|off`: runs the SQL through Supabase's Management API with `SUPABASE_ACCESS_TOKEN`, the way `tools/add-shop.mjs` does. Exports `orderRule({ shop, action }, { sql, log })`.
  - `preview` prints one line per title that would move (`Title #1: PRH 978… → Lunar 1226TN1091`), then `4 titles would move. 1 more is already ordered and would stay.` It never prints reservations or which titles are locked. `on` and `off` print how many titles moved.
  - It refuses the shop marked `"catalog": true`, an unknown shop id, and any other action, before any request.
  - The workflow has inputs `shop` (string) and `action` (choice, default `preview`), `permissions: contents: read`, and passes inputs through `env`, never inside the script text.
  - The daily status report shows `Distributor rule: on` or `off` for each shop.

- [ ] **Step 1: Write failing tests** with a fake `sql`: the three refusals make no call; `preview` prints the lines above for two moving titles and one locked; `on` sends `select public.set_order_rule(true)`; the status report's line for a shop with the switch on.
- [ ] **Step 2: Run and see them fail** — `node tools/order-rule.test.mjs` → module not found.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** both test files and `npm test` — all pass.
- [ ] **Step 5: Commit** — `git commit -m "Distributor rule: preview it and switch it per shop"`

### Task 7: Run the whole thing once

**Files:** none committed; a throwaway bench, deleted afterwards.

- [ ] **Step 1:** With two scratch databases (catalog and shop) of about 12,000 made-up titles, at least 120 on both distributors, run the real `catalog-sync` with Deno between them. Check in order, and record each result in the PR description:
  - old functions against the new databases, and the new function against a catalog without the migrations: titles still copy;
  - switch off: the shop's titles are identical, column by column, before and after the migrations and a full copy (apart from the new columns and `updated_at`);
  - `preview`, then on: exactly the previewed titles moved; a second hourly run writes no title and no listing;
  - a hand-typed cutoff, a locked title and a takeover in the catalog, each through a real hourly run;
  - off again: every unlocked title is back to its values from before the switch, apart from catalog changes made meanwhile.
- [ ] **Step 2:** Time `refresh_order_choices()` there. Expected: under 2 s.

## Changed while building

Reviews changed these points; the text above is otherwise as planned.

- **Taking turns.** The rule, the switch, a restore and marking an order sent take turns on the `distributor_rule` row, so a
  title can't move while its order is being sent. The hourly copy only reads that row.
- **`item_listings.from_catalog`** says the catalog has a listing. Every shop marks its listings during the first re-read, and
  the button refuses `on` until that is done.
- **Distributors are copied before titles** (`FIRST`), because `items.distributor` refers to them.
- **The title editor** saves code, price and dates only when staff changed them, and removes the listing of a corrected code
  that no file or catalog vouches for. The preview flags codes corrected before this release.
- **Imports with the rule on** also match a code stored as a listing, so a moved title isn't added twice.
- **Older backups restore** with new columns at their defaults (`20270507000000_restore_older_backups.sql`).
- **A title on order at switch-off** keeps the distributor it was ordered from until its order is finished, with that
  listing's price and dates; the next catalog change after that takes it home. Only in a shop that has used the switch.
- **A title never moves to a cutoff that has passed** while its own cutoff is later than that one, or it has none, and the shop can
  still order it from the distributor it is with. Once it is out, it follows the rule again.
- **Off says which titles go back to a passed cutoff.** They still go back; the button lists them, to check in Place Order.

## Release (after review, by the owner)

1. Merge. The imports don't need pausing: they write no new columns. Every switch is off, so nothing changes.
2. After the next hourly copy, check Recent Runs on `demo`: no failures. The listings are re-read once; expect few changes.
3. Run **Distributor rule → preview** for `demo`. Expected: about the four titles above. Then **on**.
4. Check on `demo` after the next hourly copy: those titles show Lunar with Lunar's cutoff in Titles and Place Order, and
   the run moved no others.
5. Leave it for a day, including one PRH and one Lunar import. Then preview each other shop, and turn it on one at a time.
   Customers holding a title whose release date moves later get the usual delay note, so read each preview first.

**Undo:** **Distributor rule → off** for a shop puts its titles back within seconds. The tables and columns can stay.
