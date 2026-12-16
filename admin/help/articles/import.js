// Help article: see admin/help/topics.js. Markdown, as admin/help/markdown.js reads it.
export default String.raw`
**Import** (owners only) brings in titles and pull lists from spreadsheets. Most shops rarely need it: the catalog fills **Titles** by itself.

![Import → Import Files](import-files)

## Import Files

For titles the catalog doesn't carry, drop in a Lunar, PRH or Funko sheet, or any spreadsheet with a Title column. You see what will change before anything is saved.

A book you already have from another distributor isn't added twice: the sheet's code, price and dates are kept as a second distributor on the same title. Which distributor orders go to is decided as on [Titles](#help/titles): by **Shop Settings → Distributors** when your shop has distributor choices turned on, else the first one imported stays (except that Lunar takes over DC titles PRH brought in first). A Funko list or a sheet with no distributor of its own never adds one.

## Pull Lists

For a shop moving to Pullwise: bring in every customer and the series they take, from one spreadsheet, once.

1. **Get the sheet ready.** **Download Sample CSV** shows the columns. One row per customer and title, or all their titles in one cell, both work.
2. **Check the columns** the import guessed.
3. **Match Titles** to series. **Needs a look** lines show the closest match; pick one or skip. Choices are remembered for next time.
4. **Check the customers.** Each is marked **New** or **In Pullwise** (same email or phone).
5. **Save.** Nothing is saved until you press Save, and saving sends no email.

## Always Skip

Publishers, series and words to leave out of every import, for things you never carry. Incentive and "N COPY" covers are always skipped.

![Import → Always Skip](import-skip)

:::catalog
## Left Out (Master Catalog)

On the master catalog, **Left Out** lists what the daily PRH and Lunar imports didn't take, and why: ratio covers, store and convention exclusives, retailer bundles, titles on the Always Skip list, and titles whose UPC or ISBN is already on another title from the same distributor. A book a second distributor also lists isn't left out: it's kept as that distributor's listing on the same title. Each run replaces its own list, and emails it (with a CSV) to the address set for the daily imports. Search by title or code to find out why a book isn't in the catalog, and **Export CSV** for a spreadsheet.
:::

**Recent Runs** keeps a record of each import.
`;
