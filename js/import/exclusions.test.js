import assert from 'node:assert/strict';
import { applyExclusions, autoBadges, parseSheet } from './distributors.js';

const item = (title, publisher, mature = false) => ({ sku: title, title, issue_number: '1', variant: null, publisher, mature });
const parsed = {
  distributor: 'lunar',
  items: [item('HELLBLAZER', 'DC'), item('BATMAN', 'DC'), item('CRIMINAL', 'Image', true), item('LOCKE & KEY (Hardcover)', 'IDW'), item('SAGA', 'Image')],
  skipped: [],
};
const titles = (r) => r.items.map((i) => i.title);

assert.equal(applyExclusions(parsed, []), parsed);
assert.deepEqual(titles(applyExclusions(parsed, [{ kind: 'publisher', value: 'dc comics' }])), ['CRIMINAL', 'LOCKE & KEY (Hardcover)', 'SAGA']);
assert.deepEqual(titles(applyExclusions(parsed, [{ kind: 'series', value: 'Hellblazer' }, { kind: 'series', value: 'locke and key' }])), ['BATMAN', 'CRIMINAL', 'LOCKE & KEY (Hardcover)', 'SAGA']);
assert.deepEqual(titles(applyExclusions(parsed, [{ kind: 'series', value: 'locke & key' }])), ['HELLBLAZER', 'BATMAN', 'CRIMINAL', 'SAGA']);
const mature = applyExclusions(parsed, [{ kind: 'mature', value: '' }]);
assert.deepEqual(titles(mature), ['HELLBLAZER', 'BATMAN', 'LOCKE & KEY (Hardcover)', 'SAGA']);
assert.equal(mature.skipped[0].reason, 'Mature title (excluded)');
const kw = applyExclusions(parsed, [{ kind: 'keyword', value: 'key' }, { kind: 'keyword', value: 'sag' }]);
assert.deepEqual(titles(kw), ['HELLBLAZER', 'BATMAN', 'CRIMINAL', 'SAGA']);
assert.equal(kw.skipped[0].reason, 'Title contains “key”');
console.log('exclusions ok');

// Funko pre-order list: figures differing only by Figure Type get their own SKU (the regular one keeps the plain
// SKU it was always imported under), and a row listed twice is dropped, for every kind of sheet.
const funkoHead = ['Release/By Date', 'Franchise', 'Pop Name/Wave', 'Figure Type', 'Distributor', 'MSRP (Est.)', 'Preorder Deadline'];
const funko = parseSheet([
  funkoHead,
  ['2026-12-01', 'Marvel', 'Venom', 'Pop! Deluxe', 'Funko', '$30', 'Open'],
  ['2026-12-01', 'Marvel', 'Venom', 'Pop!', 'Funko', '$12', 'Open'],
  ['2026-12-01', 'Marvel', 'Venom', 'Pop!', 'Funko', '$12', 'Open'],
  ['2026-12-01', 'Marvel', 'Carnage', 'Pop! Ride', 'Funko', '$40', 'Open'],
], { today: '2026-10-17' });
assert.deepEqual(funko.items.map((i) => i.sku), ['funko:marvel-venom--pop-deluxe', 'funko:marvel-venom', 'funko:marvel-carnage']);
assert.equal(funko.repeated, 1);
assert.deepEqual(funko.skipped.map((s) => s.reason), ['Listed twice in this sheet']);
const lunarHead = ['ProductCode', 'Title', 'RetailCost', 'Publisher', 'Description', 'FinalOrderCutoff', 'InstoreDate', 'UPC', 'ISBN', 'Writer', 'Artist', 'CoverArtist', 'Mature', 'Adult'];
const lunar = parseSheet([
  lunarHead,
  ['0926DC001', 'BATMAN #1 CVR A', '4.99', 'DC Comics', '', '2026-10-20', '2026-11-18', '', '', '', '', '', '', ''],
  ['0926DC001', 'BATMAN #1 CVR A', '4.99', 'DC Comics', '', '2026-10-20', '2026-11-18', '', '', '', '', '', '', ''],
], { today: '2026-10-17' });
assert.equal(lunar.items.length, 1);
assert.equal(lunar.skipped.at(-1).reason, 'Listed twice in this sheet');
console.log('sku repeats ok');

// Covers a shop can't promise a customer are never imported: ratio and unlock covers, store and convention
// exclusives. Direct Market and distributor exclusives are the comic-shop editions and Dynamic Forces titles a
// general release, so they come in.
{
  const row = (title) => [title, title, '4.99', 'Dynamite', '', '2026-10-20', '2026-11-18', '', '', '', '', '', '', ''];
  const r = parseSheet([lunarHead, ...[
    'BATMAN #1 CVR B 1:25 JIM LEE VAR', 'MURDER HOBO #3 CVR C 10 COPY BAGGS BROTHERS UNLOCK VAR',
    'BEN 10 #1 CVR ZM LUCAS LEE GARZA B&W TRADE DRESS DYNAMITE COM EXCLUSIVE VAR',
    'BLACK STAR #1 SDCC EXCLUSIVE MARTIN SIMMONDS CARDSTOCK VAR',
    'DF BATMAN #50 DF EXCLUSIVE VARIANT SIGNED', 'DF DNX #1 ARIEL DIAZ COMICXPOSURE EXCLUSIVE', // Dynamic Forces: general release
    'NARCO TP DIRECT MARKET EXCLUSIVE DANIEL HILLYARD POSSUM CVR', 'MARVEL DIMENSIONS HC LUNAR EXCLUSIVE EDITION',
    'BLUE LOCK ADVENT CALENDAR 24 DAYS OF EXCLUSIVE GIFTS', 'BEN 10 #1 CVR A LUCAS LEE GARZA',
  ].map(row)], { today: '2026-10-17' });
  assert.deepEqual(r.skipped.map((s) => s.reason), [
    'Incentive / ratio variant', 'Incentive / ratio variant',
    'Store / convention exclusive', 'Store / convention exclusive',
  ]);
  assert.equal(r.items.length, 6);
}
console.log('skipped covers ok');

// Badges a new title starts with, read from its title, issue number and cover variant.
const issue = (issue_number) => autoBadges({ title: 'X', issue_number }).includes('first_issue');
assert.deepEqual(['1', '01', '1 (of 4)', '1 (one-shot)', '1A'].map(issue), [true, true, true, true, true]);
assert.deepEqual(['10', '11', '1.5', '0', '21', null].map(issue), [false, false, false, false, false, false]);
assert.deepEqual(autoBadges(lunar.items[0]), ['first_issue']);
const badgesOf = (raw) => autoBadges(parseSheet([lunarHead, ['SKU1', raw, '4.99', 'DC Comics', '', '2026-10-20', '2026-11-18', '', '', '', '', '', '', '']], { today: '2026-10-17' }).items[0]);
assert.deepEqual(badgesOf('ABSOLUTE MARTIAN MANHUNTER #2 (OF 6) CVR A'), ['limited_series']);
assert.deepEqual(badgesOf('DC HORROR PRESENTS #1 (OF 4) CVR A'), ['first_issue', 'limited_series']);
assert.deepEqual(badgesOf('BATMAN DAY 2026 #1 (ONE-SHOT) CVR A'), ['first_issue', 'one_shot']);
for (const t of ['JOKER ONE SHOT CVR A', 'JOKER ONESHOT', 'JOKER 1-SHOT', 'JOKER 1 SHOT', 'JOKER (ONE SHOT)']) assert.deepEqual(badgesOf(t), ['one_shot'], t);
assert.deepEqual(badgesOf('BATMAN #423 FACSIMILE EDITION CVR A'), ['facsimile']);
assert.deepEqual(badgesOf('DC SUPER HEROES BLIND BAG FIGURE'), ['blind_bag']);
assert.deepEqual(badgesOf('MARVEL BLIND-BAGGED MINI COMICS'), ['blind_bag']);
assert.deepEqual(badgesOf('MARVEL MINI FIGURE BLIND BOX'), []);
assert.deepEqual(badgesOf('BATMAN #150 CVR A'), []);
assert.deepEqual(badgesOf('ONE PIECE SHOTS #3'), []);
console.log('auto badges ok');

// A Lunar or PRH column renamed is read under its new name; one that's gone leaves that field undefined (so a
// re-import keeps what titles have) and is listed for the preview. Only the code and title columns are required.
const lunarRow = ['0926DC002', 'SUPERMAN #3 CVR A', '$4.99', 'DC Comics', '<p>Up &amp; away</p>', '2026-10-20', '2026-11-18', '761941', '', 'Joe Writer', 'Ann Artist', 'Ann Artist', 'FALSE', 'FALSE'];
const renamed = parseSheet([lunarHead.map((h) => (h === 'RetailCost' ? 'SRP' : h)), lunarRow]);
assert.equal(renamed.distributor, 'lunar');
assert.equal(renamed.items[0].price, 4.99);
assert.deepEqual(renamed.columnsRenamed, [{ label: 'RetailCost', header: 'SRP' }]);
assert.deepEqual(renamed.columnsMissing, []);
const gone = ['RetailCost', 'Description', 'Writer', 'Mature', 'Adult'];
const keep = lunarHead.map((h, i) => (gone.includes(h) ? -1 : i)).filter((i) => i >= 0);
const missingCols = parseSheet([keep.map((i) => lunarHead[i]), keep.map((i) => lunarRow[i])]);
const m = missingCols.items[0];
assert.equal(missingCols.distributor, 'lunar');
assert.deepEqual(missingCols.columnsMissing, gone);
for (const f of ['price', 'description', 'mature']) assert.equal(m[f], undefined, f);
assert.equal(m.creators, 'Ann Artist');
assert.equal(m.release_date, '2026-11-18');
assert.equal(parseSheet([lunarHead, lunarRow]).items[0].mature, false);
// Still Lunar with FinalOrderCutoff renamed (it has InstoreDate and RetailCost), and the cutoff is read as "FOC Date".
const focRenamed = parseSheet([lunarHead.map((h) => (h === 'FinalOrderCutoff' ? 'FOC Date' : h)), lunarRow]);
assert.equal(focRenamed.distributor, 'lunar');
assert.equal(focRenamed.items[0].foc_date, '2026-10-20');
// No title column at all still stops the import.
assert.throws(() => parseSheet([lunarHead.map((h) => (h === 'Title' ? 'Blurb' : h)), lunarRow]), /Missing column "Title"/);
const prhHead = ['ISBN/UPC', 'Title', 'Subtitle', 'Creators', 'Imprint', 'Retail Price (US)', 'Format', 'FOC Date', 'On-Sale Date'];
const prh = parseSheet([prhHead.filter((h) => h !== 'Retail Price (US)'), ['9781779500001', 'SANDMAN VOL 1', '', 'Neil Gaiman', 'DC Comics', 'TR', '2026-10-20', '2026-11-18']]);
assert.equal(prh.distributor, 'prh');
assert.equal(prh.items[0].price, undefined);
assert.equal(prh.items[0].title, 'SANDMAN VOL 1 (Paperback)');
assert.equal(prh.items[0].description, undefined, 're-importing a PRH sheet keeps the description prh-sync added');
assert.deepEqual(prh.columnsMissing, ['Retail Price (US)']);
console.log('renamed and missing columns ok');

// COMET facts the sheets already send. A sheet without the new columns still parses, quietly, and those facts stay
// undefined; a blank cell is as unknown as a missing column.
{
  const head = [...lunarHead, 'InitialOrderDue', 'NumberOfPages', 'CoverType', 'Rating'];
  const row = (extra) => ['0926DC001', 'BATMAN #1 (OF 4) CVR A', '4.99', 'DC Comics', '', '2026-10-20', '2026-11-18', '', '', '', '', '', 'FALSE', 'FALSE', ...extra];
  const r = parseSheet([head, row(['10/22/2026', '32', 'SOFTCOVER', 'T+ - TEEN PLUS'])], { today: '2026-10-17' });
  assert.deepEqual(r.columnsMissing, []);
  const i = r.items[0];
  assert.equal(i.full_title, 'BATMAN #1 (OF 4) CVR A');
  assert.equal(i.publisher, 'DC');
  assert.equal(i.publisher_name, 'DC Comics');
  assert.equal(i.page_count, 32);
  assert.equal(i.media_rating, 'Rated T+');
  assert.equal(i.max_issue, 4);
  assert.equal(i.series_type, 'Limited Series');
  assert.equal(i.primary_format_type, 'CB');
  assert.equal(i.initial_order_date, '2026-10-22');
  assert.equal(i.adult, false, 'the sheet\'s plain answer');
  assert.equal(i.mature, false);
  assert.equal(parseSheet([head, row(['1/1/1900', '32', 'SOFTCOVER', 'T'])], { today: '2026-10-17' }).items[0].initial_order_date, undefined);
  // Blank cells are undefined (null would erase a stored fact)
  const blank = parseSheet([head, ['0926DC001', 'BATMAN #1', '4.99', ' ', '', '', '', '', '', '', '', '', '', '', '', '', '', '']], { today: '2026-10-17' }).items[0];
  for (const f of ['publisher_name', 'page_count', 'media_rating', 'adult', 'primary_format_type', 'initial_order_date', 'max_issue', 'series_type']) assert.equal(blank[f], undefined, f);
  assert.equal(blank.full_title, 'BATMAN #1');
  // Older sheet: no new columns
  const old = parseSheet([lunarHead, row([]).slice(0, lunarHead.length)], { today: '2026-10-17' });
  assert.deepEqual(old.columnsMissing, []);
  assert.equal(old.items[0].page_count, undefined);
  assert.equal(old.items[0].media_rating, undefined);
  assert.equal(old.items[0].initial_order_date, undefined);
  assert.equal(old.items[0].publisher_name, 'DC Comics');
  const noAdult = parseSheet([lunarHead.filter((h) => h !== 'Adult'), row([]).filter((_, k) => lunarHead[k] !== 'Adult').slice(0, lunarHead.length - 1)], { today: '2026-10-17' });
  assert.equal(noAdult.items[0].adult, undefined);
  // Wording that comes and goes between sheets must not change what is stored
  const fullOf = (title) => parseSheet([head, ['0926DC001', title, '4.99', 'DC Comics', '', '', '', '', '', '', '', '', '', '', '', '', '', '']], { today: '2026-10-17' }).items[0].full_title;
  assert.equal(fullOf("BATMAN #1 previously FOC'd on 9/1/26"), fullOf('BATMAN #1'));
  assert.equal(fullOf('Batman   #1  CVR A'), 'Batman #1 CVR A', 'spaces collapse, case stays');
  // InitialOrderDue placeholders and impossible dates are no date
  const orderOf = (v) => parseSheet([head, row([v, '32', 'SOFTCOVER', 'T'])], { today: '2026-10-17' }).items[0].initial_order_date;
  for (const v of ['1/1/1900', '1/1/00', '13/45/2026', '2/30/2026', 'soon']) assert.equal(orderOf(v), undefined, v);
  assert.equal(orderOf('1/1/2010'), '2010-01-01');
  // adult: TRUE / FALSE only
  const adultOf = (v) => parseSheet([lunarHead, ['0926DC001', 'BATMAN #1', '4.99', 'DC', '', '', '', '', '', '', '', '', '', v]], { today: '2026-10-17' }).items[0];
  assert.equal(adultOf('TRUE').adult, true);
  assert.equal(adultOf('FALSE').adult, false);
  assert.equal(adultOf('maybe').adult, undefined);
  assert.equal(adultOf('maybe').mature, false, 'mature is unchanged');
  assert.equal(adultOf('').adult, undefined);
  assert.equal(fullOf("previously FOC'd on 9/1/26"), undefined, 'only the note: no value, so the stored wording stays');
  const prhFull = (title) => parseSheet([prhHead, ['9781779500001', title, '', '', 'DC Comics', '$19.99', 'TR', '2026-10-20', '2026-11-18']]).items[0].full_title;
  assert.equal(prhFull("SANDMAN  VOL 1 previously FOC'd on 9/1/26"), 'SANDMAN VOL 1');
  assert.equal(prhFull('SANDMAN VOL 1'), 'SANDMAN VOL 1');
  // PRH sheet
  const p = parseSheet([prhHead, ['9781779500001', 'SANDMAN VOL 1', '', 'Neil Gaiman', 'DC Comics', '$19.99', 'TR', '2026-10-20', '2026-11-18']]).items[0];
  assert.equal(p.full_title, 'SANDMAN VOL 1');
  assert.equal(p.imprint_name, 'DC Comics');
  assert.equal(p.primary_format_type, 'TR');
  assert.equal(p.publisher, 'DC');
  assert.equal(p.series_type, undefined, 'series facts are for comics only');
  assert.equal(p.page_count, undefined);
}
// Digital editions (e-book EL, download DN or DG) are left out of a PRH sheet.
{
  const sheet = parseSheet([prhHead, ['9798217386475', 'POWER RANGERS GREEN #5', '', '', 'BOOM! Studios', '$4.99', 'EL', '', '2026-12-16'],
                                     ['84428401346805011', 'POWER RANGERS GREEN #5', '', '', 'BOOM! Studios', '$4.99', 'CB', '2026-11-16', '2026-12-23']]);
  assert.deepEqual(sheet.items.map((i) => i.sku), ['84428401346805011'], 'only the paper comic is imported');
  assert.deepEqual(sheet.skipped.map((s) => [s.sku, s.reason]), [['9798217386475', 'Digital edition']]);
}
console.log('comet facts ok');
