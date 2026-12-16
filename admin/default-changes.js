// What a change to the catalog's distributor defaults is, as plain data (no DOM). A JS twin of the catalog's
// _defaults_changes(base, target) in supabase/migrations/20270516000000_catalog_defaults.sql: keep them in step.
//
// Defaults: { ranks: { prh: 1, lunar: 2 }, publishers: { 'dc:issues': 'lunar', 'dc:trades': null } }
// Changes, order first, then publishers by key, issues before trades:
//   { what: 'order', from: [keys], to: [keys] }                      the ranked distributors, first choice first
//   { what: 'issues' | 'trades', publisher, from, to }               a distributor or null (no default; a missing key is null)

import { distributorName } from './distributors.js';

const rankedKeys = (defaults) =>
  Object.entries(defaults?.ranks ?? {})
    .filter(([, rank]) => typeof rank === 'number')
    .sort(([ka, a], [kb, b]) => a - b || (ka < kb ? -1 : ka > kb ? 1 : 0))
    .map(([key]) => key);

export function defaultChanges(base, target) {
  const changes = [];
  const from = rankedKeys(base);
  const to = rankedKeys(target);
  if (JSON.stringify(from) !== JSON.stringify(to)) changes.push({ what: 'order', from, to });

  const was = base?.publishers ?? {};
  const now = target?.publishers ?? {};
  const rows = [...new Set([...Object.keys(was), ...Object.keys(now)])].map((key) => ({
    publisher: key.replace(/:[^:]*$/, ''),
    format: key.match(/:([^:]*)$/)?.[1] ?? '',
    from: was[key] ?? null,
    to: now[key] ?? null,
  }));
  const cmp = (a, b) => (a < b ? -1 : a > b ? 1 : 0);
  rows.sort((a, b) => cmp(a.publisher, b.publisher) || cmp(a.format, b.format));
  for (const r of rows) if (r.from !== r.to) changes.push({ what: r.format, publisher: r.publisher, from: r.from, to: r.to });
  return changes;
}

// A distributor's name for staff, or its key when the list doesn't have it (distributorName says "Unassigned").
const distName = (dists, key) => (dists ?? []).some((d) => d.key === key) ? distributorName(dists, key) : key;
const pubName = (publishers, key) => (publishers ?? []).find((p) => p.key === key)?.name ?? key;

/** The note a shop sees when a change reached it. publishers: [{ key, name }]; effective: the shop's effective choices. */
export function noteText(change, { dists, publishers, effective }) {
  if (change.what === 'order') {
    const names = (effective?.order ?? []).map((k) => distName(dists, k));
    if (names.length === 2) return `Pullwise changed the default order: ${names[0]} now comes before ${names[1]}.`;
    return `Pullwise changed the default order: yours is now ${names.join(', ')}.`;
  }
  const what = `${pubName(publishers, change.publisher)} ${change.what}`;
  if (change.to) {
    const to = distName(dists, change.to);
    return `Pullwise changed the default for ${what} to ${to}; your ${what} now go to ${to}.`;
  }
  return change.what === 'issues'
    ? `Pullwise removed the default for ${what}; your ${what} now go to the first distributor in your list that carries them.`
    : `Pullwise removed the default for ${what}; your ${what} now go where your ${pubName(publishers, change.publisher)} issues go.`;
}

const MINUTE = 60 * 1000;

/**
 * Where Check Reach stands for the draft: 'none' (never started), 'running' (started, no reach for this draft version
 * yet, under 10 minutes), 'failed' (10 minutes or more without one), 'ready', or 'old' (a reach an hour old or more).
 * draft: { version }; reach: { version, at, started_at, shops } | null; now: Date | ms.
 */
export function reachState({ draft, reach, now }) {
  if (!reach) return 'none';
  const t = (v) => (v == null ? null : new Date(v).getTime());
  const at = t(reach.at);
  const started = t(reach.started_at);
  const current = at != null && reach.version === draft?.version && !(started != null && started > at);
  if (current) return t(now) - at >= 60 * MINUTE ? 'old' : 'ready';
  if (started == null) return 'none';
  return t(now) - started >= 10 * MINUTE ? 'failed' : 'running';
}

/** One shop's line in the reach table. shop: { name, ok, rule_on, reached, titles, customers, copies }. */
export function reachRow(shop) {
  const row = { name: shop.name, rule: shop.rule_on ? 'On' : 'Off', follows: '', titles: '', customers: '', copies: '' };
  if (!shop.ok) return { ...row, follows: "Couldn't check" };
  if (!shop.rule_on) return { ...row, follows: 'Rule off: nothing moves now; follows the new default when switched on.' };
  return {
    ...row,
    follows: (shop.reached ?? []).length ? 'Yes' : 'No',
    titles: shop.titles ?? 0,
    customers: shop.customers ?? 0,
    copies: shop.copies ?? 0,
  };
}

/** The shops whose reach couldn't be worked out: Apply asks first when there are any. */
export const uncheckedShops = (shops) => (shops ?? []).filter((s) => !s.ok).length;

/** The line under the reach table: what the change does in all shops together. */
export function reachTotal(shops) {
  const n = (v, one, many) => `${v.toLocaleString('en-US')} ${v === 1 ? one : many}`;
  const counted = shops.filter((s) => s.ok && s.rule_on);
  const sum = (key) => counted.reduce((total, s) => total + (s[key] ?? 0), 0);
  const follow = counted.filter((s) => s.reached?.length).length;
  const unchecked = uncheckedShops(shops);
  return [
    `Total: ${n(sum('titles'), 'title moves', 'titles move')}, ${n(sum('customers'), 'customer', 'customers')}, ${n(sum('copies'), 'copy', 'copies')}.`,
    `${follow} of ${n(shops.length, 'shop', 'shops')} ${follow === 1 ? 'follows' : 'follow'} this.`,
    unchecked && `${n(unchecked, 'shop', 'shops')} couldn't be checked.`,
  ].filter(Boolean).join(' ');
}

/**
 * The ranks to save for the active distributors, `keys` first choice first. They share out the places they have now, so a
 * closed distributor between them keeps its own and an edit elsewhere never looks like a new order. The database stores a
 * new order as the places 1 to n (_default_target()).
 */
export function activeRanks(keys, ranks) {
  const places = keys.map((key) => ranks[key]).sort((a, b) => a - b);
  const usable = places.every((p) => Number.isInteger(p) && p > 0) && new Set(places).size === keys.length;
  return Object.fromEntries(keys.map((key, i) => [key, usable ? places[i] : i + 1]));
}

/** The publishers part of the defaults with one publisher's choices changed: { issues: 'prh' }, null for no default. */
export const withPublisher = (publishers, key, choices) => ({
  ...publishers,
  ...Object.fromEntries(Object.entries(choices).map(([format, distributor]) => [`${key}:${format}`, distributor])),
});

/** One change as apply_default_draft() will write it to the history (staff_audit), so changeText() words both the same. */
export function changeAudit(change, publishers) {
  if (change.what === 'order') return { summary: [{ key: 'order', label: 'Order', changed: { rank: { from: change.from.join(','), to: change.to.join(',') } } }] };
  const none = change.what === 'issues' ? 'ranked' : 'issues';
  return { summary: [{ key: change.publisher, label: pubName(publishers, change.publisher), changed: { [change.what]: { from: change.from ?? none, to: change.to ?? none } } }] };
}
