# COMET as the catalog format

Date: 2026-12-13 · Status: part 1 is in the listings plan, part 2 waits

This replaces "Pullwise: COMET Standard as the Catalog Format" (2026-11-27). That plan renamed the catalog's columns
first. It was written before the [distributors per shop design](2026-12-10-distributors-per-shop-design.md), which
gives a title one listing per distributor, so some of its fields had no single right value on a title. The goal is the
same; the order and the place of some fields changed.

Checked against main at `ed8b5f6`, COMET v1.1.11 (its schema files on GitHub), Lunar's product data sheets from
October and November 2026, saved PRH API answers, and PRH's COMET guide (January 2025) with its sample file.

## Decisions

- Pullwise stores and publishes comics data under COMET's names and values (owner, 2026-11-27).
- **Part 1, with the distributor listings:** the new table uses COMET names from the start, and titles gain the COMET
  facts our sources already send. Built by the
  [step 1 plan](../plans/2026-12-12-distributor-listings-step-1.md) (owner, 2026-12-13).
- **Part 2, later:** rename the columns `items` already has. It waits until there are more shops in the pipeline and
  COMET files in hand (owner, 2026-11-27). It touches roughly 700 lines of code without counting `title`, plus the
  database functions, and shops see no difference.
- `start_year` is wanted (owner, 2026-11-27) and is part of part 2. It isn't in the published standard.

## Names

- Database columns use COMET names in snake_case: `PriceUSD` → `price_usd`, `OnSaleDate` → `on_sale_date`.
- Anything published under COMET (a feed or CSV export, part 2) uses the exact names: `PriceUSD`.
- Each COMET column's `comment on column` gives its exact COMET name.

## Where each field goes

What a distributor decides goes on its listing. What is true of the book whoever sells it goes on the title.

COMET itself assigns PriceUSD, OnSaleDate and FullTitle to the publisher. We keep them per listing because the
distributors' data differs in practice: each writes titles its own way, and their dates and prices can disagree.

### On `item_listings` (part 1)

| Column | COMET field | Lunar sheet | PRH API |
|---|---|---|---|
| `stock_code` | StockCode | ProductCode | UPC or ISBN |
| `full_title` | FullTitle | Title | `title` |
| `price_usd` | PriceUSD | RetailCost | USD price |
| `initial_order_date` | InitialOrderDate | InitialOrderDue | – |
| `foc_date` | FOCDate | FinalOrderCutoff | `focDate` |
| `on_sale_date` | OnSaleDate | InstoreDate | `onsale` |
| `sales_status_code` | SalesStatusCode | – | `saleStatus` |

### New on `items` (part 1)

| Column | COMET field | Lunar sheet | PRH API |
|---|---|---|---|
| `publisher_name` | PublisherName | Publisher | `publisher` |
| `imprint_name` | ImprintName | – | `imprint` |
| `page_count` | PageCount | NumberOfPages | `pages` |
| `media_rating` | MediaRating | Rating | `mediaRatingDesc` |
| `adult` | Adult | Adult | – |
| `primary_format_type` | PrimaryFormatType | CoverType, with our category | `format` |
| `series_type` | SeriesType | title text | title text, then `seriesFrequency` |
| `series_frequency` | SeriesFrequency | – | `seriesFrequency` |
| `max_issue` | MaxIssue | "(of N)" in the title | "(of N)" in the title |

### Already on `items`, renamed in part 2

| Today | COMET name | Note |
|---|---|---|
| `title` | `series_name` | |
| `issue_number` | `series_number` | COMET's is a number. Ours holds "3 (of 3)", "1 (one-shot)" and "1A", and the collector badges read that text. Stays text. |
| `variant` | `cover_description` | |
| `creators` | one column per role | `item_creators` already separates cover artists from other creators. PRH's one creator list has no roles; COMET's Contributor means "anyone else", so it isn't the place for it. |
| `sku`, `retail_price`, `release_date` | – | Not renamed: step 2 of the distributors work makes them the shop's chosen listing, or drops them. |

`isbn`, `upc`, `description` and `foc_date` already match.

### Pullwise's own, never renamed

- `publisher`: the short name shops and Always Skip rules use ("DC", "Marvel"). `publisher_name` holds the source's wording.
- `mature`: covers Lunar's Mature and Adult flags and "(MR)" titles, and drives "skip mature titles". COMET's Adult is
  explicit content only: in a November sheet Lunar flagged 69 of 350 titles Mature and 2 Adult.
- `status` (the shop's stock), `price`, `shop_price`, `category_id`, `cover_url`, `cover_thumb_url`, `badges`,
  `series_key`, `distributor`, and the shop's own flags.

## Values

- **Ratings.** Lunar's sheets write them many ways ("T", "T - TEEN", "T+-Teen Plus", "M-Mature", "E-Everyone").
  The common ones become COMET's values: Rated T, Rated T+, Mature, All Ages. COMET has a draft proposal
  (CCP-0003) with the same mapping for T and T+. A rating with no clear match ("MG-Middle Grade", "Kids to Adults") is
  kept as the source wrote it.
- **Unknown values are kept, never rejected.** PRH's own guide uses "Parental Advisory", which isn't in COMET's list. A
  strict check would throw away real books.
- **Barcodes** are text. PRH's sample was saved through Excel, which rounded every UPC, so a COMET reader must refuse
  a barcode written like `7.59606E+16`.

## Part 2, when it's time

1. **A COMET file reader**, found by its header (`UPC`, `FullTitle`, `StockCode`, `FOCDate`), writing the same fields as above.
2. **Rename the `items` columns** in three releases: add the new names beside the old with a trigger keeping them equal;
   move the code over; drop the old names. Plan for these first:
   - **Old backups.** `tools/restore.mjs` inserts by the column names in the backup, so once the old names are gone it
     needs a name map. Before that, a restore turns triggers off and leaves the new names empty.
   - **Deploy order.** Shops ask the catalog for columns by name. The catalog needs new columns before shops ask for
     them, and must keep old ones until no shop asks.
   - **Load.** Filling new columns marks every title changed, and every shop copies the whole catalog again.
   - **Other triggers.** The price trigger, the generated search columns, the series key and the date triggers all
     read the old names.
   - **Database functions.** Postgres doesn't check a function's text when a column is renamed, so a missed one fails
     only when it runs. Each needs a test that calls it.
3. **COMET names in the catalog feed and a CSV download.**
4. **`start_year`**, to tell relaunched series apart (Batman 2016 and 2025). A year in the title is reliable. The
   on-sale year of #1 is a guess, so mark guessed values and let staff correct them.

### Fields that wait for a source

- **`series_code`.** COMET says it is normally the first 11 digits of the UPC, but PRH's sample uses its own short
  codes. Store it per listing when a file brings it. Customers' follows stay on the series name: a relaunch can get a
  new code, and moving follows to it would drop those followers.
- **`variant_number`, `variant_type`, `variant_ratio`, `order_requirement_codes`.** Ratio covers are skipped before
  import today, so a ratio would never be stored. Bringing them in is its own decision.
- **`printing`, `cover_description`, `max_issue` from PRH's file.** Empty on every row of the sample, so titles still have
  to be split.
- **The whole source row** (`comet jsonb`). If it's wanted, keep it in the master catalog only; copying it to every
  shop makes each hourly copy much bigger.

## Where the files are

- **PRH.** The guide says the files are on the Catalog page of the retailer's own self-service account: monthly full
  files refreshed nightly, and weekly changes on Fridays. Withdrawn books stay in the file with a SalesStatusCode: CA
  cancelled, PP postponed, OP out of print. PRH's vendor page instead describes files pushed to you, with separate
  withdraw files. Download a current one to see which is true now.
- **PRH's API** feeds the daily import (the next 13 weeks) and the hourly date and price check. It isn't COMET, but fills most
  of the fields above.
- **Lunar** has a sample COMET file from July 2025 on COMET's GitHub. No public page says where retailers get it.

## Open questions

1. Lunar: where do retailers get the COMET file, and does it need a login? Ask the Lunar rep.
2. PRH: is the COMET file on our self-service account today, and does it match the 2025 guide?
3. When PRH's file and its API disagree on a date or price, which wins?
4. Should Pullwise ever store ratio covers, for example for staff only?

## Sources

- COMET data dictionary: https://docs.cometstandard.com/data-dictionary
- COMET schema, picklists and proposals: https://github.com/Comics-Industry-COMET-standard/COMET
- PRH vendor data feeds: https://www.penguinrandomhouse.biz/vendors/rhi_datafeeds
