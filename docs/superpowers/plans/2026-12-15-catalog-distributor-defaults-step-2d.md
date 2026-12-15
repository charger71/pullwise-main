# Catalog Distributor Defaults (Rollout Step 2d) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Pullwise changes the distributor defaults for every shop from the master catalog's admin, sees each shop's
reach before applying, and the shops it moves are told.

**Architecture:** The catalog keeps one pending change (a draft). **Check Reach** starts a GitHub job that asks each
shop's database what the change would do there: the shop tries the new defaults inside a subtransaction it rolls back,
using the same `_order_moves()` that moves titles, so the count can't disagree with what happens. **Apply** writes the
defaults and a *default change* row. The hourly copy carries both to shops; after the copy, each shop decides whether
the change reached it and, if so, shows a dismissable note.

**Tech Stack:** Postgres (Supabase) migrations and PL/pgSQL; plain ES modules in the admin; a Cloudflare Worker route;
a GitHub Actions workflow running a Node tool; SQL tests via `tools/test-db.sh`, Node tests via `npm test`.

**Spec:** `docs/superpowers/specs/2026-12-15-catalog-distributor-defaults-design.md` (its "Details settled after the
builder check" win over the rest). Parent: `docs/superpowers/specs/2026-12-10-distributors-per-shop-design.md`.
Mockup: `docs/superpowers/mockups/distributors-shots/0-catalog-defaults.png`.

## Global Constraints

- `npm test` passes before every commit; SQL changes also pass `PG_BIN=/opt/homebrew/bin tools/test-db.sh`.
- Migrations: 14-digit version newer than the newest on `main` (`20270515000000` today; renumber if needed),
  lower_snake name, policies call helpers as `(select public.is_staff())`. New internal functions (`_name`) are revoked
  from `public, anon, authenticated`. A replaced function starts from its current definition (`pg_get_functiondef` on a
  fully migrated scratch database) and keeps its `security definer`, `search_path` and grants.
- Lock order: the `distributor_rule` row first, then titles. Nothing new holds title rows while waiting on that row.
- Nothing in 2d moves a title except the existing path: the hourly copy, then `refresh_order_choices()`.
- The catalog's defaults are edited only on the catalog: every new catalog-side function refuses elsewhere with
  `Only the master catalog has these defaults.` (`P0001`), and refuses non-owners with `Owners only.` (`42501`).
- Defaults keep today's storage: `distributors.default_rank`, and `distributor_publisher_defaults` rows whose null
  `distributor` means "no default" (rows are never deleted, so the copy carries the removal).
- Read `admin/style-guide.html` before any admin markup and update it in the same task. No inline `style`, tokens only.
  Headers and buttons use Title Case.
- Staff text, exactly: tab **Distributors**; sections **Default Order**, **Default Publisher Choices**; buttons
  **Check Reach**, **Apply**, **Discard**, **Try Again**, **Add a Publisher**, **Dismiss**; trades without a row of
  their own **Same as issues**.
- The repository and its Actions logs are public: the reach job logs counts of shops only, never shop ids, names,
  titles or per-shop numbers.
- Commit messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Shapes used across tasks

- **Defaults** (`jsonb`): `{ "ranks": { "prh": 1, "lunar": 2 }, "publishers": { "dc:issues": "lunar", "dc:trades": null,
  "titan comics:issues": "lunar" } }`. `ranks` holds every distributor except `other` and `coming_soon` ones;
  `publishers` holds every `distributor_publisher_defaults` row as `"<publisher_key>:<format>"`; null is "no default".
- **Changes** (`jsonb` array), the difference between two Defaults, in this order (order first, then publishers by key,
  issues before trades): `{ "what": "order", "from": ["prh","lunar"], "to": ["lunar","prh"] }` and
  `{ "what": "issues" | "trades", "publisher": "dc", "from": "lunar" | null, "to": "prh" | null }`.
- **Effective choices** (`jsonb`), what one shop actually uses: `{ "order": ["prh","lunar"], "dc:issues": "lunar",
  "dc:trades": "issues" }`. `order`: the distributors the shop orders from, as `order_choices()` ranks them
  (`coalesce(shop rank, default_rank)`, then `default_rank`, then key). A publisher format: the distributor it goes to,
  `ranked` (no choice: first in the list) or, for trades only, `issues` (follows the issues choice), read exactly as
  `order_choices()`'s `pc`/`picked` steps read them.
- A change **reaches** a shop when its rule is on and the effective value for that setting differs between the "from"
  defaults and the "to" defaults.

## Review Focus

1. **A shop copies two changes in one run, or a change only half arrives.** Oldest first; a change whose "to" values
   don't match the shop's defaults waits, unless a newer change exists, which settles it with nothing reached; a change
   unmatched for 7 days settles with nothing. A note never claims what hasn't landed. Task 2.
2. **Check Reach while a shop's hourly copy is updating its defaults.** The preview waits at most 5 s, then that shop
   is "Couldn't check"; it never blocks the copy for longer, and writes nothing. Task 2.
3. **Two owners, or two tabs, editing the one draft.** Every save names the draft version it started from; a stale one
   is refused with `Someone else changed this draft. Refresh and try again.` and the screen reloads. Task 1.
4. **Apply after something else changed** (a migration moved a default, the reach is older than an hour, the reach is
   for an older draft version). Refused, the defaults untouched, the screen asks for a new check. Task 1.
5. **Titles that were already going to move.** A shop with a held or pending move before the change: the reach counts
   only titles the change itself moves (after-differs minus before-differs). Task 2.

## Files

| File | Change |
|---|---|
| `supabase/migrations/20270516000000_catalog_defaults.sql` | Catalog marker, draft, owner functions, default change rows |
| `supabase/migrations/20270517000000_default_change_notes.sql` | Effective choices, reach preview, copy of change rows, notes, `admin_startup` |
| `.github/actions/deploy-database/action.yml` | Marks the catalog after its migrations |
| `supabase/functions/catalog-sync/{sync.js,index.ts}` | Copies change rows, settles notes after the rule runs |
| `tools/default-reach.mjs`, `.github/workflows/default-reach.yml` | The reach job |
| `worker/default-reach.js`, `worker/index.js` | Starts the job for a catalog owner |
| `admin/default-changes.js` (new) | Differences, note text, reach state; no DOM |
| `admin/sections/catalog-defaults.js` (new), `admin/sections/settings.js` | The catalog's Distributors tab |
| `admin/admin.js`, `admin/index.html` | The shop's note |
| `admin/{admin.css,style-guide.html}`, `admin/help/articles/settings.js`, `admin/smoke.js` | Look, guide, help |

---

### Task 1: The catalog's defaults, draft and Apply

**Files:**
- Create: `supabase/migrations/20270516000000_catalog_defaults.sql`, `supabase/tests/catalog_defaults.test.sql`
- Modify: `.github/actions/deploy-database/action.yml`

**Interfaces:**
- Consumes: `is_owner()`, `staff_audit`, `distributors`, `distributor_publisher_defaults`, `distributor_publishers()`.
- Produces:
  - `catalog_marker` (one row, `id int primary key check (id = 1)`), no grants; `_is_catalog() returns boolean`
    (internal, `exists` on it); `mark_catalog() returns void` granted to `service_role` only, idempotent.
  - `_defaults_now() returns jsonb` (internal): the Defaults shape from the tables.
  - `_defaults_changes(p_from jsonb, p_to jsonb) returns jsonb` (internal): the Changes shape. Granted nowhere; shared
    by Task 2.
  - `default_changes` table: `id bigint generated always as identity primary key`, `changes jsonb not null`,
    `changed_at timestamptz not null default now()`, `updated_at timestamptz not null default now()`; everyone may
    `select` (the copy reads it with the anon key, as it reads the defaults).
  - `default_draft` table (catalog use only; one row, `id = 1`): `version int`, `base jsonb`, `target jsonb`,
    `updated_by uuid`, `updated_at`, `reach jsonb`, `reach_version int`, `reach_at timestamptz`,
    `reach_started_at timestamptz`. No grants; read and written only through the functions below.
  - Owner-only, catalog-only, granted to `authenticated`:
    - `catalog_defaults() returns jsonb`: `{ distributors: [{ key, name, status, titles, default_rank }], defaults,
      draft: null | { version, target, changes, by, at, stale }, reach: null | { version, at, started_at, shops },
      last: { at, by } | null }`. `stale` is true when `base` no longer equals `_defaults_now()`. `titles` counts
      listings not withdrawn. `last` is the newest `staff_audit` row with `table_name` `distributor_defaults`.
    - `save_default_draft(p_target jsonb, p_version int) returns jsonb` (`catalog_defaults()`): `p_version` null makes
      the draft (base = `_defaults_now()`, version 1); otherwise it must equal the stored version, else
      `Someone else changed this draft. Refresh and try again.` Version goes up by one and the reach is cleared. A
      target equal to the base deletes the draft. Refused: a rank list that isn't exactly the active distributors, a
      publisher key not in `distributor_publishers()` (except one already in the defaults), a format other than
      `issues`/`trades`, an unknown, `other` or `coming_soon` distributor.
    - `discard_default_draft() returns jsonb` (`catalog_defaults()`).
    - `start_default_reach(p_version int) returns int`: stamps `reach_started_at = now()` for that version and returns
      it; refuses a stale draft (`The defaults changed since this draft was started. Discard it and start again.`) or
      another version (the message above).
    - `apply_default_draft(p_version int, p_unchecked_ok boolean default false) returns jsonb`
      (`catalog_defaults()`), all in one transaction, refusing in this order: version mismatch; stale draft; no reach
      for this version (`Check Reach first.`); `reach_at` older than one hour
      (`The reach is more than an hour old. Check Reach again.`); a shop with `ok: false` and not `p_unchecked_ok`
      (`Some shops couldn't be checked. Confirm to apply anyway.`). Then writes ranks and publisher rows (insert, or
      update to the new distributor, null for a removed default), one `staff_audit` row (`table_name`
      `distributor_defaults`, `action` `update`, summary `[{ key, label, changed: { <rank|issues|trades>: { from, to } } }]`
      with values as `distributor_settings` writes them: rank as a comma-joined key list, a removed default as
      `ranked` for issues and `issues` for trades), one `default_changes` row, and deletes the draft.
  - Service-role only: `catalog_save_reach(p_version int, p_reach jsonb) returns boolean`: stores `reach`,
    `reach_version`, `reach_at = now()` only when `p_version` is the draft's version; false otherwise (thrown away).

- [ ] **Step 1: Write the failing test** `catalog_defaults.test.sql`. Distributors `prh` (rank 1), `lunar` (2),
  `snS` coming soon; defaults `dc:issues → lunar`, `titan comics:issues → lunar`; one owner, one non-owner staff
  member. Assert:
  - without `catalog_marker` every owner function raises `Only the master catalog has these defaults.`; after
    `mark_catalog()` (twice, no error) a non-owner gets `Owners only.`;
  - `catalog_defaults()` gives `defaults` = `{"ranks":{"prh":1,"lunar":2},"publishers":{"dc:issues":"lunar","titan comics:issues":"lunar"}}`
    and `draft` null;
  - `save_default_draft` with `dc:trades → prh` and null version gives version 1 and `changes`
    `[{"what":"trades","publisher":"dc","from":null,"to":"prh"}]`; saving again with version 1 gives 2; saving with
    version 1 again raises the "Someone else" message; saving the base deletes the draft;
  - ranks `{lunar:1, prh:2}` gives the change `{"what":"order","from":["prh","lunar"],"to":["lunar","prh"]}` first;
    ranks missing `prh`, or naming `snS`, are refused;
  - `apply_default_draft` refuses with no reach; `catalog_save_reach(1, …)` on version 2 returns false and stores
    nothing; with a reach for the right version, a shop `ok: false` needs `p_unchecked_ok`; a reach dated 61 minutes ago
    is refused; after an `update distributor_publisher_defaults` behind the draft's back, `draft.stale` is true and
    Apply refuses; a good Apply writes the tables, one audit row and one `default_changes` row with the same changes,
    and leaves no draft;
  - a removed default (`dc:issues → null`) updates the row to a null distributor, never deletes it.
- [ ] **Step 2:** Run it. Expected: FAIL (functions missing).
- [ ] **Step 3: Write the migration.** `default_changes` gets the `updated_at` trigger the other copied tables use, and
  an `updated_at` index for the copy's cursor. `save_default_draft` and `apply_default_draft` take the draft row
  `for update` first.
- [ ] **Step 4: Mark the catalog on deploy.** In `deploy-database/action.yml`, after `supabase db push`, when
  `CATALOG_URL` is empty (this is the catalog), call the Management API query endpoint as `tools/order-rule.mjs` does,
  with `select public.mark_catalog();`. Echo `Marked the master catalog`.
- [ ] **Step 5:** Run the test, then all SQL tests. Expected: all `ok`.
- [ ] **Step 6:** Commit: `feat: the catalog's distributor defaults can be changed through a draft`.

### Task 2: What a change does in a shop, and the shop's note

**Files:**
- Create: `supabase/migrations/20270517000000_default_change_notes.sql`, `supabase/tests/default_change_notes.test.sql`,
  `supabase/tests/default_change_notes_sessions.test.sql` (copy the two-session pattern of
  `order_choices_sessions.test.sql`)

**Interfaces:**
- Consumes: Task 1's `_defaults_now()`, `_defaults_changes()`, `default_changes`; `order_choices()`, `_order_moves()`,
  `_title_locked()`, the `distributor_rule` row.
- Produces:
  - `_effective_choices(p_keys text[]) returns jsonb` (internal): Effective choices for the given `publisher:format`
    keys plus `order`.
  - `_with_defaults(p_changes jsonb, p_side text) returns void` (internal): writes the `from` or `to` side of each change
    into `distributors.default_rank` and `distributor_publisher_defaults`. Only ever called inside a block that is then
    rolled back.
  - `default_change_preview(p_changes jsonb) returns jsonb`, `service_role` only: `{ rule_on, reached: [changes],
    titles, customers, copies }`. In a `begin … exception` block: `set local lock_timeout = '5s'`, read the effective
    choices and the set of titles where `_order_moves(null)` has `differs and not locked`; apply `to`; read both again;
    raise a private SQLSTATE to roll back, keeping the values. `titles` = titles in the after set and not the before
    set; `customers` and `copies` = open lines on those titles, counted as `distributor_off_preview` counts them. With
    the rule off: `rule_on` false, `reached` `[]`, numbers 0, and no titles read.
  - `catalog_apply_default_changes(p_rows jsonb) returns jsonb` (`service_role`): upserts `default_changes` by `id`, the
    result shaped as the other `catalog_apply_*` functions (`inserted`, `updated`, `unchanged`, `failed`, `error`).
  - `default_change_notes` table: `change_id bigint primary key references default_changes`, `settled_at`,
    `reached jsonb not null default '[]'`, `dismissed_at`, `dismissed_by uuid`. Staff read.
  - `settle_default_changes() returns int` (`service_role`): oldest unsettled change first. If the shop's defaults now
    match every `to` value: `reached` = the changes whose effective value differs between `from` applied and the current
    defaults (worked out in a rolled-back block, as above), `[]` with the rule off. If they don't match: settle with
    `[]` when a newer change exists or the change is 7 days old; otherwise leave it. Returns how many it settled.
  - `dismiss_default_change(p_change bigint) returns void`, staff, granted to `authenticated`.
  - `admin_startup()` gains `default_notes: [{ id, changed_at, reached, effective }]`, the undismissed notes with a
    non-empty `reached`, newest first, at most 3; `effective` is `_effective_choices()` for the reached keys, so the
    note can name the shop's new order.

- [ ] **Step 1: Write the failing test** `default_change_notes.test.sql`. Defaults as in Task 1; rule on; titles
  `DC Trade` (Lunar and PRH, trades, 1 customer reserving 2 copies), `DC Issue` (Lunar and PRH, issues), `Held` (both
  listings, already differing before the change: held by a passed cutoff), `Sent` (both, trades, copies sent). Assert:
  - `default_change_preview('[{"what":"trades","publisher":"dc","from":null,"to":"prh"}]')`: `rule_on` true, `reached`
    that change, `titles` 1, `customers` 1, `copies` 2; afterwards the defaults, titles and `updated_at` are exactly as
    before (nothing written);
  - the same with the shop's own `dc` trades choice `lunar`: `reached` `[]`, `titles` 0;
  - an order change `prh,lunar → lunar,prh` with the shop ranking Lunar first already: `reached` `[]`; without that
    override: reached, and `DC Issue` is not counted (DC issues follow the publisher default, not the order);
  - with the rule off: `rule_on` false, zeros;
  - settling: apply the change row and the new defaults, run `settle_default_changes()`: one note with `reached` that
    change; `admin_startup()` lists it until `dismiss_default_change`; a change row arriving before its defaults is
    left unsettled; a second change on the same setting arriving with it settles the first with `[]`; a change 8 days
    old and unmatched settles with `[]`; with the rule off, settled with `[]`;
  - a customer can't read `default_change_notes` or call `dismiss_default_change`.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3: Write the sessions test.** Session A updates `distributors` (as `catalog_apply_distributors` does) and
  holds the transaction; session B calls `default_change_preview`. B fails within 6 s with a lock timeout, A commits
  normally, and nothing B touched changed.
- [ ] **Step 4: Write the migration.** `_with_defaults` and the preview take no lock on the `distributor_rule` row and
  write no title. Replace `admin_startup()` from its current definition.
- [ ] **Step 5:** Run both tests, then all SQL tests. Expected: all `ok`.
- [ ] **Step 6: Time it** on 12,000 made-up titles, 5,000 with both listings: `default_change_preview` for one trades
  change and for an order change. Expected: under 20 s each (the job runs it, not a signed-in request). Put the
  numbers in the report.
- [ ] **Step 7:** Commit: `feat: shops work out a default change's reach and keep a note of it`.

### Task 3: The hourly copy carries default changes

**Files:**
- Modify: `supabase/functions/catalog-sync/sync.js`, `supabase/functions/catalog-sync/index.ts`,
  `supabase/functions/catalog-sync/sync.test.js`

**Interfaces:**
- Consumes: Task 2's `catalog_apply_default_changes`, `settle_default_changes`.
- Produces: `STREAMS.default_changes = { path: 'default_changes', select: 'id,changes,changed_at,updated_at', id: 'id',
  rpc: 'catalog_apply_default_changes', label: 'Default changes', optional: true }`; `LISTS` gains `'default_changes'`
  right after `'publisher_defaults'`.

- [ ] **Step 1: Write the failing tests** in `sync.test.js`: `LISTS` has `default_changes` directly after
  `publisher_defaults`; a missing `default_changes` table on the catalog is skipped (null, no cursor saved), as for the
  other optional lists; `summaryAll` prints `Default changes: 1 new` for one inserted row.
- [ ] **Step 2:** Run `node supabase/functions/catalog-sync/sync.test.js`. Expected: FAIL.
- [ ] **Step 3: Add the stream**, and in `index.ts` call `settle_default_changes` after `refresh_order_choices`
  succeeds. A missing function (`PGRST202`, `42883`) is ignored; any other error goes in the run's result as the
  refresh's errors do, without failing the copy.
- [ ] **Step 4:** Run `npm test`. Expected: PASS.
- [ ] **Step 5:** Commit: `feat: the hourly copy brings default changes and settles their notes`.

### Task 4: The reach job and the Worker route that starts it

**Files:**
- Create: `tools/default-reach.mjs`, `tools/default-reach.test.mjs`, `.github/workflows/default-reach.yml`,
  `worker/default-reach.js`, `worker/default-reach.test.js`
- Modify: `worker/index.js`

**Interfaces:**
- Consumes: Task 1's `catalog_defaults`-backing tables via `catalog_save_reach`; Task 2's `default_change_preview`;
  `serviceClient`, `catalogShop` from `tools/catalog-job.mjs`.
- Produces:
  - `tools/default-reach.mjs`: `export async function checkReach({ version, shops, catalog }, { client, log })` returns
    `{ saved: boolean, shops: [{ id, name, ok, rule_on, reached, titles, customers, copies, error? }] }`. Reads the draft
    from the catalog with the service client (`default_draft`, refusing when its version isn't `version`), runs
    `default_change_preview` in each non-catalog shop of `shops.json` one after another, then `catalog_save_reach`. A
    shop that throws is `{ ok: false, error }` and the rest go on. `log` gets only
    `Checked N shops; M couldn't be read.` or `The draft changed; nothing saved.`
  - Workflow `default-reach.yml`: `workflow_dispatch` input `version` (string, required); `concurrency` group
    `default-reach`, `cancel-in-progress: true`; runs `main`'s tool only (as `order-rule.yml`), needs
    `SUPABASE_ACCESS_TOKEN`, installs `@supabase/supabase-js`.
  - `worker/default-reach.js`: `export const DEFAULT_REACH_PATH = '/__default-reach'`;
    `export async function defaultReach(request, shop, env, fetchFn = fetch)`: POST only, body `{ version }` (a
    positive integer). The caller's token must pass the catalog's `is_owner` (as `catalog-import.js` checks `is_staff`):
    401 without a token, 403 `Only the catalog's owners can check the reach.` Dispatches `default-reach.yml` on `main`
    with `{ version: String(version) }`; 202 `{ started: true }`; 502 when GitHub refuses; 404 when `GITHUB_TOKEN` or
    `GITHUB_REPO` isn't set, with the same wording as `catalog-import.js`.
  - `worker/index.js` routes it for `shop.catalog === true` only, next to `CATALOG_IMPORT_PATH`.

- [ ] **Step 1: Write the failing tests.** `default-reach.test.mjs`, with a fake `client`: two shops, the second throws;
  result has one `ok: true` and one `ok: false`, `catalog_save_reach` called once with version 3, and every `log` line
  matches `/^(Checked \d+ shops; \d+ couldn't be read\.|The draft changed; nothing saved\.)$/` (no shop ids); a draft
  at version 4 saves nothing. `default-reach.test.js`: GET is 405; no token 401; `is_owner` false 403; version `0` or
  `"x"` 400; a good call posts to `…/actions/workflows/default-reach.yml/dispatches` with
  `{"ref":"main","inputs":{"version":"3"}}` and answers 202.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Write the tool, the workflow and the route.** The tool's CLI reads `--version`, builds clients with
  `serviceClient`, and exits 1 when the draft changed.
- [ ] **Step 4:** Run `npm test`. Expected: PASS.
- [ ] **Step 5:** Commit: `feat: a job that checks a default change's reach in every shop`.

### Task 5: Differences, note text and reach state (no DOM)

**Files:**
- Create: `admin/default-changes.js`, `admin/default-changes.test.js`

**Interfaces:**
- Consumes: `distributorName` from `admin/distributors.js`.
- Produces:
  - `defaultChanges(base, target) -> Change[]`: the same answer as `_defaults_changes()` (same order).
  - `noteText(change, { dists, publishers, effective }) -> string`, `publishers` being `[{ key, name }]`:
    - to a distributor: `Pullwise changed the default for DC trades to PRH; your DC trades now go to PRH.`
    - issues to null: `Pullwise removed the default for DC issues; your DC issues now go to the first distributor in your list that carries them.`
    - trades to null: `Pullwise removed the default for DC trades; your DC trades now go where your DC issues go.`
    - order, the shop now ordering from two: `Pullwise changed the default order: PRH now comes before Lunar.`; from
      three or more: `Pullwise changed the default order: yours is now PRH, Lunar, Simon & Schuster.` (from
      `effective.order`).
  - `reachState({ draft, reach, now }) -> 'none' | 'running' | 'failed' | 'ready' | 'old'`: `running` from
    `reach_started_at` until a reach for `draft.version` arrives or 10 minutes pass (`failed`); `old` after one hour.
  - `reachRow(shop) -> { name, rule, follows, titles, customers, copies }` for the table: rule off gives
    `Rule off: nothing moves now; follows the new default when switched on.` in `follows`; `ok: false` gives
    `Couldn't check`.

- [ ] **Step 1: Write the failing tests** with those exact strings, plus: a publisher key with no name in `publishers`
  falls back to the key; a distributor key with no name falls back to the key; `reachState` at 9:59 is `running` and
  at 10:01 `failed`; a reach for an older version is `running`, not `ready`.
- [ ] **Step 2:** Run `node admin/default-changes.test.js`. Expected: FAIL.
- [ ] **Step 3: Write `admin/default-changes.js`.**
- [ ] **Step 4:** Run `npm test`. Expected: PASS.
- [ ] **Step 5:** Commit: `feat: wording and state for default changes`.

### Task 6: The catalog's Distributors tab

**Files:**
- Create: `admin/sections/catalog-defaults.js`
- Modify: `admin/sections/settings.js`, `admin/sections/settings-distributors.js` (export the ranked list and All
  Changes pieces it already has, so both tabs share them), `admin/admin.css`, `admin/style-guide.html`

**Interfaces:**
- Consumes: Task 1's functions, Task 4's `/__default-reach`, Task 5's helpers, `distributor_publishers()`.
- Produces: `mountCatalogDefaults(pane, { sb })`. `settings.js` mounts it in the Distributors tab when `IS_CATALOG`,
  and `mountDistributors` otherwise; its hint for the catalog: `The defaults every shop follows unless its owner
  changed that setting. Changes wait until you check their reach and apply them.`

- [ ] **Step 1:** Read `admin/style-guide.html`, and the shops' tab, which this one copies in look.
- [ ] **Step 2: Build it.** Owner only (others see the existing owner-only sentence). Sections, top to bottom:
  - **Distributors**: name, titles, status as a pill (read-only).
  - **Default Order**: the shared ranked list with up and down arrows over active distributors.
  - **Default Publisher Choices**: rows from the target, Issues From and Trades From menus (trades offer **Same as
    issues**; issues offer **First in the list** for no default), **Remove**, and **Add a Publisher** picking from
    `distributor_publishers()`.
  - Each edit calls `save_default_draft` with the version it has; the "Someone else" refusal reloads with that message.
  - With a draft, a bar: `N changes not applied`, each change as one line (`defaultChanges` wording through
    `changeText`), **Check Reach**, **Apply** (enabled only when `reachState` is `ready`), **Discard**. A stale draft
    says `The defaults changed since this draft was started. Discard it and start again.` and offers only **Discard**.
  - **Check Reach**: `start_default_reach`, then POST `/__default-reach` with the token; poll `catalog_defaults()`
    every 10 s while `running`; `failed` shows `The check didn't finish.` with **Try Again**; `ready` shows the reach
    table (Shop, Rule, Follows, Titles That Move, Customers, Copies) and a total line.
  - **Apply** with a `Couldn't check` shop asks first (`openDialog`): `N shops couldn't be checked. Apply anyway?`, then
    calls with `p_unchecked_ok`. After Apply: `Applied. Shops get it with their next hourly update.`
  - "Last changed by … on …" and **All Changes** from `staff_audit` rows with `table_name` `distributor_defaults`.
- [ ] **Step 3: Style guide.** Add the pending-changes bar and the reach table (both themes, mobile breakpoint).
- [ ] **Step 4:** Run `npm test`. Expected: PASS (consistency: no inline style, guide lists the new pieces).
- [ ] **Step 5: Check the look** with the `site` preview server (`.claude/launch.json`) on `admin/style-guide.html`
  only: the new pieces in both themes and at the mobile breakpoint. The screen itself is first used on the live
  catalog at release (draft and Discard only), because the local admin talks to the live databases.
- [ ] **Step 6:** Commit: `feat: the master catalog's Distributors tab`.

### Task 7: The note in a shop's admin

**Files:**
- Modify: `admin/admin.js`, `admin/index.html`, `admin/sections/settings.js`, `admin/admin.css`,
  `admin/style-guide.html`

**Interfaces:**
- Consumes: Task 2's `admin_startup().default_notes` and `dismiss_default_change`; Task 5's `noteText`.
- Produces: `#admin-change-notes` under `#admin-notice`: one `admin-notice admin-notice--change` per note, each
  `noteText` line of its `reached`, a **Review Distributor Settings** link to `#settings/distributors` (owners only)
  and **Dismiss**. `settings.js` opens the Distributors tab when the route is `settings/distributors`.

- [ ] **Step 1:** Read the style guide's notice and banner pieces.
- [ ] **Step 2: Build it.** Names for `noteText` come from `loadDistributors` and the notes' own keys; a failed
  dismiss leaves the note and shows the error beside it. Nothing shows on the catalog.
- [ ] **Step 3: Style guide.** Add `admin-notice--change`.
- [ ] **Step 4:** Run `npm test`. Expected: PASS.
- [ ] **Step 5: Check the look** on `admin/style-guide.html` with the `site` preview server, both themes. The note is
  first seen live on demo at release.
- [ ] **Step 6:** Commit: `feat: shops see when a Pullwise default change moved their orders`.

### Task 8: Help, smoke check, docs, and the whole thing end to end

**Files:**
- Modify: `admin/help/articles/settings.js`, `admin/smoke.js`, `SETUP.md` (the Worker's `GITHUB_TOKEN` now also starts
  `default-reach.yml`), `docs/superpowers/specs/2026-12-10-distributors-per-shop-design.md` (Rollout: 2d points here)

- [ ] **Step 1: Help.** In the Distributors part of Settings help: what the note means and that overriding a setting
  keeps it; for the catalog only, how drafts, Check Reach and Apply work.
- [ ] **Step 2: Smoke.** `admin/smoke.js` calls `catalog_defaults` on the catalog (owner) and checks `admin_startup`
  has `default_notes` on a shop.
- [ ] **Step 3: End to end on a local database pair** (a catalog and a shop, `tools/test-db.sh` style): draft a DC
  trades change, run `checkReach` against the local shop, apply, run one copy, `settle_default_changes`; the shop's
  `admin_startup` has the note and its titles moved as the reach said.
- [ ] **Step 4:** Run `npm test` and all SQL tests. Expected: PASS.
- [ ] **Step 5:** Commit: `docs: help and setup for catalog distributor defaults`.

## Release (after merge, each with Don's OK)

1. Deploy as usual; check the catalog's database step logged `Marked the master catalog`.
2. Open the catalog's Distributors tab; it shows today's defaults and no draft.
3. On demo's admin, check no note shows (no change has been applied yet).
4. Try a draft that changes nothing real (for example a default for a publisher no shop carries), Check Reach, read the
   table, then **Discard**. Applying a real change is Don's call.
5. Rebuild and republish the design system (`tools/design-system/README.md`): the style guide changed.
