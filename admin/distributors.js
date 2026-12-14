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
