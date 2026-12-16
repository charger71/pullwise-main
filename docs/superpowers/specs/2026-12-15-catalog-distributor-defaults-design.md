# Catalog distributor defaults: step 2d

Step 2d of [Distributors per shop](2026-12-10-distributors-per-shop-design.md) (its Rollout, "2d"). That design
and its amendments still hold; this one settles what it left open for 2d. Approved by the owner 2026-12-15.

## Why

Every shop follows the master catalog's distributor defaults unless its owner changed that setting (2a, 2c): the
default order (PRH first, then Lunar) and the default publisher choices (DC issues and trades → Lunar, Titan → Lunar).
Today those defaults can only be changed by a database migration. Pullwise needs to change them itself, for every
shop at once, when the market moves (PRH starts carrying DC issues; Simon & Schuster arrives), without a code release
and without catching shop owners off guard.

## Goals

- **The master catalog's admin edits the defaults**: the default order of the distributors and the default publisher
  choices (issues and trades). Only the catalog's owner can.
- **A change shows its reach before it is applied**: per shop, whether the shop follows that default, and how many
  titles not yet sent would move.
- **Shops a change moves are told**, in their own admin, with a link to override it.
- **Every change is recorded**: who, when, what it was, what it became.

## Non-goals

- Closing a distributor or changing its status (step 3). The status shows read-only.
- Adding a distributor. That stays a registry row added by migration, with its importer and order file.
- Emailing owners about a change.
- Changing a shop's own settings from the catalog.
- Per-location defaults.

## Anti-goals

- A shop's orders moving without its owner being able to see why.
- A reach that says "nothing moves" when titles will move.
- Shop names, customers or per-shop numbers in the public GitHub Actions logs.
- A half-applied change, where some defaults changed and others didn't.

## Approaches considered

1. **Check, then apply (chosen).** Changes wait on the screen. **Check Reach** starts a GitHub job that reads every
   shop's database and writes the reach back to the catalog; the screen shows it, then **Apply** saves. Exact numbers,
   reusing the pattern the daily status email and the distributor-rule preview already use. Costs a minute or two per
   check.
2. **Save, then tell.** Save at once; each shop works out what moved after its next hourly copy and shows its note. No
   cross-shop job, but Pullwise sees the reach only after the fact.
3. **A daily snapshot of each shop's settings** kept in the catalog (the status email already reads them), so the
   screen could say which shops follow a default without a job. Stale for up to a day, and still can't count the
   titles that would move. Dropped.

## Design

### Where things live today (for the builder)

- Defaults: `distributors.default_rank` and `distributor_publisher_defaults` (`publisher_key`, `format`,
  `distributor`) in every database; the catalog's rows are the source, and `catalog-sync` copies them to shops with
  `catalog_apply_distributors()` and `catalog_apply_publisher_defaults()` (`20270506000000_catalog_apply_rule.sql`).
  After each hourly copy a shop runs `apply_order_choices()`, so a changed default already reaches shops on its own.
- Shop overrides: `shop_distributors` and `shop_publisher_choices`; a missing row follows the default (2c).
- The shops' Distributors tab: `admin/sections/settings-distributors.js`, `admin/distributors.js`.
- The catalog admin is the same admin with `IS_CATALOG` true (`js/config.js`, set by `worker/shop-page.js`).
- Starting a GitHub job from the catalog's admin: `worker/catalog-import.js` (the Worker checks the caller is staff,
  then dispatches a workflow with its `GITHUB_TOKEN`). Reading every shop: `tools/catalog-job.mjs`
  (`serviceClient`), as `tools/shop-status.mjs` and `tools/order-rule.mjs` do.

### The catalog's Distributors tab

In the catalog's Shop Settings, laid out like the shops' own tab and built from the same pieces
(`admin/style-guide.html`):

- **Distributors**: one row per distributor with its name, title count and status (read-only).
- **Default Order**: the ranked list with up and down arrows, as on the shops' tab. Only active distributors are ranked.
- **Default Publisher Choices**: publisher, Issues From, Trades From ("Same as issues" for trades with no row of its
  own), a Remove action, and **Add a Publisher** picking from the catalog's publisher keys.
- **Changes wait.** Editing doesn't save. A bar shows "N changes not applied", with **Check Reach**, **Apply** and
  **Discard**. Apply stays disabled until a reach has been checked for exactly these changes; editing again clears the
  reach.
- **History**: "Last changed by … on …" and All Changes, as on the shops' tab.

### Check Reach

- The pending change is saved in the catalog as a draft (one at a time, the catalog owner's). Check Reach asks the
  Worker to start a GitHub workflow; the Worker checks the caller is the catalog's owner, as `catalog-import.js` checks
  staff.
- The job reads every shop in `shops.json` (not the catalog) and, for each, works out:
  - whether the distributor rule is on;
  - for each changed default, whether the shop follows it (has no override for it);
  - with the rule on, how many titles not yet sent would move to another distributor, and how many customers and
    copies are reserved on them. This must be exact: the same answer `apply_order_choices()` would give with the new
    defaults. It must write nothing to the shop (left to the builder: a read-only function that takes the proposed
    defaults, or a transaction that is rolled back).
- It writes the reach to the catalog (draft id, per shop, when checked) and logs only counts of shops, never names or
  per-shop numbers. A shop it couldn't read is shown as "Couldn't check", and Apply then needs a second confirmation.
- The screen polls and shows a table: Shop, Rule, Follows, Titles That Move, Customers, Copies. A shop with the rule
  off shows "Rule off: nothing moves now; follows the new default when switched on."
- The reach goes stale: if a default changes another way, or more than an hour passes (one hourly copy), Apply asks
  for a new check *(my call)*.

### Apply

- One function in the catalog applies every pending change at once (all or nothing), records one history row per
  changed setting in `staff_audit` (as 2c: `default:` history format, table `distributor_settings`), and records a
  **default change** row (what changed, from, to, when) that the hourly copy carries to shops.
- Nothing else is pushed: shops pick the new defaults up with their next hourly copy, and `apply_order_choices()`
  moves the titles, exactly as today.

### The note to shops

- After a copy brings a default change, a shop works out from its own settings whether it follows that default and
  its rule is on. If so, its admin shows owners and staff a notice: "Pullwise changed the default for DC trades to PRH;
  your DC trades now go to PRH." with a link to Shop Settings → Distributors, where the owner can override it.
- Dismissing it is per shop. Shops that override the setting, or have the rule off, see nothing.
- The note names the setting, not titles; how many titles moved shows on the Distributors tab's history line.

### Details settled after the builder check

All *(my call)*; the owner approved the design before these were added.

- **Mode is out of scope.** A shop's per-distributor choice (order, ask in store, don't show) has no catalog default to
  change; 2d changes only the default order and the default publisher choices.
- **Follows, for the order.** A shop overrides ranks one distributor at a time. The new default order is merged with
  the shop's own ranks the same way `order_choices()` already merges them. A shop "follows" a change to the order when
  its **effective** order (the one it actually uses) changes. A shop whose own ranks fix the same order follows
  nothing.
- **A note only when something changed for the shop.** The default change row carries each changed setting's old and
  new value. A shop shows a note only when its effective setting changed (its rule on, no override), whether or not a
  title moved that hour. Wording for the order: "Pullwise changed the default order: PRH now comes before Lunar."
  A shop whose rule is off when the change arrives gets no note, and none later: switching the rule on has its own
  preview.
- **A shop gets a change whole.** The default lists can arrive in separate parts of a copy. A shop shows the note only
  once its defaults match every new value in the change row, so it never claims something that hasn't landed. A
  mixed state lasts at most until the next copy, and `apply_order_choices()` runs after each copy as today.
- **Reach is against each shop's own copy.** A shop behind on its copy is checked as it is. Its sync status shows on
  the daily status email.
- **One draft, shared by the catalog's owners.** It stores the values it would set and the values it started from.
  Any catalog owner sees and edits the same draft. It never expires; Discard deletes it. If the defaults change some
  other way (a migration), the draft shows as out of date and must be checked again. Apply is refused if its base no
  longer matches.
- **The job.** The Worker starts it with the draft's id and version, after checking the caller is a catalog owner. It
  runs from `main` only, like the other jobs. A newer Check Reach supersedes the older one: the result is stored
  against the draft version, and a result for an older version is thrown away. If no result arrives within ten
  minutes, the screen says "The check didn't finish" with **Try Again**.
- **Staleness.** A reach is good for an hour, or until the draft or the defaults change. A shop switching its rule on
  or off within that hour isn't tracked.

### Data (left to the builder: names, indexes, RLS)

- Catalog only: the draft change and its reach.
- Catalog and every shop (synced like the defaults): default change rows.
- Every shop: which default change notes it has dismissed.

## Constraints

- The usual: one database per shop, migrations canary (`demo`) first, `npm test` rules, style guide in the same change,
  databases deployed before the Worker.
- The repository and its Actions logs are public: no shop names, customer data or per-shop numbers in logs.
- The 8-second limit on signed-in requests: the reach runs in the job, not in a request.
- The existing hourly copy and `apply_order_choices()` carry the change; 2d adds no second path that moves titles.

## Left to the builder

- How the job computes "would move" without writing, as long as it matches `apply_order_choices()` exactly.
- The workflow's name and inputs, polling interval, and how the screen shows a job still running.
- Where the notice sits in the admin (the existing `admin-notice` area is the first choice).
- Help articles (catalog-only text in Settings help) and the help capture walk-through for the new tab.
