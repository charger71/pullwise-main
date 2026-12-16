// The header's search box: finds customers (name, email, phone, #pickup code) and titles (the same matching as the Titles screen,
// plus SKU, UPC, ISBN and every distributor's code) from any screen. It is a combobox: results show in a list under the box as staff type, the
// arrow keys move through them and Enter opens one. A customer opens on Customers; a title opens its Title Info dialog
// over the screen staff are on. The last row of each group opens that screen's full list already searched.
// Screens and their tabs that match by name come first, under Go To (nav-targets.js).
// "/" anywhere outside a field jumps to the box.

import { $, esc, formatPhone, itemName, customerFilter, titleFilter, listingIds } from './lib.js';
import { targetsFor, matchTargets } from './nav-targets.js';
import { plainKey } from './shortcuts.js';
import { IS_CATALOG } from '../js/config.js';

const CUSTOMERS = 5;
const TITLES = 6;

let sb;
let isOwner = false;
let run = 0; // the latest search: a slower, earlier one must not draw over it
let options = []; // the rows staff can move through, in order: { el, open }
let active = -1;

const box = () => $('#admin-search');
const input = () => $('#admin-search-q');
const panel = () => $('#admin-search-results');

/** Show the search box once a staff member is signed in (hidden again by lockOut()). */
export function startHeaderSearch(ctx) {
  sb = ctx.sb;
  isOwner = ctx.isOwner === true;
  box().hidden = false;
}

function setOpen(open) {
  panel().hidden = !open;
  input().setAttribute('aria-expanded', String(open));
  if (!open) setActive(-1);
}

function setActive(i) {
  options.forEach((o, n) => o.el.setAttribute('aria-selected', String(n === i)));
  active = i;
  const el = options[i]?.el;
  if (el) {
    input().setAttribute('aria-activedescendant', el.id);
    el.scrollIntoView({ block: 'nearest' });
  } else input().removeAttribute('aria-activedescendant');
}

/** Hand the search to a list screen and open it there (Titles and Customers read these on mount). */
function openList(section, key, value) {
  try {
    sessionStorage.setItem(key, value);
  } catch {
    /* the screen just opens unsearched */
  }
  location.hash === `#${section}` ? window.dispatchEvent(new HashChangeEvent('hashchange')) : (location.hash = `#${section}`);
}

const openCustomer = (id) => (location.hash = `#customers/${id}`);

/** The customer number in "#1042", or in a pickup code's link typed by a handheld QR scanner (…/admin/#customers/1042/pickup). */
const pickupCode = (q) => q.match(/^#\s*(\d{1,9})$/)?.[1] ?? q.match(/#customers\/(\d{1,9})(?:\/pickup)?$/)?.[1] ?? null;

/** A pickup code opens the customer as a scan does: their Pull List, and what's Ready with a button to mark it picked up. */
function openPickup(id) {
  const hash = `#customers/${id}/pickup`;
  location.hash === hash ? window.dispatchEvent(new HashChangeEvent('hashchange')) : (location.hash = hash);
}

/** The screens in this person's menu (items hidden for them are left out). */
const menuScreens = () =>
  [...document.querySelectorAll('#admin-nav-list a[href^="#"]')]
    .filter((a) => !a.closest('li[hidden]'))
    .map((a) => ({ screen: a.hash.slice(1), label: a.querySelector('span:not(.admin-nav__badge)').textContent.trim() }));

let waiting; // a tab to choose once its screen has opened
/** Open a screen, then its tab. The tab is clicked only on the screen asked for, never on the one being left. */
function openTarget({ screen, selector }) {
  waiting?.abort();
  waiting = new AbortController();
  const { signal } = waiting;
  const hash = `#${screen}`;
  const tab = () => selector && $(`#section [role="tab"]${selector}`)?.click();
  if (location.hash === hash) return tab();
  // Staying after "You have unsaved changes" puts the old address back, so give up then.
  window.addEventListener('hashchange', () => location.hash !== hash && waiting.abort(), { signal });
  window.addEventListener('admin:screen', (e) => {
    waiting.abort();
    if (e.detail === screen && location.hash === hash) tab();
  }, { signal });
  location.hash = hash;
}

async function openTitle(id) {
  const { showTitleInfo } = await import('./sections/titles.js');
  showTitleInfo({ sb, isOwner }, id);
}

function render(q, targets, customers, titles) {
  const kept = active >= 0 && active < targets.length ? active : -1; // a highlighted screen stays highlighted when results arrive
  options = [];
  const row = (html, open) => {
    const id = `admin-search-opt-${options.length}`;
    options.push({ id, open });
    return `<li class="admin-search__option" role="option" id="${id}" aria-selected="false">${html}</li>`;
  };
  const group = (label, rows) => `<li class="admin-search__group" role="presentation"><span class="admin-search__label" aria-hidden="true">${label}</span><ul role="group" aria-label="${label}">${rows}</ul></li>`;
  const quoted = `“${esc(q)}”`;
  const code = pickupCode(q);
  const targetRows = targets.map((t) =>
    row(`<span class="admin-search__main">${esc([t.tab, t.label].filter(Boolean).join(' · '))}</span>`, () => openTarget(t)),
  ).join('');
  const customerRows = customers.map((c) =>
    row(`<span class="admin-search__main">${esc(c.name || c.email || 'No name')}</span><span class="admin-search__meta">${esc([code && `Pickup code #${c.id}`, c.email, c.phone && formatPhone(c.phone)].filter(Boolean).join(' · '))}</span>`, () => (code ? openPickup(c.id) : openCustomer(c.id))),
  ).join('') + (customers.length && !code ? row(`<span class="admin-search__more">All customers matching ${quoted}</span>`, () => openList('customers', 'admin-customers-q', q)) : '');
  const titleRows = titles.map((t) =>
    row(`${t.cover_url ? `<img class="thumb thumb--sm" src="${esc(t.cover_url)}" alt="" loading="lazy">` : '<span class="thumb thumb--sm admin-search__nocover" aria-hidden="true"></span>'}<span class="admin-search__text"><span class="admin-search__main">${esc(itemName(t))}</span><span class="admin-search__meta">${esc(t.publisher || '')}</span></span>`, () => openTitle(t.id)),
  ).join('') + (titles.length ? row(`<span class="admin-search__more">All titles matching ${quoted}</span>`, () => openList('titles', 'admin-titles-filter', JSON.stringify({ q }))) : '');
  const found = targets.length + customers.length + titles.length;
  panel().innerHTML = found
    ? (targetRows ? group('Go To', targetRows) : '') + (customerRows ? group('Customers', customerRows) : '') + (titleRows ? group('Titles', titleRows) : '')
    : `<li class="admin-search__empty" role="presentation">Nothing found for ${quoted}.</li>`;
  options.forEach((o) => (o.el = document.getElementById(o.id)));
  const count = (n, one) => `${n} ${n === 1 ? one : `${one}s`}`;
  $('#admin-search-status').textContent = found
    ? `${targets.length ? `${count(targets.length, 'screen')}, ` : ''}${count(customers.length, 'customer')} and ${count(titles.length, 'title')} found.`
    : 'Nothing found.';
  setActive(kept);
  setOpen(true);
}

async function search() {
  const q = input().value.trim();
  const mine = ++run;
  if (q.length < 2) {
    panel().innerHTML = '';
    options = [];
    $('#admin-search-status').textContent = '';
    return setOpen(false);
  }
  // Screens need no database, so they show at once.
  const targets = matchTargets(q, targetsFor(menuScreens(), { isOwner, isCatalog: IS_CATALOG }));
  if (targets.length) render(q, targets, [], []);
  else setActive(-1);
  // "#123" is a customer's pickup code (their number), as in the Customers search box; a scanned code's link works too.
  const code = pickupCode(q);
  const people = code ? '' : customerFilter(q, { words: true });
  // Customers don't wait for the code lookup; titles do (it adds the titles another distributor lists under the code).
  const titles = async () => {
    if (code) return { data: [] };
    const items = titleFilter(q, { codes: true, ids: await listingIds(sb, q) });
    return items ? sb.from('items').select('id,title,issue_number,variant,publisher,cover_url').or(items).order('release_date', { ascending: false, nullsFirst: false }).limit(TITLES) : { data: [] };
  };
  const [c, t] = await Promise.all([
    code ? sb.from('customer_list').select('id,name,email,phone').eq('id', Number(code)).limit(1)
    : people ? sb.from('customer_list').select('id,name,email,phone').or(people).order('name').limit(CUSTOMERS) : { data: [] },
    titles(),
  ]);
  if (mine !== run || input().value.trim() !== q) return;
  render(q, targets, c.data ?? [], t.data ?? []);
}

function choose(i) {
  const o = options[i];
  if (!o) return;
  clearTimeout(timer); // a search still pending or running must not reopen the list over what was chosen
  run++;
  setOpen(false);
  input().blur();
  o.open();
}

let timer;
export function setupHeaderSearch() {
  const q = input();
  // Phones have room for one word in the box, tablets for a short line (the label still names both).
  const narrow = window.matchMedia('(max-width: 599px)');
  const medium = window.matchMedia('(max-width: 899px)');
  const fitPlaceholder = () => (q.placeholder = narrow.matches ? 'Search' : medium.matches ? 'Search or #pickup code…' : 'Search customers, titles or #pickup code…');
  narrow.addEventListener('change', fitPlaceholder);
  medium.addEventListener('change', fitPlaceholder);
  fitPlaceholder();
  q.addEventListener('input', () => (clearTimeout(timer), (timer = setTimeout(search, 250))));
  q.addEventListener('focus', () => options.length && q.value.trim().length >= 2 && setOpen(true));
  q.addEventListener('keydown', (e) => {
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      if (!options.length) return;
      e.preventDefault();
      if (panel().hidden) setOpen(true);
      const step = e.key === 'ArrowDown' ? 1 : -1;
      setActive((active + step + options.length + (active < 0 && step < 0 ? 1 : 0)) % options.length);
    } else if (e.key === 'Enter') {
      e.preventDefault();
      // A pickup code opens straight away: a handheld scanner types the link and presses Enter before any results show.
      const code = active < 0 && pickupCode(q.value.trim());
      if (code) {
        clearTimeout(timer);
        run++;
        q.value = '';
        setOpen(false);
        q.blur();
        return openPickup(code);
      }
      if (active >= 0) choose(active);
      else if (options.length) choose(0);
    } else if (e.key === 'Escape') {
      if (!panel().hidden) {
        e.stopPropagation();
        setOpen(false);
      } else if (q.value) q.value = '';
    }
  });
  $('#admin-search').addEventListener('submit', (e) => e.preventDefault());
  // mousedown, not click: the box would lose focus (and close the list) before a click lands.
  panel().addEventListener('mousedown', (e) => {
    const li = e.target.closest('[role="option"]');
    if (!li) return;
    e.preventDefault();
    choose(options.findIndex((o) => o.el === li));
  });
  document.addEventListener('click', (e) => !e.target.closest('#admin-search') && setOpen(false));
  q.addEventListener('blur', () => setTimeout(() => !box().contains(document.activeElement) && setOpen(false), 0));
  document.addEventListener('keydown', (e) => {
    if (plainKey(e) !== '/' || box().hidden) return;
    e.preventDefault();
    q.focus();
    q.select();
  });
}
