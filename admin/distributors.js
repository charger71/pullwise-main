// The distributors as this shop has them: names, order, and which ones it orders from. Read from the database (the
// catalog's list and the shop's own choices), so no screen keeps a list of its own. No DOM, so it loads in Node too.

import { must } from '../js/util.js';

const text = (a, b) => (a < b ? -1 : a > b ? 1 : 0);
/** Lowest number first, none last. */
const number = (a, b) => (a ?? Infinity) - (b ?? Infinity) || 0;

/**
 * @typedef {{ key: string, name: string, status: 'active'|'coming_soon'|'closed', mode: 'order'|'ask_in_store'|'hide',
 *   rank: number|null, used: boolean }} Dist  mode and rank are the shop's choice, else the default. used: the shop can
 *   order from them.
 */

/**
 * Every distributor, in the order the screens list them. Rule on: the shop's order of preference. Rule off: Lunar, PRH, then by
 * name, and the shop's choices don't count. Other (titles from anywhere else) is always last and used.
 * @param {object[]} rows  distributors: key, name, status, default_rank
 * @param {object[]} overrides  shop_distributors: distributor, mode, rank (null: the default)
 * @param {boolean} enabled  the shop's rule switch
 * @returns {Dist[]}
 */
export function arrangeDistributors(rows, overrides, enabled) {
  const own = new Map(overrides.map((o) => [o.distributor, o]));
  const first = (r) => ['lunar', 'prh', r.key].indexOf(r.key);
  const inOrder = enabled
    ? (a, b) => number(own.get(a.key)?.rank ?? a.default_rank, own.get(b.key)?.rank ?? b.default_rank) || number(a.default_rank, b.default_rank) || text(a.key, b.key)
    : (a, b) => first(a) - first(b) || a.name.localeCompare(b.name);
  return [...rows]
    .sort((a, b) => (a.key === 'other') - (b.key === 'other') || inOrder(a, b))
    .map((r) => {
      const other = r.key === 'other';
      const open = r.status === 'active';
      const mode = other ? 'order' : own.get(r.key)?.mode ?? (open ? 'order' : 'ask_in_store');
      return { key: r.key, name: r.name, status: r.status, mode, rank: own.get(r.key)?.rank ?? r.default_rank ?? null, used: other || (open && (!enabled || mode === 'order')) };
    });
}

/** Read them. Throws when any of it can't be read: a guess could send an order to the wrong distributor. */
export async function loadDistributors(sb) {
  const [rows, overrides, rule] = await Promise.all([
    must(sb.from('distributors').select('key,name,status,default_rank')),
    must(sb.from('shop_distributors').select('distributor,mode,rank')),
    must(sb.from('distributor_rule').select('enabled').eq('id', 1).maybeSingle()),
  ]);
  const enabled = rule?.enabled === true;
  return { enabled, list: arrangeDistributors(rows, overrides, enabled) };
}

/** A distributor's name; a title without one is unassigned. */
export const distributorName = (dists, key) => dists.find((d) => d.key === key)?.name ?? 'Unassigned';

/**
 * Store Order's distributors and the one it opens on. One the shop doesn't use stays while a title from them is still being
 * ordered (sent before they were turned off), as the store's copies are only entered there: after the used ones, before Other.
 * @param {Dist[]} list
 * @param {Map<string, object[]>} cutoffs  for each one not used, its staff_order_cutoffs rows
 * @param {{ today: string, remembered?: string }} opts  remembered: the last one picked, kept while it is offered
 * @returns {{ dists: Dist[], pick: string|undefined }}
 */
export function storeOrderChoices(list, cutoffs, { today, remembered }) {
  const ordering = (d) => (cutoffs.get(d.key) ?? []).some((c) => c.foc_date && c.foc_date >= today && c.all_titles > 0);
  const used = list.filter((d) => d.used);
  const dists = [...used.filter((d) => d.key !== 'other'), ...list.filter((d) => !d.used && ordering(d)), ...used.filter((d) => d.key === 'other')];
  return { dists, pick: dists.some((d) => d.key === remembered) ? remembered : used[0]?.key };
}

// ---------------------------------------------------------------------------------------------------------------------
// Title Info → Distributors: why orders go where they go
// ---------------------------------------------------------------------------------------------------------------------

/**
 * A listing's reason in words, from staff_title_listings(). Nothing while the rule is off, where the database gives no reason,
 * and for a reason this doesn't know.
 * @param {{ distributor: string, name: string|null, reason: string|null }} row
 * @param {{ publisher?: string|null, trades?: boolean, first?: string }} opts  first: for next, the distributor orders go to.
 *   Without it, next says nothing.
 * @returns {string}
 */
export function orderReason(row, { publisher, trades = false, first } = {}) {
  const WORDS = {
    publisher: () => `${publisher ? `${publisher} ${trades ? 'trades' : 'issues'}` : 'Publisher’s choice'} → ${row.name || row.distributor}`,
    ranked: () => 'First in your order',
    only: () => 'The only one you use that lists it',
    on_order: () => 'Copies are on order',
    stays: () => 'Stays here: the other distributor’s cutoff has passed, or another title has its code',
    next: () => (first ? `Next if ${first} stops listing it` : ''),
    off: () => 'You don’t order from them',
    unlisted: () => 'No longer lists it',
  };
  return Object.hasOwn(WORDS, row.reason ?? '') ? WORDS[row.reason]() : '';
}

// ---------------------------------------------------------------------------------------------------------------------
// Shop Settings → Distributors: what the settings are called
// ---------------------------------------------------------------------------------------------------------------------

/** What the shop does with a distributor's titles. */
export const MODE_LABELS = { order: 'We order from them', ask_in_store: 'Show, ask in store', hide: 'Don’t show' };

/**
 * The menu of one distributor in distributor_settings(): [value, label] pairs, '' for the default. A closed one can't be
 * ordered from, so that is only offered when it is what's saved.
 */
export function modeOptions({ status, set_mode }) {
  const open = status === 'active';
  return [
    ['', `Default: ${MODE_LABELS[open ? 'order' : 'ask_in_store']}`],
    ...Object.entries(MODE_LABELS).filter(([mode]) => mode !== 'order' || open || set_mode === 'order').map(([mode, label]) => [mode, mode === 'order' && !open ? `${label} (closed)` : label]),
  ];
}

/**
 * The menu of a publisher's issues or trades: [value, label] pairs, default first, then the order of preference and each
 * distributor the shop orders from. A saved one it no longer orders from stays, marked, so the menu shows what is saved.
 * @param {{ choice: string, default: string, set: boolean }} now  as in distributor_settings()
 * @param {{ key: string, name: string, mode: string }[]} dists
 */
export function publisherOptions(now, dists) {
  const used = dists.filter((d) => d.mode === 'order');
  const label = (key) => {
    if (key === 'ranked') return 'First in my list above';
    if (key === 'issues') return 'Same as issues';
    return `${dists.find((d) => d.key === key)?.name ?? key}${used.some((d) => d.key === key) ? '' : ' (not used)'}`;
  };
  const keys = ['ranked', ...used.map((d) => d.key)];
  if (now.set && !keys.includes(now.choice)) keys.push(now.choice);
  return [['default', `Default: ${label(now.default)}`], ...keys.map((key) => [key, label(key)])];
}

const DEFAULT = 'default:';
/**
 * A row of the settings' history (staff_audit, table distributor_settings) in words, one line per change. A value that wasn't
 * set is logged as default: and what the default was then. Anything unknown is shown as it is.
 * @param {{ summary: object[] }} row
 * @param {{ key: string, name: string }[]} [dists]  for the names; a key that isn't in it is shown as it is
 * @returns {string[]}
 */
export function changeText(row, dists = []) {
  const name = (key) => dists.find((d) => d.key === key)?.name ?? key;
  const WORDS = {
    mode: (v) => (Object.hasOwn(MODE_LABELS, v) ? MODE_LABELS[v] : v),
    rank: (v) => v.split(',').filter(Boolean).map(name).join(', ') || 'None',
    issues: (v) => ({ ranked: 'First in the list', issues: 'Same as issues' })[v] ?? name(v),
  };
  WORDS.trades = WORDS.issues;
  const say = (what, value) => {
    if (value == null) return 'Not set';
    const text = String(value);
    const isDefault = text.startsWith(DEFAULT);
    const bare = isDefault ? text.slice(DEFAULT.length) : text;
    return `${Object.hasOwn(WORDS, what) ? WORDS[what](bare) : bare}${isDefault ? ' (default)' : ''}`;
  };
  const lines = (Array.isArray(row.summary) ? row.summary : []).flatMap((x) => {
    const who = x?.label || x?.key || 'Settings';
    const changes = Object.entries(x?.changed ?? {});
    if (!changes.length) return [who === 'Settings' ? 'Settings changed' : `${who}: changed`];
    return changes.map(([what, v]) => `${who}${what === 'mode' || what === 'rank' ? '' : ` ${what.replace(/_/g, ' ')}`}: ${say(what, v?.from)} → ${say(what, v?.to)}`);
  });
  return lines.length ? lines : ['Settings changed'];
}

/**
 * What turning a distributor off does, as [label, text] lines, from distributor_off_preview().
 * @param {object} preview
 * @param {string} name
 * @param {{ alreadyOff?: boolean }} [opts]  the shop doesn't order from them now: nothing stops, so it isn't "no longer"
 * @returns {[string, string][]}
 */
export function offSummary(preview, name, { alreadyOff = false } = {}) {
  const n = (v) => Number(v).toLocaleString('en-US');
  const count = (v, one, many) => `${n(v)} ${v === 1 ? one : many}`;
  return [
    [`${name} titles`, n(preview.titles)],
    ...preview.also.map((a) => [`Also at ${a.name}`, `${count(a.titles, 'stays', 'stay')} orderable through ${a.name}`]),
    [`${name} only`, `${n(preview.only)} ${alreadyOff ? 'can’t' : 'can no longer'} be added or followed`],
    ...(preview.copies ? [['Already reserved', `${count(preview.customers, 'customer', 'customers')}, ${count(preview.copies, 'copy', 'copies')} on ${name}-only titles`]] : []),
    ...(preview.store_copies ? [['Store copies', `${n(preview.store_copies)} already entered won’t be ordered`]] : []),
  ];
}

/**
 * The warning before the shop stops ordering from `d`, the last distributor it orders from. It names `d` first, then every other
 * distributor the shop could order from (active ones), not those closed or not open yet.
 * @param {{ key: string, name: string }} d
 * @param {{ key: string, name: string, status: string }[]} dists
 */
export function lastOneText(d, dists) {
  const names = [d, ...dists.filter((x) => x.key !== d.key && x.status === 'active')].map((x) => x.name);
  const any = names.length > 1 ? `${names.slice(0, -1).join(', ')} or ${names.at(-1)}` : names[0];
  return `You won’t be ordering from any distributor. Customers can’t reserve any ${any} title online.`;
}

/** What the Distributors tab says after a save that moved this many titles. */
export const savedText = (moved) => (moved ? `Saved. ${moved.toLocaleString('en-US')} ${moved === 1 ? 'title' : 'titles'} moved to another distributor.` : 'Saved.');

/**
 * Did the database itself turn a save down (a Postgres or PostgREST code), so nothing was saved? Otherwise no answer came
 * back, or a server in between gave up waiting (a timeout, a lost connection), and the save may have gone through.
 */
export const refusedSave = (err) => /^(?!08)(?=.*\d)([0-9A-Z]{5}|PGRST\d+)$/.test(err?.code ?? '');

/**
 * What to do when a menu that saves at once changes. Arrow keys and typing change a closed menu one option at a time, so only
 * a pick (a pointer, or the open menu) is saved straight away; anything else waits until the person is done.
 * @param {{ value: string, saved: string, picked: boolean }} menu
 * @returns {'save'|'hold'|'drop'}  drop: it is back on what is saved
 */
export const menuChange = ({ value, saved, picked }) => (value === saved ? 'drop' : picked ? 'save' : 'hold');

/** What a key does to a change that waits: Enter saves it, Escape puts it back. Keys in an open menu are the menu's own. */
export const menuKey = (key, { held, open }) => (held && !open && { Enter: 'save', Escape: 'drop' }[key]) || null;

// ---------------------------------------------------------------------------------------------------------------------
// Ordering → Can't Order, and Re-order's titles the shop can't order: copies got another way
// ---------------------------------------------------------------------------------------------------------------------

const copiesOf = (n, one = 'copy', many = 'copies') => `${n} ${n === 1 ? one : many}`;
const ANOTHER_WAY = 'Do this once you’ve ordered them another way.';

/** Asked before Can't Order marks a title's copies ordered. name: the title as itemName() writes it. */
export const cantOrderQuestion = (copies, name) => `Mark ${copiesOf(copies)} of ${name} as ordered? ${ANOTHER_WAY}`;

/** Asked before Re-order marks the shelf copies of a title the shop can't order. */
export const shelfOrderQuestion = (shelf, name) => `Mark ${copiesOf(shelf, 'shelf copy', 'shelf copies')} of ${name} as ordered? ${ANOTHER_WAY}`;

/** What Re-order says after marking the shelf copies staff confirmed (asked) ordered, of which `marked` still were open. */
export const shelfMarkedText = (asked, marked, name) =>
  marked === asked ? `${name}: ${copiesOf(marked, 'shelf copy', 'shelf copies')} marked ordered.`
  : `${name}: ${marked} of ${copiesOf(asked, 'shelf copy', 'shelf copies')} marked ordered. ${marked ? 'The others' : 'They'} changed meanwhile and were left alone.`;

/**
 * What Can't Order says after Mark Ordered, in copies, from the title's lines as they are now: an open one was held back (its
 * customer is paused or waiting for approval, so staff_set_line_status left it), any other but ordered changed meanwhile.
 * @param {{ quantity: number, status: string }[]} lines
 */
export function markedText(lines) {
  const sum = (keep) => lines.filter(keep).reduce((n, l) => n + l.quantity, 0);
  const marked = sum((l) => l.status === 'ordered');
  const held = sum((l) => l.status === 'open');
  const changed = sum((l) => l.status !== 'ordered' && l.status !== 'open');
  if (!held && !changed) return lines.length ? `${copiesOf(marked)} marked ordered.` : '0 marked. They changed meanwhile and were left alone.';
  return [
    `${marked} marked.`,
    held && `${held} ${held === 1 ? 'is' : 'are'} on hold: the customer is paused or waiting for approval.`,
    changed && `${changed} changed meanwhile and ${changed === 1 ? 'was' : 'were'} left alone.`,
  ].filter(Boolean).join(' ');
}

/**
 * Place Order's note about copies held back (a paused customer, an account waiting for approval): the copies and customers
 * (their orders), leaving out the lines Can't Order lists, so no copy is counted in both.
 * @param {{ id: number, quantity: number, order_id: number }[]} lines
 * @param {Set<number>} cantOrder  staff_cant_order()'s line_ids
 */
export function heldCount(lines, cantOrder) {
  const kept = lines.filter((l) => !cantOrder.has(l.id));
  return { copies: kept.reduce((n, l) => n + l.quantity, 0), customers: new Set(kept.map((l) => l.order_id)).size };
}
