// A title already stored whose sheet row gives a UPC another title holds must not fail the import
// (items_upc_idx allows each UPC once): it keeps its stored UPC and everything else still refreshes.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { parseSheet } from './distributors.js';
import { planImport, applyImport, recordListings, upcClashLine, duplicateTitle, unchanged, withoutUnchanged, isPlaceholderCover, refreshPlaceholderCovers, fillMissingCovers, takesOver } from './apply.js';

/** Just enough of the Supabase client for planImport and applyImport, over rows in memory. */
function fakeClient(rows, { ruleError = null, codes = [] } = {}) {
  const upserts = [];
  const inserts = [];
  const updates = [];
  const listings = [];
  const rpcs = [];
  const reads = [];
  const tables = { items: rows, item_listings: codes };
  const from = (table) => ({
    select() {
      reads.push(table);
      const filters = [];
      const query = {
        eq: (k, v) => (filters.push((r) => r[k] === v), query),
        in: (k, vs) => (filters.push((r) => vs.includes(r[k])), query),
        then: (ok) => ok({ data: (tables[table] ?? []).filter((r) => filters.every((f) => f(r))), error: null }),
      };
      return query;
    },
    insert: async (batch) => (inserts.push(...batch), { data: null, error: null }),
    upsert: async (batch, opts) => (table === 'item_listings' ? listings.push({ batch, opts }) : upserts.push(...batch), { data: null, error: null }),
    update: (patch) => ({ eq: async (_k, id) => (updates.push({ id, ...patch }), { data: null, error: null }) }),
  });
  const rpc = async (name, args) => {
    rpcs.push({ name, args });
    if (name !== 'refresh_order_choices') return { data: args.p_rows.length, error: null };
    rpcs.writesBefore = inserts.length + upserts.length + updates.length + listings.length;
    return ruleError ? { data: null, error: { message: ruleError } } : { data: { moved: 2 }, error: null };
  };
  return { from, rpc, upserts, inserts, updates, listings, rpcs, reads };
}

const stored = () => [
  { id: 1, distributor: 'lunar', sku: 'XMAS', upc: '100', title: 'Christmas Special', issue_number: '1', variant: 'CVR A', cover_url: 'c' },
  { id: 2, distributor: 'lunar', sku: 'OWLS', upc: '200', title: 'Owls New House', issue_number: '1', variant: 'CVR A', cover_url: 'c' },
  { id: 3, distributor: 'lunar', sku: 'SAME', upc: '300', title: 'Same', cover_url: 'c' },
];
const sheet = (sku, upc, extra) => ({ sku, upc, title: sku, ...extra });

// The sheet gives XMAS the UPC that OWLS holds.
let plan = await planImport(fakeClient(stored()), { distributor: 'lunar', items: [sheet('XMAS', '200', { release_date: '2026-11-18' }), sheet('SAME', '300')] });
assert.equal(plan.upcClashes.length, 1);
assert.equal(plan.upcClashes[0].existingTitle.title, 'Owls New House');
assert.equal('upc' in plan.known.find((i) => i.sku === 'XMAS'), false, 'the clashing UPC is left out of the refresh');
assert.equal(plan.known.find((i) => i.sku === 'SAME').upc, '300', 'an unchanged UPC still goes through');
assert.equal(upcClashLine(plan.upcClashes[0]), "XMAS XMAS: the sheet's UPC 200 is already on Owls New House #1 CVR A");

// A move to a free UPC goes through, but only for the first of two rows wanting it.
plan = await planImport(fakeClient(stored()), { distributor: 'lunar', items: [sheet('XMAS', '999'), sheet('OWLS', '999')] });
assert.equal(plan.known.find((i) => i.sku === 'XMAS').upc, '999');
assert.equal('upc' in plan.known.find((i) => i.sku === 'OWLS'), false);
assert.equal(plan.upcClashes.length, 1);

// applyImport keeps the stored UPC, refreshes the rest and reports the clash.
const sb = fakeClient(stored());
const result = await applyImport(sb, { distributor: 'lunar', skipped: [], items: [sheet('XMAS', '200', { release_date: '2026-11-25' })] }, { today: '2026-11-06' });
assert.equal(result.updated, 1);
assert.equal(result.upcClashes.length, 1);
assert.equal(sb.upserts.length, 1);
assert.equal('upc' in sb.upserts[0], false, 'the upsert leaves the stored UPC alone');
assert.equal(sb.upserts[0].release_date, '2026-11-25');

// PRH serves "Cover Coming Soon" at a cover's address until the real one is up. It's never saved as a cover, and a
// title already showing it is fetched again (see PLACEHOLDER_COVERS).
const comingSoon = new Uint8Array(fs.readFileSync(new URL('./testdata/prh-cover-coming-soon.jpg', import.meta.url)));
const realCover = new Uint8Array(2048).fill(7);
const PH_URL = 'https://images.pullwise.shop/catalog/covers/prh/75960621146301921-88f89a9e1a.jpg';
assert.equal(isPlaceholderCover(PH_URL), true);
assert.equal(isPlaceholderCover('https://images.pullwise.shop/catalog/covers/prh/75960621146301911-3393d92f33.jpg'), false);
assert.equal(isPlaceholderCover(null), false);
assert.equal(unchanged({ title: 'CAP' }, { title: 'CAP', cover_url: PH_URL }), false, 'a placeholder cover counts as none, so the daily run picks the title up');

const prhStored = () => [{ id: 9, distributor: 'prh', sku: 'CAP19B', title: 'CAP', cover_url: PH_URL, cover_thumb_url: PH_URL.replace('.jpg', '-sm.jpg') }];
const prhSheet = (sku) => ({ distributor: 'prh', skipped: [], items: [{ sku, title: 'CAP', cover: { url: `https://images.penguinrandomhouse.com/cover/${sku}` } }] });
const stores = [];
const putMediaFake = async (_sb, path) => (stores.push(path), `https://images.pullwise.shop/catalog/${path}`);

// The real cover is up now: it replaces the stored placeholder.
let prhSb = fakeClient(prhStored());
let prhResult = await applyImport(prhSb, prhSheet('CAP19B'), { today: '2026-11-21', fetchRemote: async () => ({ bytes: realCover, type: 'image/jpeg' }), putMedia: putMediaFake });
assert.equal(prhResult.covers, 1);
assert.match(prhSb.upserts[0].cover_url, /covers\/prh\/CAP19B-[0-9a-f]{10}\.jpg$/);
assert.equal(isPlaceholderCover(prhSb.upserts[0].cover_url), false);

// Still the placeholder: it isn't uploaded, the stored one is cleared (the title shows the usual "no cover"), and
// it's counted as without a cover yet.
stores.length = 0;
prhSb = fakeClient(prhStored());
prhResult = await applyImport(prhSb, prhSheet('CAP19B'), { today: '2026-11-21', fetchRemote: async () => ({ bytes: comingSoon, type: 'image/jpeg' }), putMedia: putMediaFake });
assert.equal(prhResult.covers, 0);
assert.equal(prhResult.coversMissing, 1);
assert.equal(stores.length, 0, 'the placeholder isn\'t uploaded');
assert.equal(prhSb.upserts[0].cover_url, null);
assert.equal(prhSb.upserts[0].cover_thumb_url, null);

// The same when the title's details haven't changed (the daily run's coverOnly titles): only the cover is cleared.
prhSb = fakeClient(prhStored());
prhResult = await applyImport(prhSb, { ...prhSheet('CAP19B'), items: prhSheet('CAP19B').items.map((i) => ({ ...i, coverOnly: true })) },
  { today: '2026-11-21', fetchRemote: async () => ({ bytes: comingSoon, type: 'image/jpeg' }), putMedia: putMediaFake });
assert.equal(prhSb.upserts.length, 0);
assert.deepEqual(prhSb.updates, [{ id: 9, cover_url: null, cover_thumb_url: null }]);

// A new title whose only picture is the placeholder is added without a cover.
prhSb = fakeClient([]);
await applyImport(prhSb, prhSheet('NEW1'), { today: '2026-11-21', fetchRemote: async () => ({ bytes: comingSoon, type: 'image/jpeg' }), putMedia: putMediaFake });
assert.equal(prhSb.inserts[0].cover_url, null);

// The daily run: a title stored exactly as the sheet lists it but still without a cover counts as unchanged and
// isn't saved again (shops would copy it each day). Its cover is still looked for, and saved alone when it turns up.
{
  const coverless = () => [{ id: 9, distributor: 'prh', sku: 'CAP19B', title: 'CAP', cover_url: null }];
  const todo = await withoutUnchanged(fakeClient(coverless()), prhSheet('CAP19B'));
  assert.equal(todo.unchanged, 1);
  assert.equal(todo.items[0].coverOnly, true);
  const changed = await withoutUnchanged(fakeClient(coverless()), { ...prhSheet('CAP19B'), items: [{ ...prhSheet('CAP19B').items[0], title: 'CAP NEW' }] });
  assert.equal(changed.unchanged, 0, 'a changed title is refreshed as before');
  assert.equal(changed.items[0].coverOnly, undefined);

  let sb = fakeClient(coverless());
  let result = await applyImport(sb, todo, { today: '2026-11-21', fetchRemote: async () => ({ bytes: comingSoon, type: 'image/jpeg' }), putMedia: putMediaFake });
  assert.equal(result.updated, 0, 'not counted as refreshed');
  assert.equal(result.coversMissing, 1);
  assert.equal(sb.upserts.length + sb.updates.length, 0, 'nothing saved');

  sb = fakeClient(coverless());
  result = await applyImport(sb, todo, { today: '2026-11-21', fetchRemote: async () => ({ bytes: realCover, type: 'image/jpeg' }), putMedia: putMediaFake });
  assert.equal(result.updated, 0);
  assert.equal(result.covers, 1);
  assert.equal(sb.upserts.length, 0);
  assert.deepEqual(Object.keys(sb.updates[0]).sort(), ['cover_thumb_url', 'cover_url', 'id'], 'only the picture is saved');
  assert.equal(sb.updates[0].id, 9);
}

// refreshPlaceholderCovers: every placeholder, whatever the date, including covers saved before names had a hash.
{
  const rows = [
    { id: 1, distributor: 'prh', sku: 'UP', title: 'Up now', cover_url: PH_URL },
    { id: 2, distributor: 'prh', sku: 'OLD', title: 'Old name', cover_url: 'https://images.pullwise.shop/catalog/covers/prh/OLD.jpg' },
    { id: 3, distributor: 'prh', sku: 'LATER', title: 'Not yet', cover_url: 'https://images.pullwise.shop/catalog/covers/prh/LATER-48fb1ed2e3.jpg' },
    { id: 4, distributor: 'prh', sku: 'FINE', title: 'Fine', cover_url: 'https://images.pullwise.shop/catalog/covers/prh/FINE-3393d92f33.jpg' },
    { id: 5, distributor: 'prh', sku: 'FINEOLD', title: 'Fine old', cover_url: 'https://images.pullwise.shop/catalog/covers/prh/FINEOLD.jpg' },
    { id: 6, distributor: 'lunar', sku: 'L', title: 'Lunar', cover_url: PH_URL },
  ];
  const updates = [];
  const sb = {
    from: () => ({
      select() {
        const filters = [];
        const q = {
          eq: (k, v) => (filters.push((r) => r[k] === v), q),
          not: (k) => (filters.push((r) => r[k] != null), q),
          order: () => q,
          range: (a, b) => Promise.resolve({ data: rows.filter((r) => filters.every((f) => f(r))).slice(a, b + 1), error: null }),
        };
        return q;
      },
      update: (patch) => ({
        eq: async (_k, id) => (updates.push({ id, ...patch }), { data: null, error: null }),
        in: async (_k, ids) => (ids.forEach((id) => updates.push({ id, ...patch })), { data: null, error: null }),
      }),
    }),
  };
  const fetched = [];
  const fetchRemote = async ({ url }) => {
    fetched.push(url);
    // Stored copies: OLD is the placeholder, FINEOLD a real cover. At PRH: LATER is still coming, the rest are up.
    if (url.endsWith('/OLD.jpg') || url.endsWith('/LATER')) return { bytes: comingSoon, type: 'image/jpeg' };
    return { bytes: realCover, type: 'image/jpeg' };
  };
  const r = await refreshPlaceholderCovers(sb, { distributor: 'prh', coverUrl: (sku) => `https://prh.test/cover/${sku}`, fetchRemote, putMedia: putMediaFake });
  assert.deepEqual({ ...r, errors: r.errors.length }, { checked: 5, placeholders: 3, replaced: 2, stillComing: 1, cleared: 1, errors: 0 });
  assert.deepEqual(updates.map((u) => u.id).sort(), [1, 2, 3]);
  assert.ok(updates.filter((u) => u.id !== 3).every((u) => /covers\/prh\/\w+-[0-9a-f]{10}\.jpg$/.test(u.cover_url)));
  assert.deepEqual(updates.find((u) => u.id === 3), { id: 3, cover_url: null, cover_thumb_url: null }, 'still coming: the placeholder is cleared');
  assert.ok(!fetched.includes('https://prh.test/cover/FINE'), 'titles with a real cover are left alone');
}

// fillMissingCovers: every title with no cover, whatever its dates; ones Lunar has no picture for stay as they are.
{
  const rows = [
    { id: 1, distributor: 'lunar', sku: 'HYDE', title: 'Hyde Street', cover_url: null },
    { id: 2, distributor: 'lunar', sku: 'NONE', title: 'No art yet', cover_url: null },
    { id: 3, distributor: 'lunar', sku: 'HAS', title: 'Has one', cover_url: 'https://images.pullwise.shop/catalog/covers/lunar/HAS-3393d92f33.jpg' },
    { id: 4, distributor: 'prh', sku: 'P', title: 'PRH', cover_url: null },
  ];
  const updates = [];
  const sb = {
    from: () => ({
      select() {
        const filters = [];
        const q = {
          eq: (k, v) => (filters.push((r) => r[k] === v), q),
          is: (k, v) => (filters.push((r) => r[k] === v), q),
          order: () => q,
          range: (a, b) => Promise.resolve({ data: rows.filter((r) => filters.every((f) => f(r))).slice(a, b + 1), error: null }),
        };
        return q;
      },
      update: (patch) => ({ eq: async (_k, id) => (updates.push({ id, ...patch }), { data: null, error: null }) }),
    }),
  };
  const fetched = [];
  const fetchRemote = async ({ url }) => (fetched.push(url), url.includes('NONE') ? null : { bytes: realCover, type: 'image/jpeg' });
  const r = await fillMissingCovers(sb, { distributor: 'lunar', cover: (sku) => ({ url: `https://lunar.test/hires/${sku}.jpg`, preferUrl: true }), fetchRemote, putMedia: putMediaFake });
  assert.deepEqual({ ...r, errors: r.errors.length }, { missing: 2, filled: 1, stillMissing: 1, errors: 0 });
  assert.deepEqual(updates.map((u) => u.id), [1]);
  assert.match(updates[0].cover_url, /covers\/lunar\/HYDE-hires-[0-9a-f]{10}\.jpg$/);
  assert.deepEqual(fetched.sort(), ['https://lunar.test/hires/HYDE.jpg', 'https://lunar.test/hires/NONE.jpg']);
}

// Lunar takes over DC titles PRH listed first: the same row becomes Lunar's. Anything else stays with the first listing.
{
  const rows = [
    { id: 10, distributor: 'prh', sku: '9781799509967', isbn: '9781799509967', upc: null, title: 'Absolute Green Lantern Vol. 3 (Paperback)', publisher: 'DC', cover_url: 'c' },
    { id: 11, distributor: 'prh', sku: '9781534300001', isbn: '9781534300001', upc: null, title: 'Saga Vol. 1', publisher: 'Image', cover_url: 'c' },
    { id: 12, distributor: 'lunar', sku: 'OTHER', upc: '761941', title: 'Holds the UPC', publisher: 'DC', cover_url: 'c' },
    { id: 13, distributor: 'prh', sku: '9781799500001', isbn: '9781799500001', upc: null, title: 'Sandman (Paperback)', publisher: 'DC Vertigo', cover_url: 'c' },
  ];
  const lunarSheet = [
    { sku: '0726DC0265', isbn: '9781799509967', title: 'ABSOLUTE GREEN LANTERN TP VOL 03 ANOMALIES', publisher: 'DC', price: 17.99 },
    { sku: '0726IM0001', isbn: '9781534300001', title: 'SAGA TP VOL 01', publisher: 'IMAGE' },
    { sku: '0726DC0300', isbn: '9781799500001', upc: '761941', title: 'SANDMAN TP', publisher: 'DC' },
  ];
  const plan = await planImport(fakeClient(rows), { distributor: 'lunar', items: lunarSheet });
  assert.deepEqual(plan.takeovers.map((i) => i.sku), ['0726DC0265', '0726DC0300']);
  assert.deepEqual(plan.listings.map((i) => i.sku), ['0726IM0001'], 'a non-DC title stays with PRH, and Lunar lists it too');
  assert.deepEqual(plan.duplicates, []);
  assert.equal('upc' in plan.takeovers[1], false, "a UPC another title holds isn't taken over");

  const sb = fakeClient(rows);
  const r = await applyImport(sb, { distributor: 'lunar', items: lunarSheet, skipped: [] }, { today: '2026-11-22', fetchRemote: async () => null });
  assert.equal(r.switched, 2);
  assert.equal(r.added, 0);
  assert.equal(sb.inserts.length, 0);
  assert.deepEqual(sb.updates.map((u) => [u.id, u.distributor, u.sku]), [[10, 'lunar', '0726DC0265'], [13, 'lunar', '0726DC0300']]);
  assert.equal(sb.updates[0].title, 'ABSOLUTE GREEN LANTERN TP VOL 03 ANOMALIES');
  assert.equal(sb.updates[0].retail_price, 17.99);
  assert.equal('cover_url' in sb.updates[0], false, 'no Lunar picture: the PRH cover stays');
  assert.match(r.switchedTitles[0], /^0726DC0265 ABSOLUTE GREEN LANTERN .* \(was PRH\)$/);

  assert.equal(takesOver('prh', { publisher: 'DC' }, { distributor: 'lunar', publisher: 'DC' }), false, 'PRH never takes over from Lunar');
  assert.equal(takesOver('lunar', { publisher: 'MARVEL' }, { distributor: 'prh', publisher: 'Marvel' }), false);
  assert.equal(takesOver('lunar', { publisher: 'DC' }, { distributor: 'prh', publisher: 'DC Black Label' }), true);
  assert.equal(takesOver('lunar', { publisher: 'DCW' }, { distributor: 'prh', publisher: 'DCW' }), false);
}

// A book another distributor already brought in becomes a second listing on that title, not a duplicate.
{
  const rows = [
    { id: 7, distributor: 'lunar', sku: 'L7', upc: null, isbn: '9781111111111', title: 'Ms. Marvel TP', publisher: 'Marvel', cover_url: 'c' },
    { id: 8, distributor: 'prh', sku: 'P8', upc: '555', isbn: null, title: 'X-Men United #10', publisher: 'Marvel', cover_url: 'c' },
    { id: 9, distributor: 'prh', sku: '9782222222222', upc: null, isbn: '9782222222222', title: 'DC Book', publisher: 'DC', cover_url: 'c' },
    { id: 20, distributor: 'lunar', sku: 'L20', upc: '700', isbn: null, title: 'Other lunar', publisher: 'Marvel', cover_url: 'c' },
    { id: 21, distributor: 'prh', sku: 'P21', upc: null, isbn: '9783333333333', title: 'Other prh', publisher: 'Marvel', cover_url: 'c' },
  ];
  const today = '2026-12-12';
  const prh = (extra) => ({ sku: '9781111111111', isbn: '9781111111111', title: 'Ms. Marvel', publisher: 'Marvel', price: 24.99, release_date: '2027-01-05', foc_date: '2026-12-20', ...extra });
  let plan = await planImport(fakeClient(rows), { distributor: 'prh', items: [prh()] });
  assert.equal(plan.listings.length, 1);
  assert.equal(plan.listings[0].existingTitle.id, 7);
  assert.equal(plan.duplicates.length, 0);
  assert.equal(plan.fresh.length, 0);

  let sb = fakeClient(rows);
  let r = await applyImport(sb, { distributor: 'prh', items: [prh()], skipped: [] }, { today, fetchRemote: async () => { throw new Error('no covers for listings'); } });
  assert.equal(sb.listings.length, 1);
  assert.deepEqual(sb.listings[0].opts, { onConflict: 'distributor,stock_code' });
  assert.deepEqual(sb.listings[0].batch, [{ item_id: 7, distributor: 'prh', stock_code: '9781111111111', price_usd: 24.99, foc_date: '2026-12-20', on_sale_date: '2027-01-05', last_seen_on: today }]);
  assert.equal(sb.inserts.length + sb.upserts.length + sb.updates.length, 0, 'items are never written for a listing');
  assert.equal(r.listed, 1);
  assert.equal(r.added, 0);
  assert.equal(r.duplicates, 0);
  assert.deepEqual(r.listedTitles, ['9781111111111 Ms. Marvel (on LUNAR title)']);

  // A title staff added by hand (distributor 'other') reads as that, not as "OTHER title".
  {
    const byHand = rows.map((r) => (r.id === 7 ? { ...r, distributor: 'other' } : r));
    const rh = await applyImport(fakeClient(byHand), { distributor: 'prh', items: [prh()], skipped: [] }, { today, fetchRemote: async () => null });
    assert.deepEqual(rh.listedTitles, ['9781111111111 Ms. Marvel (on a title added by hand)']);
  }

  // A second sheet row with the same ISBN is not inserted as a new title.
  plan = await planImport(fakeClient(rows), { distributor: 'prh', items: [prh(), prh({ sku: 'COPY' })] });
  assert.deepEqual([plan.listings.length, plan.fresh.length, plan.duplicates.map((i) => i.sku)], [1, 0, ['COPY']]);

  // The same distributor's own title holding the UPC (X-Men variants) stays a duplicate, whichever code it holds.
  plan = await planImport(fakeClient(rows), { distributor: 'prh', items: [{ sku: 'XV', upc: '555', title: 'X-Men United #10 variant', publisher: 'Marvel' }] });
  assert.deepEqual([plan.listings.length, plan.duplicates.map((i) => i.sku)], [0, ['XV']]);
  sb = fakeClient(rows);
  await applyImport(sb, { distributor: 'prh', items: [{ sku: 'XV', upc: '555', title: 'X-Men United #10 variant', publisher: 'Marvel' }], skipped: [] }, { today, fetchRemote: async () => null });
  assert.equal(sb.listings.length, 0);
  // UPC on another distributor's title but ISBN on a same-distributor one: still a duplicate.
  plan = await planImport(fakeClient(rows), { distributor: 'prh', items: [{ sku: 'MIX', upc: '700', isbn: '9783333333333', title: 'Mixed', publisher: 'Marvel' }] });
  assert.deepEqual([plan.listings.length, plan.duplicates.length], [0, 1]);
  // Both on other-distributor stored titles: the UPC's holder is preferred.
  plan = await planImport(fakeClient([...rows, { id: 30, distributor: 'lunar', sku: 'L30', isbn: '9784444444444', title: 'ISBN holder', cover_url: 'c' }]), { distributor: 'prh', items: [{ sku: 'TWO', upc: '700', isbn: '9784444444444', title: 'Two', publisher: 'Marvel' }] });
  assert.deepEqual(plan.listings.map((i) => i.existingTitle.id), [20]);

  // Lunar DC row whose ISBN is on a stored PRH DC title is a takeover.
  plan = await planImport(fakeClient(rows), { distributor: 'lunar', items: [{ sku: 'DCL', isbn: '9782222222222', title: 'DC Book', publisher: 'DC' }] });
  assert.deepEqual([plan.takeovers.length, plan.listings.length, plan.duplicates.length], [1, 0, 0]);

  // A generic sheet (distributor 'other') never adds a listing: its codes are made up. It stays a duplicate.
  plan = await planImport(fakeClient(rows), { distributor: 'other', items: [{ sku: 'GEN1', upc: '700', title: 'Other lunar', publisher: 'Marvel' }] });
  assert.deepEqual([plan.listings.length, plan.duplicates.length], [0, 1]);
  sb = fakeClient(rows);
  r = await applyImport(sb, { distributor: 'other', items: [{ sku: 'GEN1', upc: '700', title: 'Other lunar', publisher: 'Marvel' }], skipped: [] }, { today, fetchRemote: async () => null });
  assert.deepEqual([sb.listings.length, r.listed, r.duplicates], [0, 0, 1]);
  // A Lunar row whose UPC is on a stored 'other' title is still a listing on it.
  plan = await planImport(fakeClient([...rows, { id: 40, distributor: 'other', sku: 'O40', upc: '800', title: 'Sheet title', publisher: 'Marvel', cover_url: 'c' }]), { distributor: 'lunar', items: [{ sku: 'L800', upc: '800', title: 'Sheet title', publisher: 'Marvel' }] });
  assert.deepEqual([plan.listings.length, plan.duplicates.length], [1, 0]);

  // A row without a date is upserted without that key, so the stored one isn't blanked.
  sb = fakeClient(rows);
  r = await applyImport(sb, { distributor: 'prh', items: [prh(), prh({ sku: '9783333333330', isbn: undefined, upc: '700', foc_date: undefined, price: undefined })], skipped: [] }, { today, fetchRemote: async () => null });
  assert.equal(r.listed, 2);
  const [withDate, without] = sb.listings.flatMap((l) => l.batch).sort((a) => (a.foc_date ? -1 : 1));
  assert.equal(withDate.foc_date, '2026-12-20');
  assert.equal('foc_date' in without, false);
  assert.equal('price_usd' in without, false);
  assert.equal(without.on_sale_date, '2027-01-05');

  // Full title, order date and status come along when the parser has them.
  sb = fakeClient(rows);
  await applyImport(sb, { distributor: 'prh', items: [prh({ full_title: 'Ms. Marvel TP', initial_order_date: '2026-12-01', sales_status_code: 'ACT' })], skipped: [] }, { today, fetchRemote: async () => null });
  assert.equal(sb.listings[0].batch[0].full_title, 'Ms. Marvel TP');
  assert.equal(sb.listings[0].batch[0].initial_order_date, '2026-12-01');
  assert.equal(sb.listings[0].batch[0].sales_status_code, 'ACT');

  // A blank price or cutoff cell (null, not undefined) is a sheet that doesn't know: the stored listing keeps its values.
  {
    const head = ['ProductCode', 'Title', 'RetailCost', 'Publisher', 'Description', 'FinalOrderCutoff', 'InstoreDate', 'UPC', 'ISBN', 'Writer', 'Artist', 'CoverArtist', 'Mature', 'Adult'];
    const sheetRows = parseSheet([head, ['0127MV001', 'MS MARVEL TP', '', 'Marvel', '', '', '2027-01-20', '', '9781111111111', '', '', '', '', '']], { today: '2026-12-12' });
    assert.equal(sheetRows.items[0].price ?? null, null);
    // The sheet's distributor is Lunar, so make the stored title PRH's.
    const prhRows = rows.map((r) => (r.id === 7 ? { ...r, distributor: 'prh' } : r));
    const sb3 = fakeClient(prhRows);
    const r3 = await applyImport(sb3, sheetRows, { today, fetchRemote: async () => null });
    assert.equal(r3.listed, 1);
    const row = sb3.listings[0].batch[0];
    for (const k of ['price_usd', 'foc_date', 'initial_order_date', 'sales_status_code']) assert.equal(k in row, false, `${k} not sent`);
    assert.equal(row.full_title, 'MS MARVEL TP', "the sheet's own wording comes along now that parsers send it");
    assert.equal(row.on_sale_date, '2027-01-20');
  }

  // Two stored titles sharing an ISBN: the answer doesn't depend on the order the database returns them.
  for (const order of [[1, 2], [2, 1]]) {
    const pair = [
      { id: 1, distributor: 'lunar', sku: 'A1', isbn: '9785555555555', title: 'A', publisher: 'Marvel', cover_url: 'c' },
      { id: 2, distributor: 'prh', sku: 'B2', isbn: '9785555555555', title: 'B', publisher: 'Marvel', cover_url: 'c' },
    ];
    const ordered = order.map((id) => pair.find((r) => r.id === id));
    const row = { sku: 'N1', isbn: '9785555555555', title: 'N', publisher: 'Marvel' };
    let p = await planImport(fakeClient(ordered), { distributor: 'prh', items: [row] });
    assert.deepEqual([p.listings.length, p.duplicates.length], [0, 1], `same distributor holds it (${order})`);
    p = await planImport(fakeClient(ordered), { distributor: 'lunar', items: [row] });
    assert.deepEqual([p.listings.length, p.duplicates.length], [0, 1], `same distributor holds it (${order})`);
    p = await planImport(fakeClient(ordered.map((r) => ({ ...r, distributor: r.id === 1 ? 'lunar' : 'funko' }))), { distributor: 'prh', items: [row] });
    assert.deepEqual(p.listings.map((i) => i.existingTitle.id), [1], `lowest id wins (${order})`);
  }

  // A listing downloads no cover, even for a row that has one in its sheet.
  {
    let fetched = 0;
    const sb4 = fakeClient(rows);
    const r4 = await applyImport(sb4, { distributor: 'prh', items: [prh({ cover: { url: 'https://img.test/c.jpg' } })], skipped: [] }, { today, fetchRemote: async () => (fetched++, null) });
    assert.equal(r4.listed, 1);
    assert.deepEqual([fetched, r4.coverErrors.length, r4.coversMissing], [0, 0, 0]);
  }

  // Listings are written in batches of 100.
  const lunarTitles = Array.from({ length: 250 }, (_, n) => ({ id: 100 + n, distributor: 'lunar', sku: `LU${n}`, upc: `9${n}`, title: `T${n}`, publisher: 'Marvel', cover_url: 'c' }));
  sb = fakeClient(lunarTitles);
  r = await applyImport(sb, { distributor: 'prh', items: lunarTitles.map((t, n) => ({ sku: `PR${n}`, upc: t.upc, title: t.title, publisher: 'Marvel' })), skipped: [] }, { today, fetchRemote: async () => null });
  assert.equal(r.listed, 250);
  assert.deepEqual(sb.listings.map((l) => l.batch.length), [100, 100, 50]);
}

// With the distributor rule on, Lunar takes nothing over: its DC row is a listing on the PRH title, and the rule, run once
// after everything is written, decides who the title is ordered from.
{
  const rows = [{ id: 9, distributor: 'prh', sku: '9782222222222', upc: null, isbn: '9782222222222', title: 'DC Book', publisher: 'DC', cover_url: 'c' }];
  const items = [{ sku: '0127DC001', isbn: '9782222222222', title: 'DC BOOK TP', publisher: 'DC', price: 19.99 }, { sku: '0127DC002', title: 'New One', publisher: 'DC' }];
  const parsed = { distributor: 'lunar', items, skipped: [] };
  const opts = { today: '2026-12-13', fetchRemote: async () => null };

  let plan = await planImport(fakeClient(rows), parsed);
  assert.deepEqual([plan.takeovers.length, plan.listings.length], [1, 0], 'the rule off: a takeover, as before');
  plan = await planImport(fakeClient(rows), { ...parsed, rule: true });
  assert.deepEqual([plan.takeovers.length, plan.listings.map((i) => [i.sku, i.existingTitle.id]), plan.duplicates.length], [0, [['0127DC001', 9]], 0]);

  let sb = fakeClient(rows);
  let r = await applyImport(sb, parsed, { ...opts, rule: true });
  assert.deepEqual(sb.listings.flatMap((l) => l.batch), [{ item_id: 9, distributor: 'lunar', stock_code: '0127DC001', price_usd: 19.99, last_seen_on: '2026-12-13' }]);
  assert.equal(sb.updates.length + sb.upserts.length, 0, 'the PRH title itself is not written');
  assert.deepEqual(sb.inserts.map((i) => i.sku), ['0127DC002']);
  assert.deepEqual(sb.rpcs.map((c) => c.name), ['refresh_order_choices'], 'called once');
  assert.equal(sb.rpcs.writesBefore, 2, 'after the new title and the listing are written');
  assert.deepEqual([r.added, r.listed, r.switched, r.moved, 'moveError' in r], [1, 1, 0, 2, false]);

  for (const off of [opts, { ...opts, rule: false }]) {
    sb = fakeClient(rows);
    r = await applyImport(sb, parsed, off);
    assert.equal(sb.rpcs.length, 0, 'the rule off: never called');
    assert.deepEqual([r.switched, r.listed, 'moved' in r], [1, 0, false]);
  }

  // The titles are in by then, so a rule that fails doesn't fail the import.
  sb = fakeClient(rows, { ruleError: 'boom' });
  r = await applyImport(sb, parsed, { ...opts, rule: true });
  assert.deepEqual([r.added, r.listed, r.moved, r.moveError], [1, 1, 0, 'boom']);
}

// With the rule on, a title is found by any code stored for it, whatever distributor it is under now: one the rule moved it
// off, or one the catalog added beside it.
{
  const moved = { id: 50, distributor: 'prh', sku: 'P50', upc: null, isbn: null, title: 'Moved Book', publisher: 'Marvel', cover_url: 'c' };
  const rows = [moved, { id: 51, distributor: 'prh', sku: 'P51', upc: '510', title: 'Another Book', publisher: 'Marvel', cover_url: 'c' },
    { id: 52, distributor: 'lunar', sku: 'NEWCODE', upc: null, isbn: '978520', title: 'Corrected Code', publisher: 'Marvel', cover_url: 'c' },
    { id: 54, distributor: null, sku: null, upc: null, title: 'No Distributor', publisher: 'Marvel', cover_url: 'c' }];
  const codes = [{ distributor: 'lunar', stock_code: 'L50', item: moved }, { distributor: 'lunar', stock_code: 'L52', item: rows[2] }, { distributor: 'prh', stock_code: 'L53', item: moved },
    { distributor: 'lunar', stock_code: 'NEWCODE', item: rows[2] }, { distributor: 'lunar', stock_code: 'L54', item: rows[3] }];
  const row = (extra) => ({ sku: 'L50', title: 'MOVED BOOK', publisher: 'Marvel', price: 9.99, ...extra });
  const planOf = async (items, rule = true) => {
    const p = await planImport(fakeClient(rows, { codes }), { distributor: 'lunar', items, rule });
    return [p.listings.map((i) => [i.sku, i.existingTitle.id]), p.fresh.map((i) => i.sku), p.duplicates.map((i) => i.sku)];
  };
  assert.deepEqual(await planOf([row()]), [[['L50', 50]], [], []], 'no UPC or ISBN: found by its code');
  assert.deepEqual(await planOf([row({ upc: '510' })]), [[['L50', 50]], [], []], "another title's UPC doesn't win over the code");
  assert.deepEqual(await planOf([row({ upc: '510' }), row({ sku: 'L51', upc: '510' })]), [[['L50', 50], ['L51', 51]], [], []], 'that UPC still finds its own title for the next row');
  assert.deepEqual(await planOf([row({ upc: '500' }), row({ sku: 'COPY', upc: '500' })]), [[['L50', 50]], [], ['COPY']], 'a second row with its UPC is a duplicate');
  assert.deepEqual(await planOf([row({ sku: 'COPY', upc: '500' }), row({ upc: '500' })]), [[['L50', 50]], [], ['COPY']], 'in either order');
  assert.deepEqual(await planOf([row({ sku: 'COPY', isbn: '978500' }), row({ isbn: '978500' })]), [[['L50', 50]], [], ['COPY']], 'in either order, by ISBN');
  assert.deepEqual(await planOf([row({ sku: 'L51', upc: '510' }), row({ upc: '510' })]), [[['L51', 51], ['L50', 50]], [], []], "another title's UPC, in either order");
  assert.deepEqual(await planOf([row({ sku: 'L52' })]), [[['L52', 52]], [], []], 'a second code of a title still under this distributor');
  assert.deepEqual(await planOf([row({ sku: 'L52', isbn: '978520' })]), [[['L52', 52]], [], []], 'also when its ISBN is on that title');
  assert.deepEqual(await planOf([row({ sku: 'L54' })]), [[['L54', 54]], [], []], 'a title with no distributor');
  assert.deepEqual(await planOf([row({ sku: 'L53' })]), [[], ['L53'], []], "another distributor's code isn't matched");
  {
    const p = await planImport(fakeClient(rows, { codes }), { distributor: 'lunar', items: [row({ sku: 'NEWCODE' })], rule: true });
    assert.deepEqual([p.known.length, p.listings.length], [1, 0], "a title's own code comes first");
  }
  assert.deepEqual(await planOf([row()], false), [[], ['L50'], []], 'the rule off: as before');
  assert.deepEqual(await planOf([row({ upc: '510' })], false), [[['L50', 51]], [], []], 'the rule off: as before');

  let sb = fakeClient(rows, { codes });
  await planImport(sb, { distributor: 'lunar', items: [row()] });
  assert.equal(sb.reads.includes('item_listings'), false, 'the rule off: no extra request');
  sb = fakeClient(rows, { codes });
  await planImport(sb, { distributor: 'lunar', items: Array.from({ length: 450 }, (_, n) => row({ sku: `N${n}` })), rule: true });
  assert.equal(sb.reads.filter((t) => t === 'item_listings').length, 3, '200 codes a request');

  sb = fakeClient(rows, { codes });
  const r = await applyImport(sb, { distributor: 'lunar', items: [row()], skipped: [] }, { today: '2026-12-13', fetchRemote: async () => null, rule: true });
  assert.deepEqual(sb.listings.flatMap((l) => l.batch), [{ item_id: 50, distributor: 'lunar', stock_code: 'L50', price_usd: 9.99, last_seen_on: '2026-12-13' }]);
  assert.equal(sb.inserts.length + sb.upserts.length + sb.updates.length, 0, 'items are never written');
  assert.deepEqual([r.added, r.listed], [0, 1]);

  // The titles are written by the time the lines are made, so a title with no distributor mustn't stop them.
  sb = fakeClient(rows, { codes });
  const none = await applyImport(sb, { distributor: 'lunar', items: [row({ sku: 'L54' })], skipped: [] }, { today: '2026-12-13', fetchRemote: async () => null, rule: true }).catch((err) => err);
  assert.deepEqual(none.listedTitles, ['L54 MOVED BOOK (on a title with no distributor)']);
}

// recordListings sends the sheet's facts to record_listings, 500 at a time.
{
  const sb = fakeClient([]);
  const n = await recordListings(sb, 'lunar', Array.from({ length: 1200 }, (_, i) => ({ sku: `L${i}` })), '2026-12-12');
  assert.equal(n, 1200);
  assert.equal(sb.rpcs.length, 3);
  assert.deepEqual(sb.rpcs[0].args.p_distributor, 'lunar');
  assert.deepEqual(sb.rpcs[0].args.p_on, '2026-12-12');
  assert.deepEqual(sb.rpcs.map((c) => c.args.p_rows.length), [500, 500, 200]);
  const one = fakeClient([]);
  await recordListings(one, 'lunar', [{ sku: 'L1', full_title: 'X #1', price: 3 }], '2026-12-12');
  assert.deepEqual(one.rpcs[0].args.p_rows, [{ stock_code: 'L1', full_title: 'X #1' }]);
  const failing = { rpc: async () => ({ data: null, error: { message: 'boom' } }) };
  await assert.rejects(() => recordListings(failing, 'lunar', [{ sku: 'L1' }], '2026-12-12'), /boom/);
}

// A new title whose UPC another title under the same distributor holds is left out, and named for Import → Left Out.
plan = await planImport(fakeClient(stored()), { distributor: 'lunar', items: [sheet('NEW', '100', { issue_number: '1' }), { sku: 'BOOK', isbn: '978', title: 'Book' }] });
assert.equal(plan.duplicates.length, 1);
assert.deepEqual(duplicateTitle(plan.duplicates[0]), { sku: 'NEW', title: 'NEW #1', on: 'Christmas Special #1 CVR A', code: 'UPC 100' });
assert.equal(duplicateTitle({ sku: 'B', title: 'Book', isbn: '978', existingTitle: { title: 'Book (Hardcover)', isbn: '978' } }).code, 'ISBN 978');

// COMET facts: a stored title that already has one and a sheet that has none is unchanged; one that lacks it and a
// sheet that has it is refreshed, with the fact in the write. Listing-only fields never reach an items write.
{
  const have = () => [{ id: 5, distributor: 'lunar', sku: 'P1', title: 'P1', cover_url: 'c', page_count: 32, adult: false, max_issue: 4, series_type: 'Limited Series', initial_order_date: null }];
  const same = await withoutUnchanged(fakeClient(have()), { distributor: 'lunar', items: [{ sku: 'P1', title: 'P1' }] });
  assert.equal(same.unchanged, 1);
  assert.equal(same.items.length, 0, 'no page_count in the sheet: nothing to change');
  const equal = await withoutUnchanged(fakeClient(have()), { distributor: 'lunar', items: [{ sku: 'P1', title: 'P1', page_count: 32, adult: false, max_issue: 4, series_type: 'Limited Series', full_title: 'P1 #1 (OF 4)', initial_order_date: '2026-10-22' }] });
  assert.equal(equal.unchanged, 1, 'listing-only fields and equal facts are not changes');
  const differs = await withoutUnchanged(fakeClient(have()), { distributor: 'lunar', items: [{ sku: 'P1', title: 'P1', page_count: 40 }] });
  assert.equal(differs.unchanged, 0);
  const lacking = () => [{ id: 5, distributor: 'lunar', sku: 'P1', title: 'P1', cover_url: 'c', page_count: null }];
  const need = await withoutUnchanged(fakeClient(lacking()), { distributor: 'lunar', items: [{ sku: 'P1', title: 'P1', page_count: 32 }] });
  assert.equal(need.unchanged, 0);
  const sbF = fakeClient(lacking());
  await applyImport(sbF, { distributor: 'lunar', skipped: [], items: [{ sku: 'P1', title: 'P1', page_count: 32, full_title: 'P1 #1', initial_order_date: '2026-10-22', sales_status_code: 'IP' }] }, { today: '2026-11-06' });
  assert.equal(sbF.upserts.length, 1);
  assert.equal(sbF.upserts[0].page_count, 32);
  const sbN = fakeClient([]);
  await applyImport(sbN, { distributor: 'lunar', skipped: [], items: [{ sku: 'N1', title: 'N1', page_count: 32, adult: false, full_title: 'N1 #1', initial_order_date: '2026-10-22', sales_status_code: 'IP' }] }, { today: '2026-11-06' });
  assert.equal(sbN.inserts[0].page_count, 32);
  assert.equal(sbN.inserts[0].media_rating, null, 'a new title with no value gets NULL');
  const writes = [...sbF.upserts, ...sbF.updates, ...sbN.inserts];
  for (const w of writes) for (const k of ['full_title', 'initial_order_date', 'sales_status_code']) assert.equal(k in w, false, `items write has no ${k}`);
}

// Wording that differs only in case, spacing or dash spacing is not a change for publisher_name, imprint_name, media_rating.
{
  const have = [{ id: 5, distributor: 'lunar', sku: 'W1', title: 'W1', cover_url: 'c', publisher_name: 'DC Comics', imprint_name: 'Vertigo', media_rating: 'MG-Middle Grade' }];
  const run = (item) => withoutUnchanged(fakeClient(have), { distributor: 'lunar', items: [{ sku: 'W1', title: 'W1', ...item }] });
  assert.equal((await run({ publisher_name: 'DC COMICS', imprint_name: ' vertigo ', media_rating: 'MG - MIDDLE GRADE' })).unchanged, 1);
  assert.equal((await run({ publisher_name: 'DC Entertainment' })).unchanged, 0, 'a really different name is a change');
  assert.equal((await run({ title: 'w1' })).unchanged, 0, 'other fields still compare exactly');
  const lacking = [{ ...have[0], publisher_name: null }];
  assert.equal((await withoutUnchanged(fakeClient(lacking), { distributor: 'lunar', items: [{ sku: 'W1', title: 'W1', publisher_name: 'DC Comics' }] })).unchanged, 0, 'a stored null against a value is a change');
  const sbW = fakeClient(have);
  await applyImport(sbW, { distributor: 'lunar', skipped: [], items: [{ sku: 'W1', title: 'W1', publisher_name: 'DC Entertainment' }] }, { today: '2026-11-06' });
  assert.equal(sbW.upserts[0].publisher_name, 'DC Entertainment', 'stored as written');
}

// A blank Description or creator cell on a Lunar row means "no value", not "clear it": the hourly PRH update may have
// filled them on a title PRH also lists, and a Lunar import must not wipe them again. A real value still updates.
{
  const head = ['ProductCode', 'Title', 'RetailCost', 'Publisher', 'Description', 'FinalOrderCutoff', 'InstoreDate', 'UPC', 'ISBN', 'Writer', 'Artist', 'CoverArtist', 'Mature', 'Adult'];
  const stored = [{ id: 9, distributor: 'lunar', sku: 'BL1', title: 'BLANK TEST', issue_number: null, variant: null, publisher: null, price: null, foc_date: null, release_date: null, upc: null, isbn: null, mature: false, cover_url: 'c', description: 'Kept text', creators: 'Ann Artist' }];
  const sheet = (desc, w, a) => parseSheet([head, ['BL1', 'BLANK TEST', '', '', desc, '', '', '', '', w, a, '', '', '']], { today: '2026-12-12' });
  const blank = sheet('', '', '');
  assert.equal(blank.items[0].description, undefined);
  assert.equal(blank.items[0].creators, undefined);
  const r = await withoutUnchanged(fakeClient(stored), blank);
  assert.equal(r.unchanged, 1, 'a blank description and creators leave the stored title unchanged');
  const sbB = fakeClient(stored);
  await applyImport(sbB, { ...blank, skipped: [] }, { today: '2026-12-12' });
  for (const w of [...sbB.upserts, ...sbB.updates]) for (const k of ['description', 'creators']) assert.equal(k in w, false, `${k} not written`);
  const real = await withoutUnchanged(fakeClient(stored), sheet('<p>New text</p>', 'Joe Writer', 'Ann Artist'));
  assert.equal(real.items.some((i) => !i.coverOnly), true, 'a real description still updates the title');
  const sbN = fakeClient([]);
  await applyImport(sbN, { ...blank, skipped: [] }, { today: '2026-12-12' });
  assert.deepEqual([sbN.inserts[0].description, sbN.inserts[0].creators], [null, null], 'a new title with blank cells stores null');
}

console.log('import apply tests passed');
