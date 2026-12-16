// The catalog sync itself, without any Deno or Supabase specifics, so Node can test it (sync.test.js).
// index.ts wires it to the shop's database and the catalog's public REST API.

/** The facts about the book itself (js/import/comet.js FACTS, which sync.test.js checks this matches: this file is deployed alone). */
const FACTS = [
  'publisher_name', 'imprint_name', 'page_count', 'media_rating', 'adult', 'primary_format_type', 'series_type', 'series_frequency', 'max_issue',
];
const BASE_FIELDS = [
  'id', 'title', 'issue_number', 'variant', 'publisher', 'retail_price', 'foc_date', 'release_date', 'upc', 'isbn',
  'creators', 'mature', 'description', 'cover_url', 'cover_thumb_url', 'distributor', 'sku', 'badges', 'status',
];
/** Catalog columns copied to the shops (category comes through as its slug; of the statuses, only Canceled carries over). */
export const FIELDS = [...BASE_FIELDS, ...FACTS, 'updated_at'];
export const PAGE_SIZE = 500;

/**
 * What a shop copies from the catalog, in this order: the distributors (FIRST: a title's distributor refers to one), the
 * titles, then the Series list and series merges, the Artists list and artist renames, the publisher defaults and each
 * title's distributor listings. Each is read oldest change first (`id` breaks ties) and applied by its own database
 * function. A stream marked `optional` is newer than some catalogs: when the catalog lacks its table or a column it is
 * skipped, and the rest still copies.
 */
export const STREAMS = {
  items: {
    path: 'items', select: `${FIELDS.join(',')},category:categories(slug)`, id: 'id', rpc: 'catalog_apply',
    // A catalog that doesn't have the facts' columns yet (the canary shop deploys first): copy the titles without them.
    fallback: `${[...BASE_FIELDS, 'updated_at'].join(',')},category:categories(slug)`,
  },
  series: { path: 'series_catalog', select: 'key,title,publisher,cover_url,updated_at', id: 'key', rpc: 'catalog_apply_series', label: 'Series list' },
  series_merges: { path: 'series_aliases', select: 'from_key,to_key,updated_at', id: 'from_key', rpc: 'catalog_apply_series_merges', label: 'Series merges' },
  artists: { path: 'creator_catalog', select: 'key,name,source,blocked,updated_at', id: 'key', rpc: 'catalog_apply_artists', label: 'Artists list' },
  artist_renames: { path: 'creator_aliases_named', select: 'from_key,to_key,to_name,updated_at', id: 'from_key', rpc: 'catalog_apply_artist_renames', label: 'Artist renames' },
  distributors: {
    path: 'distributors', select: 'key,name,status,closed_on,default_rank,updated_at', id: 'key', rpc: 'catalog_apply_distributors',
    label: 'Distributors', optional: true,
  },
  publisher_defaults: {
    path: 'distributor_publisher_defaults', select: 'id,publisher_key,format,distributor,updated_at', id: 'id',
    rpc: 'catalog_apply_publisher_defaults', label: 'Publisher defaults', optional: true,
  },
  default_changes: {
    path: 'default_changes', select: 'id,changes,changed_at,updated_at', id: 'id',
    rpc: 'catalog_apply_default_changes', label: 'Default changes', optional: true,
  },
  listings: {
    path: 'item_listings',
    select: 'id,item_id,distributor,stock_code,full_title,price_usd,initial_order_date,foc_date,on_sale_date,sales_status_code,withdrawn_on,updated_at',
    id: 'id', rpc: 'catalog_apply_listings', label: 'Listings', optional: true,
  },
};
/** Copied before the titles, which refer to them (items.distributor is a foreign key). */
export const FIRST = ['distributors'];
/** Copied after the titles. */
export const LISTS = ['series', 'series_merges', 'artists', 'artist_renames', 'publisher_defaults', 'default_changes', 'listings'];

/** A PostgREST filter value: numbers as they are, text quoted (a key can hold spaces or commas). */
const value = (v) => (typeof v === 'number' ? String(v) : `"${String(v).replace(/[\\"]/g, '\\$&')}"`);

/**
 * The catalog REST query for the next page after the cursor: oldest change first, ties broken by id, so a
 * page boundary inside one timestamp neither skips nor repeats a row. With `until` (an ISO time) the page only has rows
 * saved before it.
 */
export function pageUrl(catalogUrl, cursor, limit = PAGE_SIZE, stream = STREAMS.items, until = null) {
  const q = new URLSearchParams({
    select: stream.select,
    order: `updated_at.asc,${stream.id}.asc`,
    limit: String(limit),
  });
  if (cursor?.at) q.set('or', `(updated_at.gt."${cursor.at}",and(updated_at.eq."${cursor.at}",${stream.id}.gt.${value(cursor.id ?? 0)}))`);
  if (until) q.set('updated_at', `lt.${until}`);
  return `${catalogUrl.replace(/\/+$/, '')}/rest/v1/${stream.path}?${q}`;
}

/** True when the catalog's answer says it has no table `path` yet (a shop updated before the catalog's database was). */
export function isMissingTable(error, path = 'item_listings') {
  const m = String(error?.message ?? error);
  return /^catalog answered 404\b/.test(m) || m.includes('PGRST205') || (m.includes('does not exist') && m.includes(path));
}

/** True when the catalog's answer says a selected column doesn't exist there (Postgres 42703, in the body fetchPage quotes). */
export function isMissingColumn(error) {
  return String(error?.message ?? error).includes('42703');
}

/** A catalog row as its apply function takes it. (Streams are compared by path: the fallback stream is a copy.) */
export function toRow(item, stream = STREAMS.items) {
  const { category, updated_at, ...rest } = item;
  return stream.path === STREAMS.items.path ? { ...rest, category_slug: category?.slug ?? null } : rest;
}

/**
 * Copies one stream's catalog changes into the shop until there are none left or the time budget runs out (the next
 * hourly run carries on from the saved cursor).
 *
 * With `until`, only rows saved before that time are read (see pageUrl). A stream with a `fallback` select retries with it
 * when the catalog lacks a column (isMissingColumn), on any page, and keeps that select for the rest of the run; any other
 * error, or one from the retry, is thrown.
 *
 * deps: fetchPage(url) → catalog rows; apply(rows) → { inserted, updated, unchanged, failed, error };
 *       saveCursor({ at, id }); now() → ms
 */
export async function runSync({ catalogUrl, cursor, budgetMs = 100_000, stream = STREAMS.items, until = null }, deps) {
  const started = deps.now();
  const totals = { inserted: 0, updated: 0, unchanged: 0, failed: 0, pages: 0, error: null, done: false };
  let at = cursor?.at ?? null;
  let id = cursor?.id ?? null;
  while (deps.now() - started < budgetMs) {
    const url = (s) => pageUrl(catalogUrl, at ? { at, id } : null, PAGE_SIZE, s, until);
    let rows;
    try {
      rows = await deps.fetchPage(url(stream));
    } catch (err) {
      if (!stream.fallback || !isMissingColumn(err)) throw err;
      // Ask again for the same page without the new columns, and keep that select for the rest of the run.
      stream = { ...stream, select: stream.fallback, fallback: undefined };
      rows = await deps.fetchPage(url(stream));
    }
    if (!rows.length) {
      totals.done = true;
      break;
    }
    const r = await deps.apply(rows.map((row) => toRow(row, stream)));
    for (const k of ['inserted', 'updated', 'unchanged', 'failed']) totals[k] += r[k] ?? 0;
    totals.error ??= r.error ?? null;
    totals.pages++;
    const last = rows[rows.length - 1];
    at = last.updated_at;
    id = last[stream.id];
    await deps.saveCursor({ at, id });
    if (rows.length < PAGE_SIZE) {
      totals.done = true;
      break;
    }
  }
  return totals;
}

const WEEK_MS = 7 * 24 * 3600 * 1000;

/**
 * Where the listings stream reads from. It starts over once a week: a listing is passed over (its title is hidden on the
 * catalog, it failed to copy, or its distributor isn't registered yet) and the cursor moves on, so only a fresh
 * read-through brings it in later. `since` (an ISO time) is when the current read-through began and stays in every saved
 * cursor; none, or one 7 or more days old, means start from the beginning with since = now. Unchanged listings write nothing.
 */
export function listingsCursor(cursor, now) {
  const since = cursor?.since;
  if (since && Date.parse(now) - Date.parse(since) < WEEK_MS) return cursor;
  return { since: now };
}

/**
 * The lists `names` (default LISTS; index.ts also runs FIRST before the titles), each with its own saved cursor (cursors[name],
 * saved through deps.saveCursors(cursors)). Listings wait until the titles finished, are read only up to when the run
 * started, and restart weekly (listingsCursor). An `optional` stream the catalog doesn't have yet (its table is missing,
 * or a column: isMissingTable, isMissingColumn) is skipped (null, no cursor saved); every other error, including the shop
 * database's, is thrown. A list with no time left is null.
 *
 * deps: now() → ms; fetchPage(url); apply(rpc) → async rows → result; saveCursors(cursors)
 */
export async function runLists({ catalogUrl, cursors, titlesDone, startedAt, budgetMs = 100_000, names = LISTS }, deps) {
  const lists = {};
  for (const name of names) {
    const left = budgetMs - (deps.now() - startedAt);
    if (left <= 0 || (name === 'listings' && !titlesDone)) {
      lists[name] = null;
      continue;
    }
    const stream = STREAMS[name];
    const listings = name === 'listings';
    let cursor = cursors[name] ?? null;
    if (listings) {
      const start = listingsCursor(cursor, new Date(deps.now()).toISOString());
      if (start !== cursor) {
        cursors[name] = cursor = start;
        await deps.saveCursors(cursors); // so a re-read that ends before its first page isn't restarted every hour
      }
    }
    // Only the catalog's answer to a page counts: an error from the shop's own database is never taken for a missing stream.
    let catalogLacksStream = false;
    const fetchPage = !stream.optional ? deps.fetchPage : async (url) => {
      try {
        return await deps.fetchPage(url);
      } catch (err) {
        catalogLacksStream = isMissingTable(err, stream.path) || isMissingColumn(err);
        throw err;
      }
    };
    try {
      lists[name] = await runSync({
        catalogUrl, cursor, budgetMs: left, stream,
        // Listings saved while the run reads would arrive before their title and be skipped for good: they wait for the next hour.
        until: listings ? new Date(startedAt).toISOString() : null,
      }, {
        now: deps.now,
        fetchPage,
        apply: deps.apply(stream.rpc),
        saveCursor: async (c) => {
          cursors[name] = listings ? { ...c, since: cursor.since } : c;
          await deps.saveCursors(cursors);
        },
      });
    } catch (err) {
      if (!catalogLacksStream) throw err;
      lists[name] = null;
    }
  }
  return lists;
}

/** One line for the shop's Recent Runs list, or null when nothing changed (quiet hours stay out of the log). */
export function summary(t, label) {
  if (!t.inserted && !t.updated && !t.failed) return null;
  const parts = [`${t.inserted} new`, `${t.updated} updated`];
  if (t.failed) parts.push(`${t.failed} failed (${t.error})`);
  if (!t.done) parts.push('more next hour');
  return (label ? `${label}: ` : '') + parts.join(', ');
}

/**
 * The titles' line and each list's, e.g. "3 new, 1 updated; Series list: 2 new, 0 updated", then, when `moved` titles
 * changed distributor, "Distributor choices: 3 titles moved". Null when nothing changed.
 */
export function summaryAll(byStream, moved = 0) {
  const lines = Object.entries(byStream).map(([name, t]) => t && summary(t, STREAMS[name].label)).filter(Boolean);
  if (moved > 0) lines.push(`Distributor choices: ${moved} ${moved === 1 ? 'title' : 'titles'} moved`);
  return lines.length ? lines.join('; ') : null;
}
