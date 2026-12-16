// node supabase/functions/catalog-sync/sync.test.js
import assert from 'node:assert/strict';
import { pageUrl, toRow, runSync, summary, summaryAll, isMissingTable, isMissingColumn, listingsCursor, runLists, FIELDS, PAGE_SIZE, STREAMS, LISTS, FIRST } from './sync.js';
import { FACTS } from '../../../js/import/comet.js';

// Query
const first = new URL(pageUrl('https://cat.supabase.co/', null));
assert.equal(first.origin + first.pathname, 'https://cat.supabase.co/rest/v1/items');
assert.equal(first.searchParams.get('order'), 'updated_at.asc,id.asc');
assert.equal(first.searchParams.get('limit'), String(PAGE_SIZE));
assert.match(first.searchParams.get('select'), /^id,title,.*,updated_at,category:categories\(slug\)$/);
assert.equal(first.searchParams.get('or'), null);
const next = new URL(pageUrl('https://cat.supabase.co', { at: '2026-10-15T14:00:00.123456+00:00', id: 42 }));
assert.equal(next.searchParams.get('or'), '(updated_at.gt."2026-10-15T14:00:00.123456+00:00",and(updated_at.eq."2026-10-15T14:00:00.123456+00:00",id.gt.42))');
assert.match(pageUrl('https://c.co', { at: 'x+y', id: 1 }), /x%2By/, 'a + in the timestamp is encoded');

// The listings stream, and a run's upper bound
{
  const l = new URL(pageUrl('https://cat.supabase.co', null, 500, STREAMS.listings));
  assert.equal(l.pathname, '/rest/v1/item_listings');
  assert.equal(l.searchParams.get('select'), 'id,item_id,distributor,stock_code,full_title,price_usd,initial_order_date,foc_date,on_sale_date,sales_status_code,withdrawn_on,updated_at');
  assert.equal(l.searchParams.get('order'), 'updated_at.asc,id.asc');
  assert.equal(l.searchParams.get('updated_at'), null, 'no bound without until');
  assert.equal(LISTS.at(-1), 'listings');
  assert.equal(STREAMS.listings.rpc, 'catalog_apply_listings');
  const until = '2026-12-13T10:00:00.000Z';
  const bounded = new URL(pageUrl('https://cat.supabase.co', null, 500, STREAMS.listings, until));
  assert.equal(bounded.searchParams.get('updated_at'), `lt.${until}`);
  assert.equal(bounded.searchParams.get('or'), null);
  const both = new URL(pageUrl('https://cat.supabase.co', { at: '2026-12-13T09:00:00+00:00', id: 7 }, 500, STREAMS.listings, until));
  assert.equal(both.searchParams.get('updated_at'), `lt.${until}`);
  assert.match(both.searchParams.get('or'), /^\(updated_at\.gt\./);
  // Without until, no URL changes
  assert.equal(pageUrl('https://c.co', null, 500, STREAMS.series), pageUrl('https://c.co', null, 500, STREAMS.series, null));
  assert.ok(!pageUrl('https://c.co', { at: 'x', id: 1 }).includes('lt.'));
}
assert.equal(isMissingTable(new Error('catalog answered 404: {"code":"PGRST205"}')), true);
assert.equal(isMissingTable(new Error('catalog answered 404: not found')), true);
assert.equal(isMissingTable(new Error('catalog answered 400: relation "public.item_listings" does not exist')), true);
assert.equal(isMissingTable(new Error('catalog answered 500: boom')), false);
assert.equal(isMissingTable(new Error('relation "public.series_catalog" does not exist')), false);
assert.equal(isMissingTable(new Error('shop database: function catalog_apply_listings does not exist')), false);

// Row shape
assert.deepEqual(toRow({ id: 1, title: 'T', updated_at: 'x', category: { slug: 'comics' } }), { id: 1, title: 'T', category_slug: 'comics' });
assert.deepEqual(toRow({ id: 5, item_id: 9, stock_code: 'A', updated_at: 'x' }, STREAMS.listings), { id: 5, item_id: 9, stock_code: 'A' });
assert.deepEqual(toRow({ id: 1, category: null }), { id: 1, category_slug: null });

// The loop, against a fake catalog of n titles
function catalog(n) {
  const rows = Array.from({ length: n }, (_, i) => ({ id: i + 1, title: `T${i + 1}`, updated_at: `2026-10-15T00:00:00.${String(Math.floor(i / 3)).padStart(6, '0')}+00:00`, category: null }));
  const calls = { pages: 0, applied: [], cursors: [] };
  let clock = 0;
  const deps = {
    now: () => clock,
    fetchPage: async (url) => {
      calls.pages++;
      clock += 10;
      const or = new URL(url).searchParams.get('or');
      let after = rows;
      if (or) {
        const [, at, id] = /updated_at\.gt\."([^"]+)".*id\.gt\.(\d+)/.exec(or);
        after = rows.filter((r) => r.updated_at > at || (r.updated_at === at && r.id > Number(id)));
      }
      return after.slice(0, PAGE_SIZE);
    },
    apply: async (batch) => { calls.applied.push(...batch.map((r) => r.id)); return { inserted: batch.length, updated: 0, unchanged: 0, failed: 0, error: null }; },
    saveCursor: async (c) => calls.cursors.push(c),
  };
  return { rows, calls, deps };
}

{
  const c = catalog(1203);
  const t = await runSync({ catalogUrl: 'https://cat', cursor: null }, c.deps);
  assert.equal(t.inserted, 1203);
  assert.equal(t.pages, 3);
  assert.equal(t.done, true);
  assert.deepEqual(c.calls.applied, c.rows.map((r) => r.id), 'every title once, in order, across pages');
  assert.deepEqual(c.calls.cursors.at(-1), { at: c.rows.at(-1).updated_at, id: 1203 });
}
{
  // Resuming from a cursor in the middle of a timestamp skips nothing and repeats nothing
  const c = catalog(10);
  const t = await runSync({ catalogUrl: 'https://cat', cursor: { at: c.rows[4].updated_at, id: 5 } }, c.deps);
  assert.deepEqual(c.calls.applied, [6, 7, 8, 9, 10]);
  assert.equal(t.done, true);
}
{
  // Exactly a page's worth: one more (empty) fetch to be sure it's the end
  const c = catalog(PAGE_SIZE);
  const t = await runSync({ catalogUrl: 'https://cat', cursor: null }, c.deps);
  assert.equal(c.calls.pages, 2);
  assert.equal(t.done, true);
}
{
  // Out of time: stops with the cursor saved after the last full page
  const c = catalog(1500);
  const t = await runSync({ catalogUrl: 'https://cat', cursor: null, budgetMs: 15 }, c.deps);
  assert.equal(t.pages, 2);
  assert.equal(t.done, false);
  assert.equal(c.calls.cursors.at(-1).id, 1000);
}
{
  // Nothing new
  const c = catalog(0);
  const t = await runSync({ catalogUrl: 'https://cat', cursor: null }, c.deps);
  assert.deepEqual([t.pages, t.done], [0, true]);
}
{
  // Failures are added up; the first error is kept
  const c = catalog(3);
  c.deps.apply = async () => ({ inserted: 2, updated: 0, unchanged: 0, failed: 1, error: 'catalog title 2: bad' });
  const t = await runSync({ catalogUrl: 'https://cat', cursor: null }, c.deps);
  assert.equal(t.failed, 1);
  assert.equal(t.error, 'catalog title 2: bad');
}
{
  // A catalog or database error stops the run without moving the cursor past it
  const c = catalog(3);
  c.deps.apply = async () => { throw new Error('boom'); };
  await assert.rejects(runSync({ catalogUrl: 'https://cat', cursor: null }, c.deps), /boom/);
  assert.equal(c.calls.cursors.length, 0);
}

// The lists: text keys break ties, quoted so spaces, commas and quotes in a key stay one value
{
  const u = new URL(pageUrl('https://cat', { at: '2026-10-15T14:00:00+00:00', id: 'jack "king" kirby, jr' }, 50, STREAMS.artists));
  assert.equal(u.pathname, '/rest/v1/creator_catalog');
  assert.equal(u.searchParams.get('order'), 'updated_at.asc,key.asc');
  assert.equal(u.searchParams.get('select'), 'key,name,source,blocked,updated_at');
  assert.equal(u.searchParams.get('or'), '(updated_at.gt."2026-10-15T14:00:00+00:00",and(updated_at.eq."2026-10-15T14:00:00+00:00",key.gt."jack \\"king\\" kirby, jr"))');
  assert.equal(new URL(pageUrl('https://cat', null, 50, STREAMS.series)).pathname, '/rest/v1/series_catalog');
  const renames = new URL(pageUrl('https://cat', { at: 'x', id: 'by jack kirby' }, 50, STREAMS.artist_renames));
  assert.equal(renames.pathname, '/rest/v1/creator_aliases_named');
  assert.match(renames.searchParams.get('or'), /from_key\.gt\."by jack kirby"/);
  assert.deepEqual(toRow({ key: 'saga', title: 'Saga', updated_at: 'x' }, STREAMS.series), { key: 'saga', title: 'Saga' });
  assert.equal(new URL(pageUrl('https://cat', null, 50, STREAMS.series_merges)).pathname, '/rest/v1/series_aliases');
  assert.deepEqual(toRow({ from_key: 'x men 2026', to_key: 'x men', updated_at: 'x' }, STREAMS.series_merges), { from_key: 'x men 2026', to_key: 'x men' });
}
{
  // The loop saves a list's cursor by its key
  const rows = ['alan moore', 'jack kirby', 'moebius'].map((key) => ({ key, name: key, updated_at: '2026-10-15T00:00:00+00:00' }));
  const cursors = [];
  const applied = [];
  const t = await runSync({ catalogUrl: 'https://cat', cursor: null, stream: STREAMS.artists }, {
    now: () => 0,
    fetchPage: async () => rows,
    apply: async (batch) => (applied.push(...batch), { inserted: 1, updated: 0, unchanged: 2, failed: 0, error: null }),
    saveCursor: async (c) => cursors.push(c),
  });
  assert.deepEqual(cursors, [{ at: '2026-10-15T00:00:00+00:00', id: 'moebius' }]);
  assert.equal(applied[0].updated_at, undefined);
  assert.deepEqual([t.inserted, t.unchanged, t.done], [1, 2, true]);
}

// Log line
assert.equal(summary({ inserted: 0, updated: 0, failed: 0, done: true }), null);
assert.equal(summary({ inserted: 3, updated: 1, failed: 0, done: true }), '3 new, 1 updated');
assert.equal(summary({ inserted: 0, updated: 0, failed: 1, error: 'x', done: false }), '0 new, 0 updated, 1 failed (x), more next hour');

assert.equal(summary({ inserted: 2, updated: 0, failed: 0, done: true }, 'Series list'), 'Series list: 2 new, 0 updated');
assert.equal(summaryAll({ items: { inserted: 0, updated: 0, failed: 0, done: true }, series: null, artists: { inserted: 0, updated: 0, failed: 0, done: true } }), null);
assert.equal(
  summaryAll({ items: { inserted: 3, updated: 1, failed: 0, done: true }, series: { inserted: 2, updated: 0, failed: 0, done: true }, artist_renames: { inserted: 1, updated: 0, failed: 0, done: true } }),
  '3 new, 1 updated; Series list: 2 new, 0 updated; Artist renames: 1 new, 0 updated',
);
assert.equal(summaryAll({ items: { inserted: 0, updated: 0, failed: 0, done: true }, listings: { inserted: 2, updated: 0, failed: 0, done: true } }), 'Listings: 2 new, 0 updated');

// The defaults streams, and the order they are copied in
{
  assert.deepEqual(LISTS, ['series', 'series_merges', 'artists', 'artist_renames', 'publisher_defaults', 'default_changes', 'listings']);
  assert.deepEqual(FIRST, ['distributors'], 'distributors come before the titles that refer to them');
  assert.deepEqual(STREAMS.distributors, {
    path: 'distributors', select: 'key,name,status,closed_on,default_rank,updated_at', id: 'key', rpc: 'catalog_apply_distributors', label: 'Distributors', optional: true,
  });
  assert.deepEqual(STREAMS.publisher_defaults, {
    path: 'distributor_publisher_defaults', select: 'id,publisher_key,format,distributor,updated_at', id: 'id',
    rpc: 'catalog_apply_publisher_defaults', label: 'Publisher defaults', optional: true,
  });
  assert.deepEqual(STREAMS.default_changes, {
    path: 'default_changes', select: 'id,changes,changed_at,updated_at', id: 'id',
    rpc: 'catalog_apply_default_changes', label: 'Default changes', optional: true,
  });
  assert.equal(STREAMS.listings.optional, true);
  assert.ok(!STREAMS.items.optional && !STREAMS.series.optional, 'the titles and older lists are not optional');
  const d = new URL(pageUrl('https://cat.supabase.co', { at: '2026-12-01T00:00:00+00:00', id: 'lunar' }, 500, STREAMS.distributors));
  assert.equal(d.pathname, '/rest/v1/distributors');
  assert.match(d.searchParams.get('or'), /and\(updated_at\.eq\."2026-12-01T00:00:00\+00:00",key\.gt\."lunar"\)/, 'the key is quoted');
  assert.equal(isMissingTable(new Error('catalog answered 400: relation "public.distributors" does not exist'), 'distributors'), true);
  assert.equal(isMissingTable(new Error('catalog answered 400: relation "public.distributors" does not exist')), false, 'by default the table is item_listings');
  assert.equal(isMissingTable(new Error('catalog answered 400: relation "public.series_catalog" does not exist'), 'distributors'), false);
}

// "Distributor choices" in the line for the log
{
  const quiet = { items: { inserted: 0, updated: 0, failed: 0, done: true } };
  assert.equal(summaryAll(quiet, 0), null);
  assert.equal(summaryAll(quiet), null);
  assert.equal(summaryAll(quiet, 1), 'Distributor choices: 1 title moved');
  assert.equal(summaryAll(quiet, 3), 'Distributor choices: 3 titles moved');
  assert.equal(summaryAll({ items: { inserted: 2, updated: 0, failed: 0, done: true } }, 3), '2 new, 0 updated; Distributor choices: 3 titles moved');
  assert.equal(summaryAll({ ...quiet, default_changes: { inserted: 1, updated: 0, failed: 0, done: true } }), 'Default changes: 1 new, 0 updated');
  assert.equal(summaryAll({ ...quiet, distributors: { inserted: 1, updated: 0, failed: 0, done: true } }), 'Distributors: 1 new, 0 updated');
}

// A run bounded by until passes it on to every page
{
  const urls = [];
  await runSync({ catalogUrl: 'https://cat', cursor: null, stream: STREAMS.listings, until: '2026-12-13T10:00:00.000Z' }, {
    now: () => 0, fetchPage: async (u) => { urls.push(u); return []; }, apply: async () => ({}), saveCursor: async () => {},
  });
  assert.equal(new URL(urls[0]).searchParams.get('updated_at'), 'lt.2026-12-13T10:00:00.000Z');
}

// The listings stream starts over once a week
{
  const now = '2026-12-13T10:00:00.000Z';
  const day = 24 * 3600 * 1000;
  const ago = (d) => new Date(Date.parse(now) - d * day).toISOString();
  assert.deepEqual(listingsCursor(null, now), { since: now });
  assert.deepEqual(listingsCursor({ at: 'x', id: 4 }, now), { since: now });
  const six = { at: 'x', id: 4, since: ago(6) };
  assert.equal(listingsCursor(six, now), six);
  assert.deepEqual(listingsCursor({ at: 'x', id: 4, since: ago(7) }, now), { since: now });
}

// runLists
{
  const T0 = Date.parse('2026-12-13T10:00:00.000Z');
  const setup = (over = {}) => {
    const log = { urls: [], saves: [], applied: [] };
    let clock = T0;
    const deps = {
      now: () => clock,
      fetchPage: over.fetchPage ?? (async (url) => { log.urls.push(url); clock += 10; return []; }),
      apply: (rpc) => async (rows) => { log.applied.push(rpc); return over.apply ? over.apply(rpc, rows) : { inserted: 0, updated: 0, unchanged: 0, failed: 0 }; },
      saveCursors: async (c) => log.saves.push(JSON.parse(JSON.stringify(c))),
    };
    return { log, deps, tick: (ms) => { clock += ms; } };
  };
  const page = (n, stream) => Array.from({ length: n }, (_, i) => ({ id: i + 1, key: `k${i + 1}`, from_key: `k${i + 1}`, updated_at: `2026-12-01T00:00:00.${String(i).padStart(6, '0')}+00:00` }));
  const params = (u) => new URL(u).searchParams;

  // Titles unfinished: listings wait, the other lists run
  {
    const { log, deps } = setup();
    const lists = await runLists({ catalogUrl: 'https://c', cursors: {}, titlesDone: false, startedAt: T0 }, deps);
    assert.equal(lists.listings, null);
    assert.deepEqual(Object.keys(lists), LISTS);
    assert.ok(lists.series && lists.artists, 'other lists ran');
    assert.ok(!log.urls.some((u) => u.includes('item_listings')));
  }
  // No cursor: from the start, since = now, until = run start on listings only
  {
    const { log, deps } = setup();
    const lists = await runLists({ catalogUrl: 'https://c', cursors: {}, titlesDone: true, startedAt: T0 }, deps);
    const l = log.urls.filter((u) => u.includes('item_listings'));
    assert.equal(l.length, 1);
    assert.equal(params(l[0]).get('or'), null);
    assert.equal(params(l[0]).get('updated_at'), 'lt.2026-12-13T10:00:00.000Z');
    assert.ok(log.urls.filter((u) => !u.includes('item_listings')).every((u) => params(u).get('updated_at') === null), 'until for listings only');
    assert.deepEqual(log.saves.at(-1).listings, { since: '2026-12-13T10:00:00.060Z' });
    assert.equal(lists.listings.done, true);
  }
  // A cursor with no since, or 7 days old, starts over; 6 days old carries on and keeps since
  for (const [cursor, startsOver] of [[{ at: '2026-12-01T00:00:00+00:00', id: 3 }, true], [{ at: '2026-12-01T00:00:00+00:00', id: 3, since: '2026-12-06T10:00:00.000Z' }, true], [{ at: '2026-12-01T00:00:00+00:00', id: 3, since: '2026-12-07T10:00:00.000Z' }, false]]) {
    const { log, deps } = setup();
    await runLists({ catalogUrl: 'https://c', cursors: { listings: cursor }, titlesDone: true, startedAt: T0 }, deps);
    const l = log.urls.find((u) => u.includes('item_listings'));
    assert.equal(params(l).get('or') === null, startsOver);
    if (!startsOver) assert.equal(log.saves.length, 0, 'nothing to save when nothing was read');
  }
  // A re-read that doesn't finish carries on next run, keeping its since
  {
    let n = 0;
    let s1;
    s1 = setup({
      fetchPage: async (url) => {
        if (!url.includes('item_listings')) return [];
        if (n++ === 0) { s1.tick(200_000); return page(PAGE_SIZE); }
        return [];
      },
      apply: () => ({ inserted: 1, updated: 0, unchanged: 0, failed: 0 }),
    });
    const cursors = {};
    const r1 = await runLists({ catalogUrl: 'https://c', cursors, titlesDone: true, startedAt: T0, budgetMs: 100_000 }, s1.deps);
    assert.equal(r1.listings.done, false);
    assert.ok(cursors.listings.id && cursors.listings.since, 'cursor and since saved: ' + JSON.stringify(cursors.listings));
    const since = cursors.listings.since;
    const s2 = setup();
    await runLists({ catalogUrl: 'https://c', cursors, titlesDone: true, startedAt: T0 + 3600_000 }, s2.deps);
    const l = s2.log.urls.find((u) => u.includes('item_listings'));
    assert.notEqual(params(l).get('or'), null, 'carries on, not from the start');
    assert.equal(cursors.listings.since, since);
  }
  // Other lists' saved cursors keep their exact shape
  {
    let n = 0;
    const { deps } = setup({ fetchPage: async (url) => (url.includes('series_catalog') && n++ === 0 ? page(PAGE_SIZE) : []) });
    const cursors = {};
    const saves = [];
    await runLists({ catalogUrl: 'https://c', cursors, titlesDone: true, startedAt: T0 }, { ...deps, saveCursors: async (c) => saves.push(JSON.parse(JSON.stringify(c))) });
    assert.deepEqual(saves.find((c) => c.series).series, { at: page(PAGE_SIZE).at(-1).updated_at, id: `k${PAGE_SIZE}` });
  }
  // The catalog has no listings table: null, no listings cursor, no failure
  {
    const { log, deps } = setup({ fetchPage: async (url) => { if (url.includes('item_listings')) throw new Error('catalog answered 404: {"code":"PGRST205"}'); return []; } });
    const cursors = {};
    const lists = await runLists({ catalogUrl: 'https://c', cursors, titlesDone: true, startedAt: T0 }, deps);
    assert.equal(lists.listings, null);
    assert.ok(lists.series);
    assert.ok(log.saves.every((c) => !c.listings?.at), 'no listings position saved');
  }
  // Any other catalog error throws, and so does a shop apply error that mentions item_listings
  {
    const { deps } = setup({ fetchPage: async (url) => { if (url.includes('item_listings')) throw new Error('catalog answered 500: boom'); return []; } });
    await assert.rejects(runLists({ catalogUrl: 'https://c', cursors: {}, titlesDone: true, startedAt: T0 }, deps), /boom/);
    const s = setup({ fetchPage: async (url) => (url.includes('item_listings') ? page(2) : []), apply: (rpc) => { if (rpc === 'catalog_apply_listings') throw new Error('relation "item_listings" does not exist'); return {}; } });
    await assert.rejects(runLists({ catalogUrl: 'https://c', cursors: {}, titlesDone: true, startedAt: T0 }, s.deps), /does not exist/);
  }
  // names: only those lists run, in that order; the titles-first lists don't wait for the titles
  {
    const { log, deps } = setup({ fetchPage: async (url) => { log.urls.push(url); return url.includes('/distributors') ? page(1) : []; } });
    const cursors = {};
    const lists = await runLists({ catalogUrl: 'https://c', cursors, titlesDone: false, startedAt: T0, names: FIRST }, deps);
    assert.deepEqual(Object.keys(lists), FIRST);
    assert.equal(log.urls.length, 1);
    assert.match(log.urls[0], /\/rest\/v1\/distributors\?/);
    assert.deepEqual(cursors.distributors, { at: page(1)[0].updated_at, id: 'k1' }, 'saved in the same cursors object');
    assert.deepEqual(log.applied, ['catalog_apply_distributors']);
  }
  // An old catalog: no distributors or publisher defaults table or column yet. Null for both, no cursor, listings still copy.
  for (const [label, distributors, defaults, changes] of [
    ['table and column', 'catalog answered 400: {"code":"42703","message":"column distributors.status does not exist"}', 'catalog answered 404: {"code":"PGRST205"}', 'catalog answered 404: {"code":"PGRST205"}'],
    ['relation', 'catalog answered 400: relation "public.distributors" does not exist', 'catalog answered 400: relation "public.distributor_publisher_defaults" does not exist', 'catalog answered 400: relation "public.default_changes" does not exist'],
  ]) {
    const { log, deps } = setup({
      fetchPage: async (url) => {
        log.urls.push(url);
        if (url.includes('/distributors?')) throw new Error(distributors);
        if (url.includes('/distributor_publisher_defaults?')) throw new Error(defaults);
        if (url.includes('/default_changes?')) throw new Error(changes);
        return url.includes('item_listings') ? page(2) : [];
      },
    });
    const cursors = {};
    const first = await runLists({ catalogUrl: 'https://c', cursors, titlesDone: true, startedAt: T0, names: FIRST }, deps);
    const lists = await runLists({ catalogUrl: 'https://c', cursors, titlesDone: true, startedAt: T0 }, deps);
    assert.equal(first.distributors, null, label);
    assert.equal(lists.publisher_defaults, null, label);
    assert.equal(lists.default_changes, null, label);
    assert.equal(lists.listings.inserted ?? 0, 0);
    assert.ok(lists.listings.pages === 1 && lists.listings.done, 'listings still copied: ' + label);
    assert.ok(!cursors.distributors && !cursors.publisher_defaults && !cursors.default_changes, 'no cursor saved for what the catalog lacks');
    assert.ok(log.saves.every((c) => !c.distributors && !c.publisher_defaults && !c.default_changes));
    assert.ok(lists.series, 'other lists ran');
  }
  // A catalog server error for distributors, or an error from the shop's own database, throws
  {
    const { deps } = setup({ fetchPage: async (url) => { if (url.includes('/distributors?')) throw new Error('catalog answered 500: boom'); return []; } });
    await assert.rejects(runLists({ catalogUrl: 'https://c', cursors: {}, titlesDone: true, startedAt: T0, names: FIRST }, deps), /boom/);
    for (const [name, rpc, msg] of [
      ['distributors', 'catalog_apply_distributors', 'function public.catalog_apply_distributors(jsonb) does not exist'],
      ['publisher_defaults', 'catalog_apply_publisher_defaults', 'column "distributors" does not exist; 42703'],
    ]) {
      const s = setup({
        fetchPage: async (url) => (url.includes(STREAMS[name].path + '?') ? page(2) : []),
        apply: (r) => { if (r === rpc) throw new Error(msg); return {}; },
      });
      await assert.rejects(runLists({ catalogUrl: 'https://c', cursors: {}, titlesDone: true, startedAt: T0, names: [name] }, s.deps), /does not exist/, name);
    }
  }
  // No time left: nothing runs
  {
    const { log, deps } = setup();
    const lists = await runLists({ catalogUrl: 'https://c', cursors: {}, titlesDone: true, startedAt: T0 - 200_000, budgetMs: 100_000 }, deps);
    assert.ok(Object.values(lists).every((v) => v === null));
    assert.equal(log.urls.length, 0);
  }
}

// The title facts: copied when the catalog has the columns, left out when it doesn't yet
{
  const fallback = STREAMS.items.fallback.split(',');
  for (const f of FACTS) {
    assert.ok(FIELDS.includes(f), `${f} is copied`);
    assert.ok(!fallback.includes(f), `${f} is not in the fallback select`);
  }
  assert.ok(FIELDS.indexOf('updated_at') > FIELDS.indexOf('max_issue'), 'facts come before updated_at');
  assert.ok(STREAMS.items.fallback.includes('category:categories(slug)') && STREAMS.items.fallback.includes('updated_at'));
  assert.deepEqual(fallback.filter((f) => !f.includes(':')), FIELDS.filter((f) => !FACTS.includes(f)), 'the fallback is the select without the facts');
  assert.equal(STREAMS.series.fallback, undefined);
  assert.equal(isMissingColumn(new Error('catalog answered 400: {"code":"42703","message":"column items.page_count does not exist"}')), true);
  assert.equal(isMissingColumn(new Error('catalog answered 500: boom')), false);
}
{
  // The catalog has no fact columns yet: titles still copy, with the same cursor, until and limit, and the fallback stays for the rest of the run
  const urls = [];
  const rows = Array.from({ length: PAGE_SIZE + 3 }, (_, i) => ({ id: i + 1, title: `T${i + 1}`, updated_at: `2026-10-15T00:00:00.${String(Math.floor(i / 3)).padStart(6, '0')}+00:00`, category: { slug: 'comics' } }));
  const applied = [];
  const t = await runSync({ catalogUrl: 'https://cat', cursor: { at: '2026-10-14T00:00:00+00:00', id: 7 }, until: '2026-10-16T00:00:00Z' }, {
    now: () => 0,
    fetchPage: async (url) => {
      urls.push(url);
      if (url.includes('page_count')) throw new Error('catalog answered 400: {"code":"42703","message":"column items.page_count does not exist"}');
      return rows.slice(applied.length, applied.length + PAGE_SIZE);
    },
    apply: async (batch) => { applied.push(...batch); return { inserted: batch.length, updated: 0, unchanged: 0, failed: 0, error: null }; },
    saveCursor: async () => {},
  });
  assert.equal(t.inserted, rows.length);
  assert.equal(t.done, true);
  assert.equal(applied.length, rows.length);
  assert.ok(applied.every((r) => r.category_slug === 'comics'), 'rows carry category_slug');
  assert.equal(urls.length, 3, 'one failed ask, then two pages with the fallback');
  const [bad, again, later] = urls.map((u) => new URL(u).searchParams);
  assert.equal(again.get('select'), STREAMS.items.fallback);
  for (const k of ['or', 'limit', 'updated_at']) assert.equal(again.get(k), bad.get(k), `${k} kept on the retry`);
  assert.equal(later.get('select'), STREAMS.items.fallback, 'later pages keep the fallback');
  assert.ok(!urls[1].includes('page_count') && !urls[2].includes('page_count'));
}
{
  // Page 1 comes with the facts; page 2 meets the missing column: the retry asks for page 2 (after page 1's last row) with the fallback
  const urls = [];
  const page1 = Array.from({ length: PAGE_SIZE }, (_, i) => ({ id: i + 1, title: `T${i + 1}`, updated_at: `2026-10-15T00:00:00.${String(i).padStart(6, '0')}+00:00`, category: { slug: 'comics' } }));
  const page2 = [{ id: PAGE_SIZE + 1, title: 'Last', updated_at: '2026-10-15T01:00:00+00:00', category: { slug: 'comics' } }];
  const applied = [];
  const t = await runSync({ catalogUrl: 'https://cat', cursor: null }, {
    now: () => 0,
    fetchPage: async (url) => {
      urls.push(url);
      if (urls.length === 1) return page1;
      if (urls.length === 2) throw new Error('catalog answered 400: {"code":"42703","message":"column items.page_count does not exist"}');
      return page2;
    },
    apply: async (batch) => { applied.push(...batch); return { inserted: batch.length, updated: 0, unchanged: 0, failed: 0, error: null }; },
    saveCursor: async () => {},
  });
  assert.equal(urls.length, 3);
  assert.ok(urls[0].includes('page_count') && urls[1].includes('page_count') && !urls[2].includes('page_count'));
  const retry = new URL(urls[2]).searchParams;
  assert.equal(retry.get('select'), STREAMS.items.fallback);
  assert.equal(retry.get('or'), new URL(urls[1]).searchParams.get('or'), 'the retry asks for the same page as the failed ask');
  assert.ok(retry.get('or').includes(page1[PAGE_SIZE - 1].updated_at) && retry.get('or').includes(`id.gt.${PAGE_SIZE}`), "the retry follows page 1's last updated_at and id");
  assert.equal(t.inserted, PAGE_SIZE + 1);
  assert.equal(t.done, true);
}
{
  // Any other error still fails the run, and so does a failing fallback
  const deps = { now: () => 0, apply: async () => ({}), saveCursor: async () => {} };
  await assert.rejects(runSync({ catalogUrl: 'https://cat', cursor: null }, { ...deps, fetchPage: async () => { throw new Error('catalog answered 500: boom'); } }), /boom/);
  let asked = 0;
  await assert.rejects(runSync({ catalogUrl: 'https://cat', cursor: null }, { ...deps, fetchPage: async () => { asked++; throw new Error(asked === 1 ? 'catalog answered 400: {"code":"42703"}' : 'catalog answered 503: down'); } }), /down/);
  assert.equal(asked, 2);
  // A stream with no fallback throws the missing-column error
  await assert.rejects(runSync({ catalogUrl: 'https://cat', cursor: null, stream: STREAMS.series }, { ...deps, fetchPage: async () => { throw new Error('catalog answered 400: {"code":"42703"}'); } }), /42703/);
}

console.log('catalog sync tests passed');
