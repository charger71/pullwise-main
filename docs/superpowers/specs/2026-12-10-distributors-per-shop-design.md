# Distributors per shop: who a shop orders from, and what happens when one closes

Date: 2026-12-10 · Status: approved by the owner, amended 2026-12-13 and twice on 2026-12-14 (steps 2b and 2c)

Mockups: [admin](../mockups/distributors-admin.html), [storefront](../mockups/distributors-storefront.html),
screenshots in [mockups/distributors-shots/](../mockups/distributors-shots/).

## Amendment, 2026-12-13

Found while planning the first release of step 2 (`docs/superpowers/plans/2026-12-13-distributor-rule-step-2a.md`).
Where the text below says otherwise, this section wins; the passages it contradicts have been corrected.

1. **The chosen listing lives in the title's existing fields** (`distributor`, `sku`, `retail_price`, `foc_date`,
   `release_date`), not in new columns beside them. Everything that reads a title's distributor, code, price or dates
   is then right without being changed. What the title had before the rule is kept in `home_distributor` and
   `home_sku`, for the per-shop switch.
2. **Publishers are grouped by the functions the database already has** (`publisher_group`, `publisher_family`), not
   a new synced table. "DC Black Label" already becomes `dc`. A new imprint that needs grouping takes a small migration.
3. **The settings history uses the existing staff audit log**, not a new table (2c).
4. **A title already sent stays wholly with its distributor until it arrives.** The design also said copies added
   later would go to the new distributor, which would split one title over two order files.
5. **A title already out takes only the new distributor and code** (for re-orders), not its dates or price.
6. **A shop's hand-typed date or price stays until that same field changes in the catalog.** Today any change to the
   title puts all of them back. This also makes it safe to have a shop re-read the whole catalog, which settles the
   late-deploy point left open by step 1.
7. **A listing the catalog moves to another title moves in shops too**, which settles the other open point.

What the live catalog showed on 2026-12-13 (118 titles with two listings):

- The first defaults move **four titles**, not none: three Titan books go from PRH to Lunar, and one DC comic entered
  by hand under Other goes to Lunar.
- The choice moves real dates. Where Lunar and PRH both list a book, PRH gives **no cutoff on 33** and an **earlier
  cutoff on 67** (usually a week). A shop choosing PRH for DC trades will see those without a cutoff under "No cutoff".
  The settings in 2c must say so.
- PRH's order file needs no change: its code matches the listing's code on all 3,489 PRH titles and every shared book.

## Amendment, 2026-12-14, step 2b

Settled while planning step 2b (`docs/superpowers/plans/2026-12-14-distributor-enforcement-step-2b.md`) and approved by
the owner. Where the text below says otherwise, this section wins; the passages it contradicts have been corrected.

1. **The note shows on every title the shop can't order, not only open pre-orders.** New This Wednesday goes by release
   date, so an Ask in store title would otherwise appear there as if it were on the shelf.
2. **"Don't show" also takes titles already on the shelf off the site**, because it covers browsing, search and New This
   Wednesday. The turn-off dialog in 2c must say so.
3. **A customer who already reserved the title can lower the quantity or remove it, but not raise it.**
4. **A follow never swaps in another cover.** If the main cover can't be ordered, the follow skips that issue.
5. **A series whose open issues all say Ask in store shows the note instead of Follow.** Existing follows stay, and start
   adding issues again if the shop can order them later. Artists can always be followed, as their books span publishers.
6. **The Follows page says "New issues: Ask in store"**, or "Some new issues: Ask in store" when only some can't be ordered.
7. **The note appears only on reservations not ordered yet.** Copies already on order or ready for pickup never say it.
8. **The app's "Notify Me When It's In" is not offered on these titles**, and a request made earlier waits. Titles turn
   "new" by date alone, so it would announce books the shop never ordered.

## Amendment, 2026-12-14, step 2c

The owner's decisions from planning step 2c (`docs/superpowers/plans/2026-12-14-distributor-settings-step-2c.md`). Where
the text below says otherwise, this section wins; the passages it contradicts have been corrected.

1. **Distributors is its own tab in Shop Settings, and each change saves at once.** Titles move in the same second or two,
   so there is no Save button there.
2. **While a shop's rule is off, the tab says only "Distributor choices aren't turned on for this shop yet. Contact
   Pullwise to turn them on."** Choices that do nothing would mislead.
3. **A title the shop can't order leaves Store Order and Place Order**, so nobody orders it by mistake. Its reservations
   are in **Can't Order**. Titles already sent to a distributor stay in Place Order until they arrive.
4. **Can't Order has a Mark Ordered button per title**, for copies the shop gets another way. They then follow the usual
   path: Ordered, Received, Picked Up.
5. **Store copies on those titles are not ordered either.** The turn-off dialog says how many.
6. **My Pull List's estimated total leaves out Ask in store lines** not ordered yet, and says so.
7. **New shops start with the rule on.** Setup asks which distributors they use. Nothing can move, as they have no titles
   yet.
8. **Turning a distributor back on doesn't bring everything back.** A title that moved to another distributor, and whose
   cutoff at the first one has passed, stays where it is. The dialog says so.

## Why

Every Pullwise shop gets the whole master catalog today, and every title is ordered through whichever single
distributor the catalog gave it. Three things need more than that:

1. **A shop that doesn't order from Lunar.** It can't stop customers reserving Lunar titles it will never order.
2. **Distributors go out of business** (as Diamond did). When one closes, shops must keep working: their customers'
   reservations must not vanish, and books other distributors carry must keep being ordered.
3. **More distributors are coming.** Simon & Schuster (manga) is the next likely one. Adding a distributor must not
   mean rebuilding how ordering works.

Going out of business is the failure we design for: a slow, one-time switch. A distributor's site being down for a day
during an order week is **not** in scope.

## Goals

- **Defaults come from the master catalog, and each shop can override them** (owner's decision, 2026-12-10).
  Pullwise sets the ranked order and the publisher choices (issues and trades) once, in the master catalog's admin;
  every shop follows them. A shop owner overrides any single setting in Shop Settings, and can return it to the
  default. A setting a shop hasn't overridden follows later changes to the default.
- Each shop chooses, per distributor: **We order from them**, **Show, ask in store**, or **Don't show**.
- A title carries **one listing per distributor** that lists it (code, price, dates). A book Lunar and PRH both list
  stays orderable for a shop that uses either one.
- When a shop uses more than one distributor that carries a book, the order goes to:
  1. the shop's **publisher choice** for that book's publisher and format (issues or trades), if it has one and that
     distributor lists the book;
  2. otherwise the first distributor in the shop's **ranked order** that lists the book.
  There is no per-title choice.
- A title no distributor the shop uses carries can't be added to a pull list or followed, and shows "Ask in store" or
  is left out, per the shop's choice. **The database enforces this**, not only the buttons.
- Pullwise can mark a distributor **closed** for every shop at once. Each owner is then asked what customers should
  see; until they answer, the default is "Show, ask in store".
- **Publishers move between distributors without anyone changing a setting** (owner's decision, 2026-12-10). When a
  distributor stops listing a book it used to list, that listing is **withdrawn** and orders go to the next listing
  the shop uses. When a publisher's new books start coming only from a distributor a shop doesn't use, the shop's
  owner gets a **publisher moved** note in the admin.
- Existing reservations are never removed or changed by any of this. Staff get a **Can't order** list to act on.
- Adding a distributor later is: a registry row, its importer, its order file. Settings, ordering, storefront and
  closing work for it without further change.

## Non-goals

- Switching distributors per title, by staff.
- Automatic failover during an order week (site outages).
- Pullwise placing orders with distributors. Staff still upload or paste the export files.
- The Simon & Schuster importer and order file. That is a follow-up project built on this one.
- Comparing prices or discounts between distributors.
- Filtering the hourly catalog copy per shop. Every shop keeps copying the whole catalog (see Approaches).

## Anti-goals

- A customer's reservation silently disappearing, or being moved to another distributor after it was sent.
- A title showing an "Add to pull list" button the database then refuses.
- A shop's storefront losing titles overnight because Pullwise closed a distributor, before the owner chose.
- A setting that misses books because a publisher's name is spelled differently on one sheet.

## How it works for the owner (mockups)

0. **Master catalog → Distributors** (screenshot 0): Pullwise sets each distributor's status (active, coming soon,
   closed), the default ranked order and the default publisher choices. Shops get them with the hourly copy.
1. **Shop Settings → Distributors** (its own tab, screenshot 1), where each change saves at once: every setting shows
   the catalog default ("Default: Lunar") until the owner picks something else; a changed setting has **Use default** to go back. It holds: one row per distributor with the three choices; a
   ranked list of the distributors the shop orders from; a **Publisher choices** table with an Issues and a Trades column ("DC: issues → Lunar, trades → PRH"), with
   publishers picked from a list, not typed. Distributors not yet available show "Coming soon".
2. **Turning one off** (screenshot 2): choosing anything but "We order from them" opens a dialog with this shop's own
   numbers (titles from that distributor; how many another distributor the shop uses also carries; how many become
   unorderable; customers and copies already reserved on those; store copies that won't be ordered) and asks: show with
   "Ask in store", or don't show. It also says what turning the distributor back on later won't undo.
3. **Ordering → Can't Order** (screenshot 3): titles with open reservations that no distributor the shop uses
   carries. Per title: customers, copies, **Who Ordered**, **Mark Ordered**. Nothing is removed automatically.
4. **Title Info** (screenshot 4): a Distributors table listing every listing (distributor, code) and which one this
   shop's orders go to, with the reason (publisher choice or ranked order).
5. **A distributor closes** (screenshot 5): we mark it closed once. Every shop's admin shows a banner and a dialog
   with the same question as step 2. "Ask me later" keeps the default (Show, ask in store) and the banner.
6. **Storefront** (screenshot 6): an unorderable title shows an "Ask in store" note where the buttons were, or is left
   out of browsing, search and New This Wednesday. Its look is designed in the storefront's style
   during building; the mockup's dashed box is a placeholder.

## Approaches considered

**A. Each shop copies only the titles its distributors carry.** The hourly copy filters per shop; turning a
distributor on later re-runs the copy for it. Keeps shop databases lean, but switching on is slow and every switch
needs a catch-up run.

**B. Every shop copies everything; buttons and listings are switched per shop (chosen).** No change to what is
copied. Switching is instant, a distributor closing is one flag. Costs: every shop holds titles it can't order, so
every reservation path, staff list and export must respect the setting, and the database must refuse what the
buttons hide.

**C. Shops read the master catalog directly instead of copying it.** Most flexible, but each shop has its own
database and reservations, pull lists and orders all point at the shop's own titles: a rebuild. Dropped.

The owner chose **B**, with the storefront behaviour a per-shop choice asked at the moment it matters.

For which distributor gets an order when several carry a book, three options were weighed: a ranked list only; a
ranked list plus publisher choices; and that plus a per-title switch. The owner chose **ranked list plus publisher
choices, no per-title switch**, and then (2026-12-10) to split each publisher choice into **issues** and
**trades**, because the overlap between Lunar and PRH is collected editions: PRH generally carries only trades of
the publishers Lunar carries (DC above all), so a shop using both may want DC issues from Lunar and DC trades from PRH.

## Design

### Where things live today (for the builder)

- Master catalog: the `catalog` shop in `shops.json`. Daily imports `tools/lunar-auto-import.mjs` and
  `tools/prh-auto-import.mjs` write to it via `js/import/apply.js`. Every shop copies it hourly through the
  `catalog-sync` Edge Function and `catalog_apply()` (latest version in
  `supabase/migrations/20270423000000_canceled_titles.sql`).
- `items.distributor` (`lunar` / `prh` / `other`) and `items.sku` hold **one** listing per title. When Lunar lists a
  DC title PRH listed first, `takesOver()` in `js/import/apply.js` moves the title to Lunar and PRH's code is lost.
- Distributor names are fixed in database checks (`items.distributor` in `20261012000000_init.sql`;
  `order_submissions.distributor` and `_order_check()` in `20270403000000_shop_ordering.sql`), and indexes assume
  one listing per title (`items_distributor_sku_key`, `items_upc_idx`, `items_foc_distributor_idx`). The names are
  also fixed in `admin/sections/reservations.js`, `store-order.js` and `admin/order-export.js` (Lunar FOC edits CSV,
  PRH cart paste).
- Adding to a pull list is checked by `_pull_list_problem()` (latest in `20270313000000_pull_list_cap_1000.sql`).

### Data

- **`distributors`** (new, in every shop's database; the master catalog's copy is the source and is synced like titles):
  `key` (text, `lunar`, `prh`, …), `name`, `status` (`active` / `coming_soon` / `closed`), `closed_on`. Replaces the
  fixed lists in checks and code.
- **`item_listings`** (new): one row per title per distributor: `item_id`, `distributor`, `stock_code`, `full_title`
  (the distributor's own wording), `price_usd`, `initial_order_date`, `foc_date`, `on_sale_date`, `sales_status_code`,
  `updated_at`, `last_seen_on` (the last import that listed it) and `withdrawn_on` (set when the distributor stops
  listing it; see below). Unique on (`distributor`, `stock_code`). The columns use COMET's names
  ([COMET catalog format](2026-12-13-comet-catalog-format.md)); on `items` the same facts keep today's names (`sku`,
  `retail_price`, `release_date`). The importers write listings instead of
  overwriting the title's single distributor; `takesOver()` becomes "add a Lunar listing" and no code is lost.
  `items.distributor` / `items.sku` stay during the move (see Rollout) and are then derived or dropped.
- **Catalog defaults** (new, in the master catalog, synced to every shop like titles): the default rank of each
  distributor and default publisher choices as (`publisher_key`, `format`, `distributor`). The first defaults, which
  keep ordering as it is today: **DC issues and trades → Lunar**, **Titan Comics → Lunar** (the only other publisher
  both list: 10 titles in the 2026-12-10 data, against 493 Titan titles from Lunar and 14 from PRH), then PRH before
  Lunar for everything else *(my call; Pullwise can change them at any time)*.
- **Shop overrides** (new, per shop): per distributor a `mode` (`order` / `ask_in_store` / `hide`) and a `rank`;
  **publisher choices** as (`publisher_key`, `format`, `distributor`), `format` being `issues` or `trades`; a
  trades row is optional and, when missing, trades follow the issues choice. Only what the owner changed is stored; a
  missing row means "use the catalog default", and **Use default** deletes the row. A distributor with no row is treated as `order` if
  active (so existing shops keep working unchanged), and as `ask_in_store` if closed.
- **Publisher key:** a normalized publisher name with imprints grouped under the parent, e.g. "DC Black Label" → `dc`.
  Built by the functions the database already has (`publisher_group`, `publisher_family`), shared by the importers
  and the database; a new imprint that needs grouping takes a small migration (amendment 2). `items.publisher_name` and `items.imprint_name` (stored from step 1) hold what the
  distributor sent: PRH names the publisher and the imprint separately, Lunar sends one name. Owners pick from the keys present in their catalog.

### The one rule: which listing a shop orders from

The rule reads the **effective settings**: the shop's override where it has one, otherwise the catalog default.

One database function, e.g. `item_order_listing(item_id)`, returns the listing this shop orders the title from, or
none:

1. Listings that are not withdrawn, whose distributor is `active` and the shop's mode is `order`.
2. If the title's publisher key has a publisher choice for its format and that distributor is among them, that one.
   **Format** comes from the category the importers already give each title (`js/import/distributors.js`: PRH's
   Format column, CB → comics, TR/HC/BX → trades; Lunar's titles by words like TP, HC, GN, VOL): `comics` is
   issues; `trades` and `omnibuses` are trades; any other category follows the issues choice. The catalog's
   category is used, not a shop's own recategorizing. (An ISBN is not a reliable sign: PRH lists some comics with
   ISBNs, and Lunar lists trades with UPCs.)
3. Otherwise the one with the lowest shop rank.
4. None left → the title is **unorderable** for this shop, and its storefront treatment is the mode of the best
   listing it has (`ask_in_store` wins over `hide`).

Until a title is out, it stays with the distributor it is with when the chosen listing's cutoff has passed, its own is
later (or it has none) and the shop can still order it there.

Everything uses this function: `_pull_list_problem()` refuses unorderable titles; series and artist follows skip
them when adding new issues; the order screens, `_order_rows()` and the export files group titles by the chosen
listing's distributor and use its code; the customer's "Add by" date and the order cutoff use the chosen listing's
`foc_date`.

### Orders already sent stay put

Once a cutoff is marked ordered, `order_submission_lines` already records what was sent, and its submission
(`order_submissions.distributor`) records which distributor it went to. Each sent line also gains the code it was
sent under (new column), and later changes (a setting, a closing, a new listing) never move it.
Only titles not yet sent follow the current rule.

### When a publisher moves to another distributor

Example: BOOM! moves from PRH to Lunar.

- **New books** appear only on Lunar's sheets and get only a Lunar listing. Shops ordering from Lunar order them
  there; others see "Ask in store" or nothing, per their setting. Publisher choices that name PRH fall back to the
  next distributor, because a choice only applies when that distributor lists the book.
- **Withdrawn listings.** Each daily import records which books it listed (`last_seen_on`). A listing the
  distributor's data no longer shows is marked `withdrawn_on`, but **only when the book is still inside the window that
  import covers** (PRH: on sale in the next 13 weeks; Lunar: the FOC and release sheets it reads). A book that has just
  moved past the window is not withdrawn. A withdrawn listing is skipped by the rule, so books listed by both during
  the switch move to Lunar once PRH stops listing them. If the distributor lists the book again, `withdrawn_on` is
  cleared. Lines already sent stay with the distributor they went to.
- **Safety:** withdrawal is decided **per sheet**: books are withdrawn only against a sheet (or PRH API window) that
  was read in full in that run. One Lunar sheet failing to download among many withdraws nothing from that sheet's
  books. An import that read no data at all (an API error) withdraws nothing. The
  import's run log reports how many listings it withdrew, and an unusually large number (a whole publisher at once)
  is called out in the run's email, so a feed problem isn't mistaken for a move *(threshold left to the builder)*.
- **Publisher moved note.** After each daily import, the master catalog works out, per publisher key, which
  distributors list its books with FOC dates in the coming weeks. When a publisher that was listed by one distributor
  is now listed only by another, it records a **publisher move** (publisher, from, to, date), synced to shops with
  the catalog. A shop that doesn't order from the new distributor shows its owner an admin banner: "BOOM! books now
  come only from Lunar, which you don't order from. They show as Ask in store." with links to Shop Settings →
  Distributors and Ordering → Can't Order. Dismissing it is per shop. Shops that do order from the new
  distributor get nothing: their orders move on their own.
- **No false alarms:** a move is recorded only once the new distributor has listed the publisher's books for at least
  two weekly runs and the old one has listed none in that time. A publisher with a gap in its schedule, or a new
  imprint not yet in the publisher mapping (it gets its own key until mapped), is not a move *(exact wait left to the
  builder)*.
- **Withdrawn is not canceled** *(my call)*. Today no import cancels anything: a title is canceled only by hand,
  as Canceled in the master catalog, which carries to shops (`20270423000000_canceled_titles.sql`). That stays. A
  withdrawal never cancels a title or a reservation. When every listing of a title is withdrawn, the title becomes
  unorderable (it shows in Can't order) and the catalog's run email lists it, so Pullwise can check with the
  distributors and mark it Canceled by hand if it is.

### Closing a distributor

Done on the master catalog's Distributors screen (screenshot 0): set its status to **Closed**. That stops its
daily import, syncs to every shop with the next hourly copy, removes it from Place Order and the exports (except
titles already sent to it, which stay until they arrive), and makes its listings unusable. Titles with
another listing a shop uses move to it automatically. Shops with no setting for it get "Show, ask in store" and see the banner and dialog until the owner saves a choice.

### Storefront and app

The title data the storefront already reads gains `orderable` (and, when not, `ask_in_store` or hidden). Cards, the
details dialog, series pages, search and the app show "Ask in store" in place of **Add to pull list**, **Add all
covers** and **+ Follow** on unorderable titles, or leave hidden ones out (amendments 1, 2, 5 and 8 of step 2b). The weekly email only lists a customer's
own lines, so it needs no filtering; it shows the "Ask in store" note on lines not ordered yet (amendment 7 of step 2b).
My Pull List's estimated total leaves those lines out and says so (amendment 6 of step 2c).

### Admin

- Shop Settings → **Distributors** tab (owner only), as in screenshot 1.
- The turn-off and closed dialogs, as in screenshots 2 and 5; the closed banner uses `admin-notice`.
- Ordering → **Can't Order** tab, as in screenshot 3, plus **Mark Ordered**.
- Title Info → **Distributors** table, as in screenshot 4.
- Place Order and Reservations' distributor lists come from `distributors`, without closed ones or ones the shop
  doesn't order from, and open on the shop's first-ranked distributor instead of Lunar. Place Order keeps one the shop
  no longer uses while titles already sent to it haven't arrived.
- New pieces (ranked list, publisher choices table, "Ask in store" note) go in `admin/style-guide.html` and the
  storefront rules in the same change, per `CLAUDE.md`.

### Code that must change with it (code check, 2026-12-12)

A search of every file that reads a title's distributor or code found these, beyond what is named above. Each would
break or misbehave if left as it is.

**Breaks on day one if missed (rollout step 1):**

- **The importers' duplicate skip.** `planImport()` in `js/import/apply.js` leaves out any title whose UPC or ISBN is
  already on another title ("Already in from another distributor" on Import → Left Out), not only the DC titles
  `takesOver()` handles. It must become "add this distributor's listing to the existing title"; otherwise PRH's
  listings of DC trades are never written and "DC trades → PRH" does nothing. Left Out keeps the reason only for
  true duplicates within one distributor's data.
- **prh-sync.** `supabase/functions/prh-sync` (today via `prh_sync_batch`; from step 1 via `prh_sync_titles`) updates `items` directly with PRH's dates and
  retail price every hour. It must update the PRH **listing** instead, or it overwrites the dates of titles a shop
  orders from Lunar. Until step 2 makes titles take their dates from the chosen listing, it also keeps updating the
  title when the title's distributor is still PRH, so PRH titles don't stop getting date and price fixes in between.
- **Shop copies following the catalog's distributor.** `catalog_apply()` (since
  `20270412000000_catalog_follows_distributor.sql`) switches a shop's linked title to the catalog's distributor and
  code, and matches a shop's own titles on `distributor` + `sku`. Both go **in step 2, together with the rule**: until
  then `items.distributor` is what ordering uses, so a shop that stopped following would send a DC title Lunar took over
  to PRH. Step 1 only adds the listings copy. From step 2, listings are copied by (`distributor`,
  `stock_code`), shop titles are matched by `catalog_id`, then UPC, then ISBN, and the shop's chosen listing comes from the
  rule, not the catalog. The unique constraints `items_distributor_sku_key` and `items_upc_idx` are revisited with
  them.

- **Every shop recopying the whole catalog.** Any update to a title bumps its `updated_at` (the `items_touch`
  trigger, `20261012000000_init.sql`), and the hourly copy sends every title changed since its last run to every
  shop. So listings are copied as their **own list** in `catalog-sync` (with their own `updated_at`, like series and
  artists), the backfill writes only `item_listings`, and nothing in this design writes to the catalog's own titles
  in bulk, with one exception: the first imports after step 1 add page count, rating and the other COMET facts to the
  titles on their sheets, so shops copy those titles once. A chosen listing stored on a title is written only in a shop's own database, never in the catalog's,
  and that write must not count as a change the catalog sends on.

**Breaks quietly or slows down if missed (rollout step 2):**

- **Staff code search.** Admin search matches codes against the title's own `sku`, `upc` and `isbn`
  (`admin/filters.js`). It also searches every listing's code, so typing PRH's code for a title the shop orders from
  Lunar still finds it.
- **New shops.** `tools/add-shop.mjs` knows nothing about distributors, so a new shop would start ordering from all
  of them without being asked. Setting up a shop asks which distributors it orders from and stores the answer as
  that shop's overrides, with the rule on from the start (amendment 7 of step 2c); the owner can change it later in Shop
  Settings.

- **Speed.** The rule must not run per row in lists (storefront pages, Reservations, Place Order, the dashboard):
  that is the pattern that once timed out the dashboard (`20270321000000_counts_for_order_speed.sql`). Each shop's
  title stores its chosen listing (distributor, code, dates, price, orderable, storefront treatment), in the title's
  existing fields (amendment 1), refreshed by
  the hourly copy for changed titles and in full when the shop's settings or the catalog defaults change. Lists read
  the stored columns; `item_order_listing()` is what fills them and what the database checks call.
- **Dates moving when a title switches listings.** The delay note (`20270427000000_delay_notes.sql`, #362) and the
  New This Wednesday rule (`20270426000000_new_this_wednesday_follows_date.sql`, #361) are triggers on any later
  `release_date` on the title. A switch (a setting change, a withdrawal, a closing) can move the title's dates. For a
  title not yet sent that is a real change for this shop (it will come when the new distributor ships it), so the
  triggers telling customers once, as today, is right. For a title already sent the dates must not move: the refresh
  of the stored chosen listing never changes the distributor or code of a title with copies on order, and a title
  already out takes only the new distributor and code, not its dates or price (amendment 5). Date and price changes
  from the title's own distributor still reach it. A setting flipped by mistake and put back within the hour tells nobody, because the delay email
  already waits an hour.
- **Order file codes.** Each file takes its code from the title today: Lunar's FOC edits CSV uses `sku`
  (`lunarCode()` in `admin/order-export.js`), PRH's cart paste uses the UPC or ISBN, the general CSV and the order
  sheet PDF use SKU, then ISBN, then UPC (`order-export.js`), and the screens show `productCode()` (UPC, then ISBN,
  then SKU, `admin/order-columns.js`). All of them take the SKU from the chosen listing instead; Lunar's file must
  never get a PRH code or the reverse.
- **Re-orders.** The staff Re-order tab and customers re-ordering trades (`pull_list_reorder`) group and export by
  distributor too; they use the chosen listing (for trades, usually the shop's trades choice).
- **Restoring a backup.** Replace mode puts titles back before their listings, so the trigger that mirrors a title's
  listing stays off during a restore, and the sync restart every restore ends with fills in whatever is missing. A
  backup from before step 1 has no listings at all (step 1).
- **Sent lines' history.** The migration that adds the code to `order_submission_lines` fills it for existing
  lines from each title's current SKU (the distributor is already on the submission), so "orders already sent stay
  put" holds for past orders.

**Decided here** *(my call)*:

- **Public catalog feed** (`worker/catalog-feed.js`): `distributor` becomes the shop's chosen listing's
  distributor; titles the shop hides are left out of the feed, and "Ask in store" titles stay in it.
- **Titles CSV export** (`admin/sections/titles.js`): the Distributor and SKU columns give the shop's chosen
  listing. Its code comment about ComicStore's Import is out of date (ComicStore is retired) and is removed.

- **Pullwise changing a default** *(my call)*. Saving a change to a catalog default (a rank, a publisher choice) on
  the master catalog's Distributors screen first shows its reach: how many shops follow that default (have no
  override for it) and, per shop, how many titles not yet sent would move. Shops it changes get an admin note ("Pullwise
  changed the default for DC trades to PRH; your DC trades now go to PRH") with a link to override it. Closing a
  distributor already works this way.
- **Customers' follows** *(my call)*. When a followed series or artist has new issues the shop can't order, the
  customer's Follows page shows "New issues: Ask in store" on that follow, instead of the follow quietly adding
  nothing. Nothing is emailed.
- **A shop turning off every distributor** *(my call)*. Allowed, because a shop may order everything another way,
  but the dialog says plainly that no Lunar or PRH title can then be reserved online, with the shop's numbers, and
  needs a second confirmation.
- **History of changes** *(my call)*. Every change to a shop's distributor settings and to a catalog default is
  recorded (who, when, what it was, what it became) in the existing staff audit log (amendment 3), and shown on the
  Distributors tab as "Last changed by … on …", with the full list one click away. Owners and Pullwise can see why
  orders moved.
- **Turning it back off** *(my call)*. Each rollout step can be switched off, without a new migration except for step 1's
  triggers (`supabase/rollback/listing_triggers_off.sql`): step 1 by
  importers and `catalog_apply()` ignoring listings (titles still carry today's single distributor and SKU until
  step 2 ends); step 2 by a per-shop **order like today** switch (Pullwise only) that makes the rule return the
  title's original distributor and SKU, leaving settings and listings in place to switch back on; step 3 by turning
  off withdrawals and move detection in the importers. Removing `items.distributor` / `items.sku` waits until step 2
  has run in every shop without the switch for a few weeks.

**Also to update in the same changes:** help articles (Import, Ordering, Place Order, Receiving, Titles) and the
help screenshot walkthroughs (`tools/help-capture/walkthroughs.mjs`), `js/demo-data.js`, `admin/smoke.js`,
`tools/shop-status.mjs`, and Title edit's "Imported from …" note and Source line, which assume one distributor.

**Deploy order.** The Deploy workflow updates the canary (`demo`) first, then every other shop and the master catalog
together, so a shop can ask for a table or column the catalog doesn't have yet. `catalog-sync` must treat that as
"nothing yet" and still copy titles. A shop still on the old version isn't harmed: it names the columns it wants and
never sees the new ones. Don't merge while a daily import is due, since it writes the new columns as soon as it runs.

### Details settled after the builder check

Marked *(my call)* where Claude decided and the owner hasn't yet confirmed.

- **Titles with no Lunar or PRH listing are always orderable** *(my call)*. Titles added by hand, from a generic or
  Funko sheet, or with no distributor keep working exactly as today. The registry has a built-in **Other** entry with
  no mode, rank or closing; the rule treats "no listing" as Other. Place Order and the exports keep their Other and
  "no distributor" groups.
- **Shops can hold their own listings** *(my call)*. A shop's own Import screen and Title edit write listings in the
  shop's database. The hourly copy upserts the catalog's listings by (`distributor`, `stock_code`) and never deletes or
  overwrites a listing the catalog doesn't have, the same way `catalog_apply()` keeps a shop's own SKU today. A listing
  the catalog moves to another title moves in shops too (amendment 7).
- **Partly sent titles** *(my call)*. Copies already sent stay counted with the distributor they went to. The title stays wholly
  with its distributor until it arrives, so one title never splits over two order files (amendment 4); only
  re-orders take the new distributor and code (amendment 5). If the old distributor closed, the sent copies stay in **Place
  Order** until they arrive, so staff can follow up (amendment 3 of step 2c).
- **Staff can still add an unorderable title for a customer** *(my call)*, after a confirmation ("We don't order this
  from a distributor you use"), because "Ask in store" means the shop may get it another way. Such lines appear in
  **Can't order**. Customer paths (pull list add, add all covers, follows, customer re-orders) are refused by the
  database, except that a customer's existing reservation can be lowered or removed (amendment 3 of step 2b).
- **What the data shows today** (Lunar's sheets vs. the catalog's PRH titles, matched on UPC/ISBN, 2026-12-10): apart
  from DC, almost nothing is on both; Titan Comics had 10 titles on both. DC's overlap couldn't be measured from the
  catalog because `takesOver()` drops PRH's codes; per the owner, it is DC's trades.
- **Dates and price customers see** *(my call, not yet confirmed)*: those of the listing the shop orders from, so the
  "Add by" date, New This Wednesday and the price match the actual order. The shop's copy of a title takes them from
  its chosen listing when the hourly copy runs and again when its settings change (titles with sent copies keep
  theirs; see "Dates moving when a title switches listings").
- **Per shop, not per location** *(my call)*. Settings belong to the shop. Per-location choices are out of scope,
  following the multi-location decision to keep locations simple.
- **Customers still see their own reservations** on titles the shop has hidden *(my call)*: on their pull list, in
  the app and in their weekly email, with the "Ask in store" note. "Don't show" applies to browsing, search and New This
  Wednesday, not to a customer's own list.

## Rollout

Three steps, each shippable on its own:

1. **Listings.** Add `distributors` and `item_listings`; backfill a listing from every title's current distributor and
   SKU; the duplicate skip becomes "add a listing"; prh-sync writes the PRH listing; `catalog-sync` copies listings as
   their own list; sent lines get their code; titles gain the COMET facts the sheets already send. `distributors` is
   seeded in each shop by the migration. `catalog_apply()` still follows the catalog's distributor. Nothing changes
   for shops yet.
2. **The rule, in four releases**, each shipped alone and given its own plan when the one before it is live. A shop
   must not be able to turn a distributor off (2c) before the database and storefront respect it (2b). With the first
   defaults and no overrides, every shop orders as today.
   - **2a. Defaults, the rule, the hourly copy and the per-shop switch.** The catalog's ranks and publisher defaults,
     a shop's own choices, `order_choices()` and `apply_order_choices()` after each hourly copy, `catalog_apply()`
     matching titles by `catalog_id`, then UPC, then ISBN and copying listings by (`distributor`, `stock_code`). The
     per-shop "order like today" switch starts off (on for shops set up from step 2c), and with it off
     `catalog_apply()` behaves as today. A shop notices nothing; a few titles move when its switch goes on.
   - **2b. Enforcement.** The database refuses titles the shop can't order (`_pull_list_problem()`); "Ask in store"
     or hidden on the storefront, app, weekly email and catalog feed; follows skip them and say so.
   - **2c. Settings.** Shop Settings → Distributors, the turn-off dialog, Can't Order, Title Info's table, distributor
     lists in Place Order and Reservations, staff code search, titles export, settings history, distributors at shop
     setup, help and demo. The owner can choose.
   - **2d. The catalog's Distributors screen**, the reach of a default change and the note to affected shops.
     Pullwise can change defaults. Design: `2026-12-15-catalog-distributor-defaults-design.md`.
3. **Closing and moves.** The closed status, the banner and dialog, stopping the import; withdrawn listings (per
   sheet, apart from cancels); publisher moves and the note to affected shops.

The PRH codes lost to `takesOver()` so far are recovered by the next PRH import adding its listing again (PRH's import
looks 13 weeks ahead); older titles keep only their Lunar listing.

## Constraints

- Every shop has its own Supabase database and copies the catalog hourly; migrations must apply cleanly to each,
  canary (`demo`) first (see the migration merge-order note in project memory).
- `npm test` rules apply: tokens only, no inline styles in markup written by `js/` or admin sections, style guide
  kept in step, contrast in both themes, reduced-motion rules.
- Customers see the shop's brand; nothing here adds Pullwise branding to the storefront.

## Left to the builder

- Exact table and column names, indexes, and RLS policies (staff read, owner write for settings).
- How the publisher mapping is seeded (from today's distinct `publisher` values) and kept up to date.
- Whether `items.distributor` / `items.sku` are kept as a cached "default listing" or dropped after step 2.
- The storefront "Ask in store" design, within the storefront's tokens.
