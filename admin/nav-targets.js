// The screens and tabs the header search can find, and the matching. Imports only js/dates.js, so Node can test it.
// A tab is its screen's tab button, picked by the attribute the screen gives it. Tabs a shop may not have (Can't Order,
// Approvals, the per-location dashboard tabs) are left out.

import { focLabel } from '../js/dates.js';

const tabs = (screen, attr, list, only) => list.map(([label, value]) => ({ screen, label, selector: `[data-${attr}="${value}"]`, ...(only && { only }) }));

export const TABS = [
  ...tabs('reservations', 'view', [['Reservations', 'orders'], ['Store Order', 'storeorder'], ['Place Order', 'toorder'], ['Received', 'ready'], ['Re-order', 'reorder']]),
  ...tabs('titles', 'weektab', [['All Titles', 'all'], ['Out This Week', 'release'], ['FOC This Week', 'foc']]),
  ...tabs('customers', 'show', [['All Customers', ''], ['New This Week', 'new_week'], ['Needs Attention', 'to_fix'], ['Unclaimed', 'unclaimed']]),
  ...tabs('analytics', 'tab', [['Sales', 'sales'], ['Customers', 'customers'], ['Searches', 'searches']]),
  ...tabs('dashboard', 'tab', [['Today', 'today'], ['Trends', 'trends'], ['System', 'system']]),
  ...tabs('series', 'tab', [['All Series', 'list'], ['Add Active Series', 'add'], ['Creatives', 'artists']]),
  ...tabs('emails', 'tab', [['Email Settings', 'settings'], ['Send', 'send'], ['Email Log', 'log']]),
  ...tabs('notifications', 'tab', [['Send', 'send'], ['Sent', 'sent']]),
  ...tabs('pages', 'tab', [['All Pages', 'pages'], ['Menu Order', 'order']]),
  ...tabs('import', 'tab', [['Import Files', 'files'], ['Pull Lists', 'pulls'], ['Always Skip', 'skip'], ['Recent Runs', 'runs']]),
  ...tabs('import', 'tab', [['Left Out', 'left']], 'catalog'),
  ...tabs('settings', 'tab', [['Shop', 'shop'], ['Logo, Colors & Fonts', 'look'], ['Online', 'online'], ['Pre-Orders & Stock', 'stock'], ['Distributors', 'distributors'], ['Pickups & Accounts', 'trust']]),
  ...tabs('backup', 'tab', [['Backups', 'backups'], ['Restore', 'restore'], ['Customers', 'customers'], ['Log', 'log']]),
  // My Account is in the header's account menu for everyone, whether or not Staff is in their menu.
  ...tabs('staff', 'tab', [['My Account', 'me']], 'anyone'),
  ...tabs('staff', 'tab', [['Staff List', 'access'], ['Add a Staff Member', 'add'], ['Change Log', 'log']], 'owner'),
];

/** Everything that can be found: the menu's screens ([{ screen, label }]) first, then the tabs this person has. */
export function targetsFor(screens, { isOwner = false, isCatalog = false, today = new Date().toLocaleDateString('en-CA') } = {}) {
  const named = (t) => (t.selector === '[data-weektab="foc"]' ? focLabel(today) : t.label); // that tab's name changes on Wednesdays
  const menu = new Map(screens.map((s) => [s.screen, s.label]));
  const allowed = (t) => t.only === 'anyone' || (menu.has(t.screen) && (t.only !== 'owner' || isOwner) && (t.only !== 'catalog' || isCatalog));
  return [
    ...screens.map((s) => ({ screen: s.screen, label: s.label, tab: null, selector: null })),
    ...TABS.filter(allowed).map((t) => ({ screen: t.screen, label: menu.get(t.screen) ?? 'Staff', tab: named(t), selector: t.selector })),
  ];
}

// "Re-order" is found by re, order and reorder; apostrophes don't count.
const words = (s) => {
  const plain = s.toLowerCase().replace(/['’]/g, '');
  return [...plain.split(/[^\p{L}\p{N}]+/u), ...plain.split(/\s+/).map((w) => w.replace(/-/g, ''))].filter(Boolean);
};

/** The targets whose name (a tab's own, else the screen's) has a word starting with every word typed. From two characters. */
export function matchTargets(q, targets, limit = 6) {
  const typed = q.trim().toLowerCase().replace(/['’]/g, '').split(/\s+/).map((w) => w.replace(/-/g, '')).filter(Boolean);
  if (q.trim().length < 2 || !typed.length) return [];
  return targets.filter((t) => {
    const named = words(t.tab ?? t.label);
    return typed.every((w) => named.some((n) => n.startsWith(w)));
  }).slice(0, limit);
}
