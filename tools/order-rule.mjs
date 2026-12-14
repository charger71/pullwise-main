#!/usr/bin/env node
// A shop's distributor rule: see what turning it on would move, turn it on, turn it off (the "Distributor rule" button:
// .github/workflows/order-rule.yml). Run on your computer, from the repo:
//
//   SUPABASE_ACCESS_TOKEN=… node tools/order-rule.mjs <shop-id> preview|on|off
//
//   preview  prints one line per title that would move, then how many would move and how many are already ordered and
//            would stay. It writes nothing. It never names a title hidden from customers or one that is already ordered.
//            A title whose own cutoff, price or release date the move would replace is marked.
//   on       turns the rule on and moves the titles (public.set_order_rule(true)); says how many moved. It refuses until
//            the shop has finished copying the catalog's distributor listings (see READY_SQL).
//   off      turns it off and puts the titles back (public.set_order_rule(false)); says how many moved, and which went back
//            to a cutoff that has passed.
// After on and off the switch is read back, and the run fails if it isn't what was asked for.
//
// The master catalog never has the rule, an unknown shop id or any other action is refused, all before any request.
// The SQL runs through Supabase's Management API, as tools/add-shop.mjs does. The repository's Actions logs are public,
// so the output holds titles and codes only: no customers, reservations or counts per title, and a database error is
// reported by its status alone, never its body (it can hold row data).

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');
const API = 'https://api.supabase.com/v1';
const ACTIONS = ['preview', 'on', 'off'];
/** The share of titles whose chosen listing may still be unmarked as the catalog's (titles since hidden in the catalog stay so). */
const UNFINISHED_OVER = 0.01;

// Every query this tool sends lives here, so the tests run the same text: supabase/tests/order_rule.test.sql runs them on
// a test database (`node tools/order-rule.mjs --sql preview|ready|enabled|late` prints one).

/**
 * What turning the rule on would move, one row per title (locked ones too, flagged). A title is found by the listing it
 * would move to: a listing belongs to one title. leftover: the title is the shop's own (no catalog_id) and the listing
 * it would go to was never seen in a distributor's file and has no name: a code staff corrected before the title editor
 * stopped leaving the old listing behind. own_cutoff, own_price, own_release: the title isn't out yet, and its value isn't
 * the one on its present listing (typed by hand, or the listing is newer), nor the one the move would give it.
 */
export const PREVIEW_SQL = `select i.id, p.title, p.from_distributor, p.from_code, p.to_distributor, p.to_code,
       coalesce(df.name, p.from_distributor) as from_name, coalesce(dt.name, p.to_distributor) as to_name,
       p.locked, i.hidden,
       (i.catalog_id is null and l.from_catalog = false and l.last_seen_on is null and l.full_title is null) as leftover,
       (u.upcoming and i.foc_date is distinct from h.foc_date and i.foc_date is distinct from l.foc_date) as own_cutoff,
       (u.upcoming and i.retail_price is distinct from h.price_usd and i.retail_price <> l.price_usd) is true as own_price,
       (u.upcoming and i.release_date is distinct from h.on_sale_date and i.release_date <> l.on_sale_date) is true as own_release
from public.order_rule_preview() p
join public.item_listings l on l.distributor = p.to_distributor and l.stock_code = p.to_code
join public.items i on i.id = l.item_id
left join public.item_listings h on h.item_id = i.id and h.distributor = i.distributor and h.stock_code = i.sku
cross join lateral (select h.id is not null and i.status in ('pre_order', 'coming_soon', 'new_this_wednesday') as upcoming) u
left join public.distributors df on df.key = p.from_distributor
left join public.distributors dt on dt.key = p.to_distributor
order by p.title, i.id`;

/**
 * Has the shop re-read the catalog's listings since the release? Among titles with a catalog_id whose (home_distributor,
 * home_sku) is a listing on that same title: how many there are, and how many of those listings are still not marked as
 * the catalog's. Switching on before they are marked can overwrite cutoffs typed by hand.
 */
export const READY_SQL = `select count(*) as total, count(*) filter (where not l.from_catalog) as unmarked
from public.items i
join public.item_listings l on l.item_id = i.id and l.distributor = i.home_distributor and l.stock_code = i.home_sku
where i.catalog_id is not null`;

/**
 * While the rule is on: the titles turning it off would put back on a listing whose cutoff has passed, though their present
 * cutoff is later or they have none. Only titles not out yet take the cutoff back. The same titles as in set_order_rule: not
 * on order, and the home pair is free (of two that remember one pair, the first takes it).
 */
export const LATE_SQL = `with b as (
  select i.*, row_number() over (partition by i.home_distributor, i.home_sku order by i.catalog_id is null, i.id) as nth
  from public.items i
  where (select enabled from public.distributor_rule where id = 1)
    and i.home_distributor is not null and i.distributor is distinct from i.home_distributor
    and not exists (select 1 from public.items o where o.distributor = i.home_distributor and o.sku = i.home_sku and o.id <> i.id)
    and not public._title_locked(i.id)
)
select b.id, b.title || coalesce(' #' || nullif(b.issue_number, ''), '') || coalesce(' · ' || nullif(b.variant, ''), '') as title,
       coalesce(d.name, b.home_distributor) as home_name, b.home_sku as home_code, l.foc_date::text as cutoff, b.hidden
from b
join public.item_listings l on l.item_id = b.id and l.distributor = b.home_distributor and l.stock_code = b.home_sku
left join public.distributors d on d.key = b.home_distributor
where b.nth = 1 and b.status in ('pre_order', 'coming_soon', 'new_this_wednesday')
  and l.foc_date <= public.reservations_close_through() and (b.foc_date is null or b.foc_date > l.foc_date)
order by 2, b.id`;

export const ENABLED_SQL = 'select enabled from public.distributor_rule where id = 1';
export const SET_ON_SQL = 'select public.set_order_rule(true)';
export const SET_OFF_SQL = 'select public.set_order_rule(false)';

/** One printable line: line breaks and control characters become spaces, and nothing can start with "::" (a workflow command in Actions logs). */
export const clean = (text) => String(text ?? '').replace(/[\u0000-\u001f\u007f-\u009f\u2028\u2029]+/g, ' ').trim().replace(/^(\s*)(::)/, '$1» $2');

const plural = (n, one, many) => `${n.toLocaleString('en-US')} ${n === 1 ? one : many}`;
const NOT_FINISHED = "This shop hasn't finished copying the catalog's distributor listings; try again after the next hourly update.";

/** Is the copy of the catalog's listings finished? { ok, text } */
async function copyState(sql, ref) {
  const [r] = await sql(ref, READY_SQL);
  const total = Number(r?.total ?? 0);
  const unmarked = Number(r?.unmarked ?? 0);
  const ok = total > 0 && unmarked / total <= UNFINISHED_OVER;
  return { ok, text: ok ? '' : `${NOT_FINISHED} (${total ? `${unmarked.toLocaleString('en-US')} of ${total.toLocaleString('en-US')} listings are not yet marked` : 'no titles to measure'})` };
}

/** What a move would replace on a title, in words: "cutoff and price". Empty when nothing. */
function ownValues(r) {
  const names = [r.own_cutoff && 'cutoff', r.own_price && 'price', r.own_release && 'release date'].filter(Boolean);
  return names.length > 1 ? `${names.slice(0, -1).join(', ')} and ${names.at(-1)}` : names.join('');
}

/** After off: the titles now back on a cutoff that has passed (LATE_SQL, read before the switch). */
function logLate(rows, log) {
  if (!rows.length) return;
  const hidden = rows.filter((r) => r.hidden).length;
  const one = rows.length === 1;
  for (const r of rows.filter((x) => !x.hidden)) log(`${r.title}: back to ${r.home_name} ${r.home_code}, cutoff ${r.cutoff}`);
  log(`${plural(rows.length, 'title', 'titles')} went back to a distributor that has closed orders for ${one ? 'it' : 'them'}${hidden ? ` (${hidden} ${hidden === 1 ? 'is' : 'are'} hidden and not named here)` : ''}. ${one ? 'Its' : 'Their'} cutoff has passed there: check ${one ? 'it' : 'them'} in Place Order.`);
}

/** The switch as the database holds it. */
async function readSwitch(sql, ref) {
  const [r] = await sql(ref, ENABLED_SQL);
  return r?.enabled;
}

/**
 * @param shop    a shop id from shops.json
 * @param action  preview | on | off
 * @param deps    { sql(ref, query) → rows, log(message), shops? (the parsed shops.json; read from disk when left out) }
 */
export async function orderRule({ shop, action }, { sql, log: rawLog, shops }) {
  const log = (m) => rawLog(clean(m));
  if (!ACTIONS.includes(action)) throw new Error(clean(`Unknown action “${action}”: use ${ACTIONS.join(', ')}.`));
  const list = (shops ?? JSON.parse(fs.readFileSync(path.join(ROOT, 'shops.json'), 'utf8'))).shops;
  const entry = list.find((s) => s.id === shop);
  if (!entry) throw new Error(clean(`Unknown shop “${shop}”.`));
  if (entry.catalog) throw new Error('The master catalog never uses the distributor rule.');
  const ref = entry.projectRef;

  if (action === 'preview') {
    const rows = await sql(ref, PREVIEW_SQL);
    const moving = rows.filter((r) => !r.locked);
    const stay = rows.length - moving.length;
    const hidden = moving.filter((r) => r.hidden).length;
    const leftover = moving.filter((r) => r.leftover).length;
    const own = moving.filter(ownValues);
    const ownHidden = own.filter((r) => r.hidden).length;
    const leftoverHidden = moving.filter((r) => r.leftover && r.hidden).length;
    for (const r of moving.filter((x) => !x.hidden)) {
      const from = [r.from_name ?? 'no distributor', r.from_code].filter(Boolean).join(' ');
      log(`${r.title}: ${from} → ${r.to_name} ${r.to_code}${r.leftover ? ' (check this code: no distributor\'s file lists it)' : ''}${ownValues(r) ? ` (its own ${ownValues(r)} will be replaced)` : ''}`);
    }
    log(`${plural(moving.length, 'title would move', 'titles would move')}.${stay ? ` ${stay} more ${stay === 1 ? 'is' : 'are'} already ordered and would stay.` : ''}`);
    if (hidden) log(`${hidden} of these ${hidden === 1 ? 'is' : 'are'} hidden from customers and not named here.`);
    if (leftover) log(`${leftover} of these ${leftover === 1 ? 'has a code that no distributor\'s file lists' : 'have a code that no distributor\'s file lists'}${leftoverHidden ? ` (${leftoverHidden} ${leftoverHidden === 1 ? 'is' : 'are'} hidden)` : ''}: check ${leftover === 1 ? 'it' : 'them'} before switching on.`);
    if (own.length) log(`${own.length} of these ${own.length === 1 ? 'has a cutoff, price or release date that differs from its' : 'have a cutoff, price or release date that differs from their'} distributor's${ownHidden ? ` (${ownHidden} ${ownHidden === 1 ? 'is' : 'are'} hidden)` : ''}: the move replaces it, and switching off doesn't bring it back.`);
    const copy = await copyState(sql, ref);
    if (!copy.ok) log(copy.text);
    return;
  }

  if (action === 'on') {
    const copy = await copyState(sql, ref);
    if (!copy.ok) throw new Error(copy.text);
  }
  const late = action === 'off' ? await sql(ref, LATE_SQL) : []; // afterwards it can't be told from the titles
  let r;
  try {
    [r] = await sql(ref, action === 'on' ? SET_ON_SQL : SET_OFF_SQL);
  } catch (err) {
    // The answer can be lost after the database committed (a gateway timeout), so look at the switch before reporting.
    let held = null;
    try { held = await readSwitch(sql, ref); } catch { /* reported below */ }
    if (held !== null && !held) logLate(late, log);
    const why = err.status ? `HTTP ${err.status}` : err.message;
    const now = held === undefined ? 'has no row' : held ? 'is on' : 'is off';
    throw new Error(clean(held === null
      ? `The request failed (${why}) while turning the rule ${action} for ${shop}, and the switch could not be read afterwards: the change may or may not have gone through. Run preview, or the same action again, to find out.`
      : `The request failed (${why}) while turning the rule ${action} for ${shop}. The switch ${now} now.`));
  }
  const moved = Number(Object.values(r ?? {})[0] ?? 0);
  const enabled = await readSwitch(sql, ref);
  if (enabled !== (action === 'on')) throw new Error(clean(`The distributor rule isn't ${action} for ${shop} after asking for it: its switch holds ${enabled === undefined ? 'no row' : enabled ? 'on' : 'off'}.`));
  log(`The distributor rule is ${action} for ${shop}. ${plural(moved, 'title moved', 'titles moved')}.`);
  logLate(late, log);
}

// --- Real dependencies -------------------------------------------------------------------------------------------

/** Runs SQL on a project through the Management API. A failure is reported by its status only: the body can hold row data. */
export function realSql(token, fetchImpl = fetch) {
  return async (ref, query) => {
    const res = await fetchImpl(`${API}/projects/${ref}/database/query`, {
      method: 'POST',
      headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ query }),
    });
    if (!res.ok) throw Object.assign(new Error(`The request failed (HTTP ${res.status}).`), { status: res.status });
    const rows = await res.json().catch(() => null);
    if (!Array.isArray(rows)) throw new Error('The database sent an answer that could not be read.');
    return rows;
  };
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  try {
    const [shop, action, ...rest] = process.argv.slice(2);
    if (shop === '--sql') { // for supabase/tests/order_rule.test.sql: one of the queries, as text
      const q = { preview: PREVIEW_SQL, ready: READY_SQL, enabled: ENABLED_SQL, late: LATE_SQL }[action];
      if (!q) throw new Error('--sql preview|ready|enabled|late');
      process.stdout.write(q);
      process.exit(0);
    }
    if (!shop || !action || rest.length) throw new Error('Usage: node tools/order-rule.mjs <shop-id> preview|on|off');
    const token = process.env.SUPABASE_ACCESS_TOKEN;
    if (!token) throw new Error('Set SUPABASE_ACCESS_TOKEN');
    await orderRule({ shop, action }, { sql: realSql(token), log: (m) => console.log(m) });
  } catch (err) {
    console.error(`✗ ${clean(err.message)}`);
    process.exit(1);
  }
}
