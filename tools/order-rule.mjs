#!/usr/bin/env node
// A shop's distributor rule: see what turning it on would move, turn it on, turn it off (the "Distributor rule" button:
// .github/workflows/order-rule.yml). Run on your computer, from the repo:
//
//   SUPABASE_ACCESS_TOKEN=… node tools/order-rule.mjs <shop-id> preview|on|off
//
//   preview  prints one line per title that would move, then how many would move and how many are already ordered and
//            would stay. It writes nothing. It never names a title hidden from customers or one that is already ordered.
//   on       turns the rule on and moves the titles (public.set_order_rule(true)); says how many moved. It refuses until
//            the shop has finished copying the catalog's distributor listings (see READY_SQL).
//   off      turns it off and puts the titles back (public.set_order_rule(false)); says how many moved.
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
// a test database (`node tools/order-rule.mjs --sql preview|ready|enabled` prints one).

/**
 * What turning the rule on would move, one row per title (locked ones too, flagged). A title is found by the listing it
 * would move to: a listing belongs to one title. leftover: the title is the shop's own (no catalog_id) and the listing
 * it would go to was never seen in a distributor's file and has no name: a code staff corrected before the title editor
 * stopped leaving the old listing behind.
 */
export const PREVIEW_SQL = `select i.id, p.title, p.from_distributor, p.from_code, p.to_distributor, p.to_code,
       coalesce(df.name, p.from_distributor) as from_name, coalesce(dt.name, p.to_distributor) as to_name,
       p.locked, i.hidden,
       (i.catalog_id is null and l.from_catalog = false and l.last_seen_on is null and l.full_title is null) as leftover
from public.order_rule_preview() p
join public.item_listings l on l.distributor = p.to_distributor and l.stock_code = p.to_code
join public.items i on i.id = l.item_id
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
    const leftoverHidden = moving.filter((r) => r.leftover && r.hidden).length;
    for (const r of moving.filter((x) => !x.hidden)) {
      log(`${r.title}: ${r.from_name} ${r.from_code} → ${r.to_name} ${r.to_code}${r.leftover ? ' (check this code: no distributor\'s file lists it)' : ''}`);
    }
    log(`${plural(moving.length, 'title would move', 'titles would move')}.${stay ? ` ${stay} more ${stay === 1 ? 'is' : 'are'} already ordered and would stay.` : ''}`);
    if (hidden) log(`${hidden} of these ${hidden === 1 ? 'is' : 'are'} hidden from customers and not named here.`);
    if (leftover) log(`${leftover} of these ${leftover === 1 ? 'has a code that no distributor\'s file lists' : 'have a code that no distributor\'s file lists'}${leftoverHidden ? ` (${leftoverHidden} ${leftoverHidden === 1 ? 'is' : 'are'} hidden)` : ''}: check ${leftover === 1 ? 'it' : 'them'} before switching on.`);
    const copy = await copyState(sql, ref);
    if (!copy.ok) log(copy.text);
    return;
  }

  if (action === 'on') {
    const copy = await copyState(sql, ref);
    if (!copy.ok) throw new Error(copy.text);
  }
  let r;
  try {
    [r] = await sql(ref, action === 'on' ? SET_ON_SQL : SET_OFF_SQL);
  } catch (err) {
    // The answer can be lost after the database committed (a gateway timeout), so look at the switch before reporting.
    let held = null;
    try { held = await readSwitch(sql, ref); } catch { /* reported below */ }
    const now = held === undefined ? 'has no row' : held ? 'is on' : 'is off';
    throw new Error(clean(held === null
      ? `The request failed (${err.message}) while turning the rule ${action} for ${shop}, and the switch could not be read afterwards: the change may or may not have gone through. Run preview, or the same action again, to find out.`
      : `The request failed (${err.message}) while turning the rule ${action} for ${shop}. The switch ${now} now.`));
  }
  const moved = Number(Object.values(r ?? {})[0] ?? 0);
  const enabled = await readSwitch(sql, ref);
  if (enabled !== (action === 'on')) throw new Error(clean(`The distributor rule isn't ${action} for ${shop} after asking for it: its switch holds ${enabled === undefined ? 'no row' : enabled ? 'on' : 'off'}.`));
  log(`The distributor rule is ${action} for ${shop}. ${plural(moved, 'title moved', 'titles moved')}.`);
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
    if (!res.ok) throw new Error(`The database refused the request (HTTP ${res.status}).`);
    const rows = await res.json().catch(() => null);
    if (!Array.isArray(rows)) throw new Error('The database sent an answer that could not be read.');
    return rows;
  };
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  try {
    const [shop, action, ...rest] = process.argv.slice(2);
    if (shop === '--sql') { // for supabase/tests/order_rule.test.sql: one of the queries, as text
      const q = { preview: PREVIEW_SQL, ready: READY_SQL, enabled: ENABLED_SQL }[action];
      if (!q) throw new Error('--sql preview|ready|enabled');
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
