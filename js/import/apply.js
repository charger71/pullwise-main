// Writing a parsed distributor sheet into Supabase, for the admin Import page
// (signed-in staff). Parsing rules are in distributors.js; this file decides
// what changes in the database.
//
// Environment-specific pieces are passed in: how to fetch covers that live on
// another site (PRH, funko.com) — the browser goes via the fetch-cover Edge
// Function because of CORS — and, for the daily PRH import in Node
// (tools/prh-auto-import.mjs), where pictures are stored and how a card copy is made.

import { must } from '../util.js';
import { putMedia } from '../media-store.js';
import { addDays, weekStart } from '../dates.js';
import { autoBadges } from './distributors.js';
import { FACTS } from './comet.js';

// Distributor fields refreshed on every import. Staff-owned fields (status,
// hidden, staff pick, category) are never overwritten on titles already imported.
const SYNCED = ['title', 'issue_number', 'variant', 'publisher', 'price', 'foc_date', 'release_date', 'upc', 'isbn', 'creators', 'mature', 'description', ...FACTS];
// Sheet field → items column where they differ. A sheet's price is the retail price; the shop's own price
// (shop_price) is set by staff and wins over it (items.price is kept as whichever applies, by a trigger).
const COLUMN = { price: 'retail_price' };
// Wording distributors keep re-casing or re-spacing between sheets ('DC Comics' / 'DC COMICS', 'MG-Middle Grade' / 'MG - MIDDLE GRADE'):
// not a change, so a title isn't rewritten (and every shop made to copy it) each time. What is stored stays as written.
const LOOSE = new Set(['publisher_name', 'imprint_name', 'media_rating']);
const looseText = (s) => String(s).toLowerCase().replace(/\s*[-\u2013\u2014]\s*/g, '-').replace(/\s+/g, ' ').trim();
const col = (k) => COLUMN[k] ?? k;

function* chunks(arr, n) {
  for (let i = 0; i < arr.length; i += n) yield arr.slice(i, i + n);
}

async function pool(items, size, fn) {
  let next = 0;
  await Promise.all(
    Array.from({ length: Math.min(size, items.length) }, async () => {
      while (next < items.length) await fn(items[next++]);
    }),
  );
}

/**
 * Status for a title imported for the first time, matching what the daily status
 * job would reach. Titles releasing later this week are "New This Wednesday" until
 * release day, then "Just Arrived" for the rest of the shop week (Sunday to Saturday);
 * older ones are Available; later ones are Pre-Orders. Nothing already out sits as a
 * Pre-Order that can't be reserved.
 */
function initialStatus(item, today) {
  const start = weekStart(today);
  if (!item.release_date || item.release_date >= addDays(start, 7)) return { status: 'pre_order' };
  if (item.release_date > today) return { status: 'new_this_wednesday' };
  return { status: item.release_date >= start ? 'just_arrived' : 'available', arrived_on: item.release_date };
}

/** Existing rows for these SKUs, keyed by SKU. */
async function existingBySku(sb, distributor, skus) {
  const map = new Map();
  for (const batch of chunks(skus, 200)) {
    const rows = await must(sb.from('items').select('id,sku,upc,cover_url,status').eq('distributor', distributor).in('sku', batch));
    rows.forEach((r) => map.set(r.sku, r));
  }
  return map;
}

/** The title each of these codes is stored for as a listing, keyed by code, whatever distributor the title is under now. */
async function titlesByListing(sb, distributor, codes) {
  const map = new Map();
  for (const batch of chunks(codes, 200)) {
    const rows = await must(sb.from('item_listings').select('stock_code,item:items(id,title,issue_number,variant,distributor,publisher)').eq('distributor', distributor).in('stock_code', batch));
    rows.forEach((r) => r.item && map.set(r.stock_code, r.item));
  }
  return map;
}

/**
 * What an import would do, without writing anything. New rows whose UPC or ISBN
 * already belongs to another title (e.g. a Penguin Random House sheet listing a
 * graphic novel that came in on a Lunar sheet) are left out as `duplicates`: the
 * database allows each UPC once, and the same book shouldn't be listed twice.
 * Whichever listing was imported first stays, except that Lunar takes over DC titles PRH listed first (takesOver):
 * those come back in `takeovers`, to be switched to Lunar's listing on the same row.
 * With `rule` (the shop's distributor rule is on) nothing is taken over: such a row is a listing like any other, and
 * the rule decides which distributor the title is ordered from. A row whose code is already stored as a listing (the rule
 * moved the title off it, or the catalog added a second code) is a listing on that title too, whatever distributor the
 * title is under and whatever the row's UPC and ISBN say.
 * A row whose code is on a stored title under ANOTHER distributor is that distributor's book too: it comes back in
 * `listings` (with `existingTitle`), to be kept as a second listing on that title instead of a new title. A holder
 * that is another row of the same sheet, or a title under the same distributor (X-Men variants sharing a UPC), stays a duplicate.
 * A sheet with no distributor of its own (generic spreadsheets and Funko lists, distributor 'other') never makes listings: its rows stay duplicates.
 * The exception, with `rule`: a code already stored as a listing, as above.
 * A title already stored whose sheet row now gives a UPC another title
 * holds (a mistake in the sheet, seen on Lunar) keeps its stored UPC and refreshes everything else: it comes back
 * without `upc` in `known`, and is listed in `upcClashes` for someone to check.
 * @returns {Promise<{ fresh: object[], known: object[], duplicates: object[], takeovers: object[], listings: object[], upcClashes: object[], existing: Map }>}
 */
export async function planImport(sb, { distributor, items, rule = false }) {
  const existing = await existingBySku(sb, distributor, items.map((i) => i.sku));
  const unseen = items.filter((i) => !existing.has(i.sku));
  const moved = new Set(items.filter((i) => i.upc && existing.has(i.sku) && existing.get(i.sku).upc !== i.upc));
  const taken = new Map();
  const stored = new Map(); // every stored title holding a code (ISBN isn't unique), lowest id first
  for (const field of ['upc', 'isbn']) {
    const values = [...new Set([...unseen, ...(field === 'upc' ? moved : [])].map((i) => i[field]).filter(Boolean))];
    for (const batch of chunks(values, 200)) {
      const rows = await must(sb.from('items').select(`id,${field},title,issue_number,variant,distributor,publisher`).in(field, batch));
      rows.forEach((r) => {
        taken.set(`${field}:${r[field]}`, r);
        stored.set(`${field}:${r[field]}`, [...(stored.get(`${field}:${r[field]}`) ?? []), r]);
      });
    }
  }
  const byCode = rule ? await titlesByListing(sb, distributor, unseen.map((i) => i.sku)) : new Map();
  // Before any row is placed, so the order of the sheet doesn't matter: another row with the UPC or ISBN of one matched by
  // its code is a duplicate, unless a different title has that UPC or ISBN.
  for (const i of unseen.filter((u) => byCode.has(u.sku))) {
    for (const key of ['upc', 'isbn'].filter((f) => i[f]).map((f) => `${f}:${i[f]}`)) {
      if (!stored.has(key) || stored.get(key).some((h) => h.id === byCode.get(i.sku).id)) taken.set(key, i);
    }
  }
  const fresh = [];
  const duplicates = [];
  const takeovers = [];
  const listings = [];
  for (const i of unseen) {
    const keys = ['upc', 'isbn'].filter((f) => i[f]).map((f) => `${f}:${i[f]}`);
    if (byCode.has(i.sku)) {
      listings.push({ ...i, existingTitle: byCode.get(i.sku) });
      continue;
    }
    const holders = keys.map((k) => taken.get(k)).filter(Boolean);
    const target = rule ? undefined : holders.find((h) => takesOver(distributor, i, h));
    const holder = target ?? holders[0];
    if (target) {
      // The sheet's UPC stays out when a third title holds it (the database allows each UPC once).
      const upcHolder = i.upc && taken.get(`upc:${i.upc}`);
      const { upc, ...rest } = i;
      takeovers.push({ ...(upcHolder && upcHolder.id !== holder.id ? rest : i), existingTitle: holder });
      keys.forEach((k) => taken.set(k, i)); // a second row with the same UPC or ISBN in this sheet is a duplicate
    } else if (holder) {
      // Only a stored title (it has an id) under another distributor makes a listing; any holder under this
      // distributor means the book is already here, so the row stays a duplicate.
      const storedHolders = keys.flatMap((k) => (stored.get(k) ?? []).slice().sort((a, b) => a.id - b.id));
      const sameDistributor = storedHolders.some((h) => h.distributor === distributor);
      const inSheet = holders.some((h) => !h.id); // an earlier row of this sheet already has the code
      // A generic sheet or Funko list ('other') has no distributor of its own: its codes are made up, so it never adds a listing.
      const listed = distributor === 'other' || sameDistributor || inSheet ? null : storedHolders.find((h) => h.distributor);
      if (listed) {
        listings.push({ ...i, existingTitle: listed });
        keys.forEach((k) => taken.set(k, i)); // a second row with the same UPC or ISBN in this sheet is a duplicate
      } else duplicates.push({ ...i, existingTitle: holder });
    } else {
      fresh.push(i);
      keys.forEach((k) => taken.set(k, i)); // a second row with the same UPC or ISBN in this sheet
    }
  }
  const upcClashes = [];
  const known = items.filter((i) => existing.has(i.sku)).map((i) => {
    if (!moved.has(i)) return i;
    const holder = taken.get(`upc:${i.upc}`);
    if (!holder) {
      taken.set(`upc:${i.upc}`, i);
      return i;
    }
    upcClashes.push({ ...i, existingTitle: holder });
    const { upc, ...rest } = i;
    return rest;
  });
  return { existing, fresh, known, duplicates, takeovers, listings, upcClashes };
}

/**
 * Does a sheet's title replace the listing already stored under another distributor? DC's books are ordered through
 * Lunar, so Lunar takes over a DC title PRH listed first (PRH often lists DC trades before Lunar's sheets do): the same
 * row becomes Lunar's, keeping its id, so shops' copies, pull lists and orders stay linked. Every other title stays
 * with whichever listing came first.
 */
export function takesOver(distributor, item, holder) {
  const dc = (p) => /^DC\b/i.test(p ?? '');
  return distributor === 'lunar' && holder?.distributor === 'prh' && (dc(holder.publisher) || dc(item.publisher));
}

// PRH's "Cover Coming Soon" pictures (SHA-1 of the bytes), served at a title's cover address until the real one
// is up. Saving one as the cover would keep it for good, since only titles without a cover are fetched again, so
// one is taken as no cover yet, stored or freshly downloaded, and the next import tries again.
const PLACEHOLDER_COVERS = ['88f89a9e1a6667e18528f8031425f8c85a1a4bde', '48fb1ed2e323dd5c0ca2c56d46845ce240899620'];

/** Is this stored cover address one of PRH's placeholders? Cover file names carry the picture's hash (uploadCover). */
export function isPlaceholderCover(url) {
  const hash = /-([0-9a-f]{10})\.\w+$/.exec(url ?? '')?.[1];
  return !!hash && PLACEHOLDER_COVERS.some((h) => h.startsWith(hash));
}

/** What a title without a cover stores: the storefront and admin then show the usual "no cover". */
const NO_COVER = { cover_url: null, cover_thumb_url: null };

/** Does this stored row have a real cover (not none, not a placeholder)? */
const hasCover = (row) => !!row?.cover_url && !isPlaceholderCover(row.cover_url);

const isPng = (b) => b[0] === 0x89 && b[1] === 0x50 && b[2] === 0x4e && b[3] === 0x47;

async function sha1(bytes) {
  const digest = await globalThis.crypto.subtle.digest('SHA-1', bytes);
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

/**
 * Cover bytes for an item: its picture in the sheet if it has a real one,
 * otherwise from another site via `fetchRemote`.
 */
async function coverBytes(item, { images, imagesByRow, fetchRemote }) {
  if (!item.cover) return null;
  // A better picture on the distributor's site (Lunar hi-res) wins; if it isn't
  // there or can't be fetched, fall through to the picture in the sheet.
  if (item.cover.preferUrl && item.cover.url) {
    const got = await fetchRemote({ url: item.cover.url }).catch(() => null);
    if (got?.bytes) return { ...got, hires: true };
  }
  if (item.cover.embedded || item.cover.row != null) {
    const read = item.cover.embedded ? images?.get(item.cover.embedded) : imagesByRow?.get(item.cover.row);
    const bytes = read ? await read() : null;
    // Tiny images are blank placeholders some exports use (e.g. a 186-byte solid square), not covers.
    if (bytes && bytes.length >= 1024) return { bytes, type: isPng(bytes) ? 'image/png' : 'image/jpeg' };
  }
  if (item.cover.funkoItem) return fetchRemote({ funkoItem: item.cover.funkoItem, keywords: item.cover.keywords });
  // (Not again when it was just tried as the better picture.)
  if (item.cover.url && !item.cover.preferUrl) return fetchRemote({ url: item.cover.url });
  return null;
}

async function uploadCover(sb, distributor, item, ctx) {
  const got = await coverBytes(item, ctx);
  if (!got?.bytes) return null;
  const extOf = (type) => (type === 'image/png' ? 'png' : type === 'image/webp' ? 'webp' : 'jpg');
  const ext = extOf(got.type);
  // A content fingerprint in the name gives every new image a new URL, so browser
  // and CDN caches (a week) never keep showing the picture it replaced.
  const fullHash = await sha1(got.bytes);
  if (PLACEHOLDER_COVERS.includes(fullHash)) return null;
  const hash = fullHash.slice(0, 10);
  const path = `covers/${distributor}/${item.sku.replace(/[^\w.-]/g, '_')}-${got.hires ? 'hires-' : ''}${hash}.${ext}`;
  const put = ctx.putMedia ?? putMedia;
  const url = await put(sb, path, got.bytes, { contentType: got.type, upsert: true, cacheControl: '604800' });
  // A small copy for cards and lists, so a page of covers isn't hundreds of KB per picture. If it can't be made
  // the title just uses the full-size cover.
  let thumbUrl = null;
  const thumb = ctx.makeThumb ? await ctx.makeThumb(got.bytes, got.type, item).catch(() => null) : null;
  if (thumb?.bytes) {
    const thumbPath = path.replace(/\.\w+$/, `-sm.${extOf(thumb.type)}`);
    thumbUrl = await put(sb, thumbPath, thumb.bytes, { contentType: thumb.type, upsert: true, cacheControl: '604800' });
  }
  return { url, thumbUrl };
}

/**
 * Swap PRH "Cover Coming Soon" covers for the real ones, whatever the title's on-sale date (the daily import only
 * sees the next 13 weeks). Finds them by the hash in the file name, and by downloading the few covers saved before
 * names carried one. A title whose real cover still isn't up loses the placeholder (it shows the usual "no cover"
 * until the daily import finds the real one); it's counted as still coming.
 * @param opts { distributor, coverUrl(sku) → address of the title's cover at the source, fetchRemote, makeThumb,
 *               putMedia, onProgress }
 * @returns { checked, placeholders, replaced, stillComing, cleared, errors }
 */
export async function refreshPlaceholderCovers(sb, opts) {
  const { distributor } = opts;
  const rows = [];
  for (let from = 0; ; from += 1000) {
    const page = await must(sb.from('items').select('id,sku,title,cover_url').eq('distributor', distributor).not('cover_url', 'is', null).order('id').range(from, from + 999));
    rows.push(...page);
    if (page.length < 1000) break;
  }
  const unnamed = rows.filter((r) => !/-[0-9a-f]{10}\.\w+$/.test(r.cover_url));
  const placeholders = rows.filter((r) => isPlaceholderCover(r.cover_url));
  const errors = [];
  await pool(unnamed, 6, async (r) => {
    const got = await opts.fetchRemote({ url: r.cover_url }).catch(() => null);
    if (got?.bytes && PLACEHOLDER_COVERS.includes(await sha1(got.bytes))) placeholders.push(r);
  });
  const { saved, savedIds, errors: failed } = await saveSourceCovers(sb, placeholders, { ...opts, cover: (sku) => ({ url: opts.coverUrl(sku) }) });
  errors.push(...failed);
  const waiting = placeholders.filter((r) => !savedIds.has(r.id));
  for (const batch of chunks(waiting.map((r) => r.id), 100)) {
    await must(sb.from('items').update(NO_COVER).in('id', batch));
  }
  return { checked: rows.length, placeholders: placeholders.length, replaced: saved, stillComing: placeholders.length - saved - errors.length, cleared: waiting.length, errors };
}

/**
 * Fetch each title's cover from its source (opts.cover(sku) → the item's cover, as a parser gives it) and save it on
 * the title. A title whose cover isn't up yet is left as it is.
 * @returns { saved, errors }
 */
async function saveSourceCovers(sb, rows, opts) {
  const progress = opts.onProgress ?? (() => {});
  const errors = [];
  const savedIds = new Set();
  let done = 0;
  await pool(rows, 6, async (r) => {
    try {
      const uploaded = await uploadCover(sb, opts.distributor, { sku: r.sku, title: r.title, cover: opts.cover(r.sku) }, opts);
      if (uploaded) {
        await must(sb.from('items').update({ cover_url: uploaded.url, cover_thumb_url: uploaded.thumbUrl ?? null }).eq('id', r.id));
        savedIds.add(r.id);
      }
    } catch (err) {
      errors.push(`${r.title} (${r.sku}): ${err.message}`);
    }
    progress(`Covers ${++done} of ${rows.length}`);
  });
  return { saved: savedIds.size, savedIds, errors };
}

/**
 * Give every title from a distributor that has no cover the one its source has now, whatever its dates (the daily
 * imports only fetch covers for titles in the sheets they read). Shops copy the covers on their next catalog-sync.
 * @param opts { distributor, cover(sku) → the title's cover at the source ({ url, preferUrl }), fetchRemote, makeThumb,
 *               putMedia, onProgress }
 * @returns { missing, filled, stillMissing, errors }
 */
export async function fillMissingCovers(sb, opts) {
  const rows = [];
  for (let from = 0; ; from += 1000) {
    const page = await must(sb.from('items').select('id,sku,title').eq('distributor', opts.distributor).is('cover_url', null).order('id').range(from, from + 999));
    rows.push(...page);
    if (page.length < 1000) break;
  }
  const { saved, errors } = await saveSourceCovers(sb, rows, opts);
  return { missing: rows.length, filled: saved, stillMissing: rows.length - saved - errors.length, errors };
}

/** Which title a listing went on, for the import's log lines. */
const holderName = (distributor) => (!distributor ? 'a title with no distributor' : distributor === 'other' ? 'a title added by hand' : `${distributor.toUpperCase()} title`);

const titleName = (t) => [t.title, t.issue_number && `#${t.issue_number}`, t.variant].filter(Boolean).join(' ');

/**
 * Tell the catalog which sheet rows the distributor listed today (title wording, first order date, sales status) on
 * the listings already stored for them; the database leaves unchanged values alone. Gets the sheet's full parsed
 * list, not just what changed. Fields a sheet doesn't have are left out of the row.
 * @returns {Promise<number>} how many listings were updated
 */
export async function recordListings(sb, distributor, items, on) {
  const rows = items.map((i) => Object.fromEntries(Object.entries({
    stock_code: i.sku, full_title: i.full_title, initial_order_date: i.initial_order_date, sales_status_code: i.sales_status_code,
  }).filter(([, v]) => v !== undefined)));
  let n = 0;
  for (const batch of chunks(rows, 500)) {
    n += Number(await must(sb.rpc('record_listings', { p_distributor: distributor, p_rows: batch, p_on: on }))) || 0;
  }
  return n;
}

/** A UPC clash for the logs: which title kept its UPC, and who holds the one the sheet gave it. */
export function upcClashLine(i) {
  return `${i.sku} ${titleName(i)}: the sheet's UPC ${i.upc} is already on ${titleName(i.existingTitle)}`;
}

/** A title left out because its UPC or ISBN is already on another one (planImport's duplicates), for Import → Left Out. */
export function duplicateTitle(d) {
  const sameUpc = d.upc && d.existingTitle.upc === d.upc;
  return { sku: d.sku, title: titleName(d), on: titleName(d.existingTitle), code: sameUpc ? `UPC ${d.upc}` : `ISBN ${d.isbn}` };
}

/**
 * Write a parsed sheet to the database.
 * @param sb        Supabase client allowed to write items and storage
 * @param parsed    parseSheet() result
 * @param opts      { images, imagesByRow, fetchRemote, makeThumb, putMedia, today, onSale, onProgress, rule }
 *                  makeThumb(bytes, type, item) → { bytes, type } | null makes the small card copy of a cover;
 *                  putMedia(sb, path, bytes, opts) → url stores a picture (default: media-store.js);
 *                  rule: the shop's distributor rule is on (see planImport), so it is applied once everything is written
 * @returns summary { added, updated, skipped, duplicates, duplicateTitles (duplicateTitle), listed, listedTitles (lines), switched, switchedTitles (lines),
 *                    upcClashes (lines), arrived, covers, coversMissing, coverErrors }; with `rule` also moved (titles the rule
 *                    moved to another distributor), and moveError when the rule couldn't be applied
 */
export async function applyImport(sb, parsed, opts) {
  const { distributor, skipped } = parsed;
  const items = opts.onSale ? parsed.items.map((i) => ({ ...i, release_date: opts.onSale })) : parsed.items;
  const progress = opts.onProgress ?? (() => {});
  const rule = opts.rule === true;
  const first = await planImport(sb, { distributor, items, rule });
  const categories = new Map((await must(sb.from('categories').select('id,slug'))).map((c) => [c.slug, c.id]));

  // Covers: for new titles and for known titles still missing one (or showing a placeholder), and the new
  // distributor's picture for titles it takes over (they keep the old one if it has none).
  const needCover = [...first.fresh, ...first.known.filter((i) => !hasCover(first.existing.get(i.sku))), ...first.takeovers];
  const coverUrls = new Map();
  const thumbUrls = new Map();
  const coverErrors = [];
  let done = 0;
  await pool(needCover, 6, async (item) => {
    try {
      const uploaded = await uploadCover(sb, distributor, item, opts);
      if (uploaded) {
        coverUrls.set(item.sku, uploaded.url);
        if (uploaded.thumbUrl) thumbUrls.set(item.sku, uploaded.thumbUrl);
      }
    } catch (err) {
      coverErrors.push(`${item.title}: ${err.message}`);
    }
    progress(`Covers ${++done} of ${needCover.length}`);
  });

  // Plan again right before writing: fetching covers takes a while, and titles saved in the meantime (another
  // import in another tab, or by hand) are updated rather than inserted a second time.
  const { existing, fresh, known, duplicates, takeovers, listings, upcClashes } = await planImport(sb, { distributor, items, rule });
  // A title that gained a cover in the meantime keeps it.
  for (const i of known) if (hasCover(existing.get(i.sku))) (coverUrls.delete(i.sku), thumbUrls.delete(i.sku));

  // undefined = the sheet doesn't provide this field: leave the stored value
  // alone (null still clears it). New rows just get NULL for it.
  const synced = (i) => Object.fromEntries(SYNCED.filter((k) => i[k] !== undefined).map((k) => [col(k), i[k] ?? null]));

  progress('Saving titles…');
  // New rows share one column set, so a bulk insert never NULLs anything by accident.
  const newRows = fresh.map((i) => ({
    ...Object.fromEntries(SYNCED.map((k) => [col(k), i[k] ?? null])),
    mature: i.mature ?? false, // NOT NULL; sheets without a rating column leave it undefined
    distributor,
    sku: i.sku,
    status: 'pre_order',
    arrived_on: null,
    ...initialStatus(i, opts.today),
    category_id: categories.get(i.category) ?? null,
    badges: autoBadges(i), // #1, one-shot, limited series, facsimile, blind bag
    cover_url: coverUrls.get(i.sku) ?? null,
    cover_thumb_url: thumbUrls.get(i.sku) ?? null,
  }));
  for (const batch of chunks(newRows, 100)) await must(sb.from('items').insert(batch));

  // Upsert on (distributor, sku) touching only synced columns (+ cover if newly
  // found). Every row in one bulk upsert must have the same columns — PostgREST
  // sets a column missing from some rows to NULL, which would wipe stored values —
  // so group rows by their exact column set first.
  // A stored "Cover Coming Soon" whose real cover still isn't up is cleared, so the title shows the usual "no cover".
  const coverFor = (i) => coverUrls.has(i.sku) ? { cover_url: coverUrls.get(i.sku), cover_thumb_url: thumbUrls.get(i.sku) ?? null }
    : isPlaceholderCover(existing.get(i.sku)?.cover_url) ? NO_COVER : null;
  const coverOnly = known.filter((i) => i.coverOnly);
  const groups = new Map();
  for (const i of known.filter((k) => !k.coverOnly)) {
    const row = { ...synced(i), distributor, sku: i.sku, ...coverFor(i) };
    const key = Object.keys(row).sort().join(',');
    groups.set(key, [...(groups.get(key) ?? []), row]);
  }
  for (const rows of groups.values()) {
    for (const batch of chunks(rows, 100)) await must(sb.from('items').upsert(batch, { onConflict: 'distributor,sku' }));
  }
  // Titles stored exactly as the sheet lists them, only missing a cover: saved again only when one turned up, and
  // then just the picture, so shops don't copy every cover-less title again each day.
  for (const i of coverOnly) {
    const cover = coverFor(i);
    if (cover) await must(sb.from('items').update(cover).eq('id', existing.get(i.sku).id));
  }

  // Titles taken over from another distributor: the same row, now this distributor's code and details.
  for (const i of takeovers) {
    const cover = coverUrls.has(i.sku) ? { cover_url: coverUrls.get(i.sku), cover_thumb_url: thumbUrls.get(i.sku) ?? null } : {};
    await must(sb.from('items').update({ ...synced(i), distributor, sku: i.sku, ...cover }).eq('id', i.existingTitle.id));
  }

  // A book another distributor brought in: this distributor's code, price and dates as a second listing on that title.
  // Never writes items. Rows are grouped by column set so a field the sheet lacks keeps its stored value.
  const listingGroups = new Map();
  for (const i of listings) {
    const row = Object.fromEntries(Object.entries({
      item_id: i.existingTitle.id, distributor, stock_code: i.sku, price_usd: i.price, foc_date: i.foc_date, on_sale_date: i.release_date,
      full_title: i.full_title, initial_order_date: i.initial_order_date, sales_status_code: i.sales_status_code, last_seen_on: opts.today,
    }).filter(([, v]) => v != null)); // a blank cell (null) is as unknown as a missing column: keep the stored value
    const key = Object.keys(row).sort().join(',');
    listingGroups.set(key, [...(listingGroups.get(key) ?? []), row]);
  }
  for (const rows of listingGroups.values()) {
    for (const batch of chunks(rows, 100)) await must(sb.from('item_listings').upsert(batch, { onConflict: 'distributor,stock_code' }));
  }

  // Everything is saved by now, so a failure here isn't the import's: the next hourly update applies the rule again.
  const choices = {};
  if (rule) {
    try {
      choices.moved = Number((await must(sb.rpc('refresh_order_choices')))?.moved ?? 0);
    } catch (err) {
      Object.assign(choices, { moved: 0, moveError: err.raw ?? err.message });
    }
  }

  return {
    added: fresh.length,
    updated: known.length - coverOnly.length,
    skipped: skipped.length,
    duplicates: duplicates.length,
    duplicateTitles: duplicates.map(duplicateTitle),
    listed: listings.length,
    listedTitles: listings.map((i) => `${i.sku} ${titleName(i)} (on ${holderName(i.existingTitle.distributor)})`),
    switched: takeovers.length,
    switchedTitles: takeovers.map((i) => `${i.sku} ${titleName(i)} (was ${i.existingTitle.distributor.toUpperCase()})`),
    upcClashes: upcClashes.map(upcClashLine),
    arrived: newRows.filter((r) => r.status !== 'pre_order').length,
    covers: coverUrls.size,
    // (A title taken over without a new picture keeps the one it had.)
    coversMissing: needCover.filter((i) => !i.existingTitle && !coverUrls.has(i.sku)).length,
    coverErrors,
    ...choices,
  };
}

/**
 * Is a title already stored exactly as the sheet lists it (and with a cover)? The daily automatic imports leave
 * those out: re-saving them would mark them changed, and every shop would copy them all again each day.
 * Fields the sheet doesn't provide (undefined) don't count.
 */
export function unchanged(item, row) {
  return hasCover(row) && sameFields(item, row);
}

/** Does the stored row already hold everything the sheet lists for the title? (Its cover aside.) */
export function sameFields(item, row) {
  if (!row) return false;
  return SYNCED.every((k) => {
    if (item[k] === undefined) return true;
    const a = item[k] ?? null;
    const b = row[col(k)] ?? null;
    if (LOOSE.has(k)) return a == null ? b == null : b != null && looseText(a) === looseText(b);
    return k === 'price' ? (a == null ? b == null : b != null && Number(a) === Number(b)) : a === b;
  });
}

/**
 * A parsed sheet without the titles stored exactly as it lists them (see unchanged); `unchanged` is how many.
 * Titles stored as listed but still without a cover stay in, marked coverOnly, so applyImport looks for their
 * picture without saving them again; they count as unchanged too.
 */
export async function withoutUnchanged(sb, parsed) {
  const stored = new Map();
  const skus = parsed.items.map((i) => i.sku);
  for (const batch of chunks(skus, 200)) {
    const rows = await must(sb.from('items').select(`sku,cover_url,${SYNCED.map(col).join(',')}`).eq('distributor', parsed.distributor).in('sku', batch));
    rows.forEach((r) => stored.set(r.sku, r));
  }
  const items = parsed.items
    .filter((i) => !unchanged(i, stored.get(i.sku)))
    .map((i) => (sameFields(i, stored.get(i.sku)) ? { ...i, coverOnly: true } : i));
  const same = parsed.items.filter((i) => sameFields(i, stored.get(i.sku))).length;
  return { ...parsed, items, unchanged: same };
}

/** Record an import run in job_log (shown on the admin Import page). */
export async function logImport(sb, results) {
  const failed = results.some((r) => r.error);
  await sb.from('job_log').insert({
    job: 'import',
    ok: !failed,
    message: results
      .map((r) => (r.error ? `${r.file}: FAILED — ${r.error}` : `${r.file}: ${r.added} added, ${r.updated} updated, ${r.skipped} skipped`))
      .join('; '),
    detail: results,
  });
}
