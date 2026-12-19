// Staff admin: sign-in and section routing. Each section lives in
// sections/<name>.js and exports mount(el, ctx) (and optionally
// hasUnsavedChanges()). Writes go through Supabase row-level security, which
// only lets accounts listed in `staff` change anything.

import { parseAdminHash, adminHash } from './route.js';
import { decorateTabs, tabKeys } from './tab-icons.js';
import { DEMO, getSettings } from '../js/data.js';
import { LOCATIONS_ENABLED, APP_ENABLED, IS_CATALOG } from '../js/config.js';
import { $, $$, db, esc, openEmailDialog, friendlyError } from './lib.js';
import { sizedImage } from '../js/util.js';
import { setShopTimeZone, setShopCloseDay } from '../js/dates.js';
import { VERSION } from './version.js';
import { syncTheme } from './theme.js';
import { watchForUpdates } from './update-check.js';
import { startChatAlerts, stopChatAlerts, unreadChats } from './chat-alerts.js';
import { startSurveyAlerts, refreshSurveyAlerts, newSurveyResponses } from './survey-alerts.js';
import { startEventAlerts, refreshEventAlerts, newEventSignups } from './event-alerts.js';
import { listenForOpenRequests } from './staff-push.js';
import { mountChangeNotes } from './change-notes.js';
import { setupHeaderSearch, startHeaderSearch } from './search.js';
import { KEYS, plainKey, showShortcuts } from './shortcuts.js';

const SECTIONS = ['dashboard', 'analytics', 'titles', 'reservations', 'customers', 'chat', 'notifications', 'series', 'import', 'events', 'news', 'media', 'pages', 'faq', 'qr', 'emails', 'surveys', 'settings', 'locations', 'backup', 'staff', 'help'];
// Screens only owners open (the menu item is hidden and the address redirects to the Dashboard).
// Owner-only screens: the whole Utilities group except Staff, which every staff member opens for My Account (from the
// header's My account button, since staff don't see the Utilities group).
const OWNER_ONLY = ['import', 'settings', 'locations', 'backup'];
let isOwner = false;
let chatAvailable = true; // Shop Settings → Online → Live Chat: off removes the Chat screen
let current = null; // { name, module }
let sb;
let signedInAs = null; // the staff user id the screens were opened for
// Arrived from a "reset your password" email: Supabase signs them in from the link, then they choose a password.
// Read before the Supabase client clears the address.
const RECOVERY = new URLSearchParams(location.hash.slice(1)).get('type') === 'recovery';

// Any customer email link (data-email-to) opens the compose box instead of the mail app.
document.addEventListener('click', (e) => {
  const a = e.target.closest('[data-email-to]');
  if (!a || e.metaKey || e.ctrlKey || e.shiftKey) return;
  e.preventDefault();
  e.stopPropagation();
  openEmailDialog({ to: a.dataset.emailTo, name: a.dataset.emailName, customerId: a.dataset.emailCustomer });
}, true);

// A list row marked data-row-open opens its item from anywhere on the row: a click on the row (not on one of its own
// links, buttons or fields, and not while selecting text) clicks the row's [data-row-target], its View / Edit / Open.
document.addEventListener('click', (e) => {
  const row = e.target.closest('tr[data-row-open]');
  if (!row || e.defaultPrevented || e.target.closest('a, button, input, select, textarea, label, summary')) return;
  if (getSelection()?.toString()) return;
  row.querySelector('[data-row-target]')?.click();
});

window.addEventListener('beforeunload', (e) => {
  if (current?.module.hasUnsavedChanges?.()) e.preventDefault();
});

async function start() {
  if (DEMO) {
    $('#not-configured').hidden = false;
    return;
  }
  sb = await db();
  getSettings()
    .then((s) => {
      shopName = s.shop_name;
      setTitle();
      // Same tab icon as the public site: the favicon, else the logo.
      const icon = sizedImage(s.favicon_url || s.logo_url, 64, { format: 'origin', square: true });
      if (icon) {
        const link = document.head.querySelector('link[rel="icon"]') ?? Object.assign(document.createElement('link'), { rel: 'icon' });
        link.href = icon;
        document.head.append(link);
      }
    })
    .catch(() => {});

  $('#login-form').addEventListener('submit', async (e) => {
    e.preventDefault();
    const err = $('#login-error');
    err.textContent = '';
    const { error } = await sb.auth.signInWithPassword({ email: $('#login-email').value.trim(), password: $('#login-password').value });
    if (error) err.textContent = error.message === 'Invalid login credentials' ? 'That email and password don’t match a staff account.' : friendlyError(error);
    else showApp();
  });
  $('#forgot-password').addEventListener('click', async () => {
    const status = $('#forgot-status');
    const email = $('#login-email').value.trim();
    if (!email) {
      status.textContent = 'Type your email address above first.';
      return $('#login-email').focus();
    }
    status.textContent = 'Sending…';
    const { error } = await sb.auth.resetPasswordForEmail(email, { redirectTo: `${location.origin}/admin/` });
    // The same answer whether or not the address has an account, so this can't be used to find staff emails.
    status.textContent = error && error.status !== 400
      ? friendlyError(error)
      : `If ${email} has a staff account, we’ve emailed it a link to choose a new password. It can take a few minutes; check spam too.`;
  });
  $('#reset-form').addEventListener('submit', async (e) => {
    e.preventDefault();
    const err = $('#reset-error');
    const password = $('#reset-password').value;
    if (password.length < 10) return (err.textContent = 'A password needs at least 10 characters.');
    if (password !== $('#reset-password2').value) return (err.textContent = 'The two passwords don’t match.');
    err.textContent = '';
    const { error } = await sb.auth.updateUser({ password });
    if (error) return (err.textContent = friendlyError(error));
    history.replaceState(null, '', location.pathname);
    $('#reset-form').hidden = true;
    $('#login-form').hidden = false;
    showApp();
  });
  $('#sign-out').addEventListener('click', async () => {
    if (current?.module.hasUnsavedChanges?.() && !confirm('You have unsaved changes. Sign out anyway?')) return;
    await sb.auth.signOut();
    location.reload();
  });

  // The session can end or change while the admin is open (it expires, Sign out in another tab, or a customer
  // signs in on the shop site in the same browser). Writes would then run without staff rights, and an update
  // row-level security filters out changes nothing and reports no error, so check again and lock the screens.
  sb.auth.onAuthStateChange((event, session) => {
    if (!signedInAs || event === 'INITIAL_SESSION') return;
    if (event === 'SIGNED_OUT' || !session) return lockOut('You’ve been signed out. Sign in again to carry on; anything you haven’t saved is still on the screen.');
    // supabase-js warns against awaiting its own calls inside this callback.
    if (session.user.id !== signedInAs || event === 'USER_UPDATED' || event === 'TOKEN_REFRESHED') setTimeout(recheckStaff);
  });

  const { data } = await sb.auth.getSession();
  if (RECOVERY && data.session) {
    $('#login').hidden = false;
    $('#login-form').hidden = true;
    $('#reset-form').hidden = false;
    $('#reset-password').focus();
    return;
  }
  if (!data.session) return ($('#login').hidden = false);
  showShell();
  showApp();
}

/** With a saved session, the header, menu and a loading screen show at once, while showApp() checks the account. Nothing
 *  in them is private: owner-only items stay hidden until the check says otherwise, and a failed check hides it all again. */
function showShell() {
  if (!LOCATIONS_ENABLED) $('.admin-nav a[href="#locations"]')?.closest('li')?.setAttribute('hidden', '');
  if (!APP_ENABLED) $('.admin-nav a[href="#notifications"]')?.closest('li')?.setAttribute('hidden', '');
  markCurrent(parseAdminHash(location.hash, SECTIONS).name);
  $('#section').innerHTML = '<p class="admin-hint loading">Loading…</p>';
  $('#app').hidden = false;
  setTitle();
}

/** Is the signed-in account still the staff member the screens were opened for? Locks the screens if not. */
async function recheckStaff() {
  const { data: { user }, error } = await sb.auth.getUser();
  if (error?.name === 'AuthRetryableFetchError') return; // offline: the next save says so itself
  const { data: staff, error: staffError } = user ? await sb.from('staff').select('user_id').eq('user_id', user.id).maybeSingle() : { data: null };
  if (staffError) return;
  if (staff && user.id === signedInAs) return;
  // Another staff login: start again with their permissions (the browser asks first if anything is unsaved).
  if (staff) return location.reload();
  lockOut(user
    ? 'This browser is now signed in to an account that isn’t staff (perhaps in another tab). Sign in with your staff account to carry on.'
    : 'You’ve been signed out. Sign in again to carry on; anything you haven’t saved is still on the screen.');
}

/** Hide the screens (kept as they are, so unsaved work survives) and show the sign-in form. */
function lockOut(message) {
  if ($('#app').hidden) return;
  $('#app').hidden = true;
  $('#admin-user').hidden = true;
  $('#admin-search').hidden = true;
  $('#admin-notice').hidden = true;
  $('#admin-change-notes').hidden = true;
  $('#login').hidden = false;
  setTitle();
  $('#login-error').textContent = message;
}

async function showApp() {
  const opening = !signedInAs; // first time the screens open (not signing back in after lockOut())
  if (opening) preloadSection(); // the screen's script downloads while the checks below run
  // Everything the screens need first comes in one request (admin_startup, with the account's own permissions), sent
  // alongside getUser(), which asks Supabase who is signed in. Its staff row counts only if it is that account's.
  const asked = sb.auth.getUser();
  const early = loadStartup(asked.then(({ data }) => data.user?.id));
  const { data: { user } } = await asked;
  let startup = await early;
  if (user && startup.staff && startup.staff.user_id !== user.id) startup = await loadStartup(user.id); // the session changed meanwhile
  const staff = user && startup.staff?.user_id === user.id ? startup.staff : null;
  const shopSetting = startup.settings;
  if (!staff) {
    $('#app').hidden = true;
    $('#login').hidden = false;
    $('#login-error').textContent = 'This account isn’t set up as staff. Ask the shop owner to add you.';
    await sb.auth.signOut();
    return;
  }
  if (signedInAs) {
    // Signed back in after lockOut(): the same person picks up where they were; anyone else starts fresh.
    if (user.id !== signedInAs) return location.reload();
    $('#login').hidden = true;
    $('#app').hidden = false;
    $('#admin-user').hidden = false;
    $('#admin-search').hidden = false;
    $('#admin-notice').hidden = !$('#admin-notice').textContent;
    $('#admin-change-notes').hidden = false;
    setTitle();
    return;
  }
  signedInAs = user.id;
  isOwner = startup.is_owner === true;
  OWNER_ONLY.forEach((name) => {
    const item = $(`.admin-nav a[href="#${name}"]`)?.closest('li');
    if (item) item.hidden = !isOwner;
  });
  $$('.admin-nav [data-owner-only]').forEach((group) => (group.hidden = !isOwner)); // Utilities
  if (!LOCATIONS_ENABLED) $('.admin-nav a[href="#locations"]')?.closest('li')?.setAttribute('hidden', ''); // "locations": true in shops.json
  if (!APP_ENABLED) $('.admin-nav a[href="#notifications"]')?.closest('li')?.setAttribute('hidden', ''); // "app": true in shops.json
  // Live chat can be switched off for the whole shop (Shop Settings); then its screen is gone. A shop that hasn't got the
  // column yet (an update still rolling out) keeps the screen.
  const showChat = (on) => {
    chatAvailable = on;
    const item = $('.admin-nav a[href="#chat"]')?.closest('li');
    if (item) item.hidden = !on;
    // The unread count on the menu and the alerts while staff are on other screens.
    on ? startChatAlerts(sb, { current: () => parseAdminHash(location.hash, SECTIONS), onCount: setTitle, count: chatCount }) : stopChatAlerts();
    chatCount = undefined; // switched on again later: count afresh
  };
  let chatCount = startup.unread_chats;
  // "Today" and the order cutoffs on every screen follow the shop's timezone (js/dates.js), like the database does,
  // wherever this staff member is. Set before the first screen opens.
  setShopTimeZone(shopSetting?.timezone);
  setShopCloseDay(shopSetting?.reservations_close_day, shopSetting?.reservations_close_time);
  showChat(shopSetting?.chat_available !== false);
  window.addEventListener('chat-available', (e) => showChat(e.detail));
  startSurveyAlerts(sb, { onCount: setTitle, count: startup.new_survey_responses }); // the count on the Surveys menu item
  startEventAlerts(sb, { onCount: setTitle, count: startup.new_event_signups }); // the count on the Events menu item
  listenForOpenRequests(); // tapping a chat notification while the admin is open shows that chat here
  $('#login').hidden = true;
  $('#app').hidden = false;
  $('#admin-user').hidden = false;
  startHeaderSearch({ sb, isOwner }); // the header's search box (search.js)
  showAccount(user, staff.name);
  syncTheme(user);
  const showNotice = (text) => {
    const n = $('#admin-notice');
    n.textContent = text || '';
    n.hidden = !text;
  };
  window.addEventListener('admin-notice', (e) => showNotice(e.detail));
  showNotice(startup.notice);
  // What Pullwise's default changes moved here. The catalog is where they are made, so it shows none.
  if (!IS_CATALOG) mountChangeNotes($('#admin-change-notes'), { sb, isOwner, notes: startup.default_notes, onEmpty: () => $('#section').focus() }).catch(console.error);
  window.addEventListener('hashchange', route);
  route().then(prefetchSections);
}

/**
 * admin_startup() (supabase/migrations/20270425000000_admin_startup.sql): { staff: { user_id, name } | null, is_owner,
 * settings, notice, unread_chats, new_survey_responses, new_event_signups, default_notes }. A database without the function yet (a local
 * copy on an older database) is asked the old way, for `userId` (getUser()'s, or a promise of it), and the menu's
 * modules read their own counts.
 */
async function loadStartup(userId) {
  const { data, error } = await sb.rpc('admin_startup');
  if (!error) return data ?? {};
  if (error.code !== 'PGRST202' && error.code !== '42883') return {}; // no answer: treated as not staff, as before
  const id = await userId;
  const [{ data: staff }, { data: owner }, { data: settings }, { data: notice }] = await Promise.all([
    id ? sb.from('staff').select('user_id,name').eq('user_id', id).maybeSingle() : { data: null },
    sb.rpc('is_owner'),
    sb.from('settings').select('chat_available,timezone,reservations_close_day,reservations_close_time').eq('id', 1).maybeSingle(),
    sb.from('staff_notice').select('notice').eq('id', 1).maybeSingle(),
  ]);
  return { staff, is_owner: owner === true, settings, notice: notice?.notice };
}

// The browser tab names the open screen first ("Customers · Staff · Pop's Comics"), so tabs and history can be told apart,
// after the number of unread chats ("(2) Customers · …") so a new chat shows on a tab in the background.
// The menu button (the menu is folded away) counts everything waiting: unread chats, new survey responses
// and new event signups.
let shopName = '';
const setTitle = () => {
  const screen = $('#app').hidden ? '' : $('[data-nav-label]')?.textContent.trim();
  // The header names the open screen; signed out, the shop.
  $('#admin-shop').textContent = screen || [shopName, 'Staff'].filter(Boolean).join(' · ');
  const unread = unreadChats();
  document.title = `${unread ? `(${unread}) ` : ''}${[screen, 'Staff', shopName].filter(Boolean).join(' · ')}`;
  const total = unread + newSurveyResponses() + newEventSignups();
  const badge = $('[data-nav-total]');
  if (badge) (badge.hidden = !total), (badge.innerHTML = total ? `${total}<span class="visually-hidden"> waiting</span>` : '');
};

/** Start downloading a screen's script (the address's, by default) and the files it imports, without running it: route()
 *  runs it, after the shop's timezone is set. Any screen it turns out not to open (an owner-only one, say) is just a
 *  wasted download. */
const preloaded = new Set();
function preloadSection(name = parseAdminHash(location.hash, SECTIONS).name) {
  if (preloaded.has(name)) return;
  preloaded.add(name);
  document.head.append(Object.assign(document.createElement('link'), { rel: 'modulepreload', href: new URL(`./sections/${name}.js`, import.meta.url).href }));
}

// The screens staff open most, fetched once the first one is drawn and the browser is idle, so moving to them doesn't
// wait for their files. Not on a connection asking to save data.
const OFTEN = ['dashboard', 'reservations', 'customers', 'titles'];
function prefetchSections() {
  if (navigator.connection?.saveData) return;
  const later = window.requestIdleCallback ?? ((fn) => setTimeout(fn, 2000));
  later(() => OFTEN.forEach((name) => preloadSection(name)));
}

/** Show `name` as the open screen in the menu and the header. Its menu label, or undefined for an unknown screen. */
function markCurrent(name) {
  $$('.admin-nav a').forEach((a) => (a.getAttribute('href') === `#${name}` ? a.setAttribute('aria-current', 'page') : a.removeAttribute('aria-current')));
  revealCurrentGroup();
  const navLabel = $(`.admin-nav a[href="#${name}"] > span:not(.admin-nav__badge)`)?.textContent.trim(); // not the count badge
  if (navLabel) $('[data-nav-label]').textContent = navLabel;
  return navLabel;
}

let lastHash = location.hash;
let routeRun = 0; // the latest route() call: a slower, earlier one must not draw over the screen opened after it
async function route() {
  if (location.hash === '#restore') history.replaceState(null, '', '#backup'); // Restore is now part of Backup
  let { name, arg } = parseAdminHash(location.hash, SECTIONS);
  if ((OWNER_ONLY.includes(name) && !isOwner) || (name === 'chat' && !chatAvailable) || (name === 'locations' && !LOCATIONS_ENABLED) || (name === 'notifications' && !APP_ENABLED)) {
    name = 'dashboard';
    arg = '';
    history.replaceState(null, '', '#dashboard');
  }
  if (current && (current.name !== name || adminHash(name, arg) !== lastHash) && current.module.hasUnsavedChanges?.() && !confirm('You have unsaved changes here. Leave anyway?')) {
    history.replaceState(null, '', lastHash || `#${current.name}`);
    return;
  }
  lastHash = adminHash(name, arg);
  const navLabel = markCurrent(name);
  setTitle();
  // The menu's counts are read again on each screen change; the first screen's came with admin_startup.
  if (routeRun) refreshSurveyAlerts(), refreshEventAlerts();
  setNavOpen(false);
  const el = $('#section');
  el.setAttribute('aria-label', navLabel || name); // focus lands here on each screen change, so a screen reader names the screen
  el.innerHTML = '<p class="admin-hint loading">Loading…</p>';
  const mine = ++routeRun;
  try {
    const module = await import(`./sections/${name}.js`);
    if (mine !== routeRun) return; // another screen was chosen while this one's file loaded
    current = { name, module };
    el.innerHTML = '';
    await module.mount(el, { sb, isOwner, arg });
  } catch (err) {
    if (mine !== routeRun) return;
    console.error(err);
    el.innerHTML = `<p class="form-error">Couldn’t open this section: ${esc(friendlyError(err))}</p>`;
  }
  if (mine !== routeRun) return;
  el.focus({ preventScroll: true });
  window.dispatchEvent(new CustomEvent('admin:screen', { detail: name })); // the header search then chooses a tab
}

// Collapsible groups in the section list (Pull List, Website, Utilities). Each starts as its markup says (Pull List
// open; Website and Utilities folded) until staff open or fold it, which is remembered on this device.
const NAV_KEY = 'admin-nav-groups';
const savedGroups = () => {
  try {
    return JSON.parse(localStorage.getItem(NAV_KEY) ?? '{}') ?? {};
  } catch {
    return {};
  }
};
function setGroup(btn, open, remember = true) {
  btn.setAttribute('aria-expanded', String(open));
  const list = document.getElementById(btn.getAttribute('aria-controls'));
  if (list) list.hidden = !open;
  if (!remember) return;
  try {
    localStorage.setItem(NAV_KEY, JSON.stringify({ ...savedGroups(), [btn.getAttribute('aria-controls')]: open }));
  } catch {
    /* remembering is optional */
  }
}
const unfoldedByKey = new Set(); // groups the m key opened, folded again when the menu closes
$$('.admin-nav__heading').forEach((btn) => {
  const saved = savedGroups()[btn.getAttribute('aria-controls')];
  setGroup(btn, typeof saved === 'boolean' ? saved : btn.getAttribute('aria-expanded') === 'true', false);
  btn.addEventListener('click', () => {
    unfoldedByKey.delete(btn); // staff's own choice now, not to be undone when the menu closes
    setGroup(btn, btn.getAttribute('aria-expanded') !== 'true');
  });
});
/** Open the group that holds the page being shown, so the current item is never hidden. */
const revealCurrentGroup = () => {
  const list = $('.admin-nav a[aria-current="page"]')?.closest('ul.admin-nav__items');
  const btn = list && $(`.admin-nav__heading[aria-controls="${list.id}"]`);
  if (btn && btn.getAttribute('aria-expanded') !== 'true') setGroup(btn, true, false);
};

// The header's account menu: the staff member's name, then a circle with its first letter that opens My account and
// Sign out. Staff without a name show their email instead.
function showAccount(user, staffName) {
  $('#admin-email').textContent = user.email;
  const name = staffName?.trim() || user.email;
  $('#admin-name').textContent = name;
  $('[data-account-name]').textContent = name;
  $('[data-initial]').textContent = (Array.from(name.trim())[0] ?? '?').toUpperCase();
  $('#account-btn').setAttribute('aria-label', `Account: ${name}`);
  $('#account-btn').title = name;
}
function setAccountOpen(open) {
  $('#account-btn').setAttribute('aria-expanded', String(open));
  $('#account-menu').hidden = !open;
}
setupHeaderSearch();
$('#account-btn').addEventListener('click', () => setAccountOpen($('#account-btn').getAttribute('aria-expanded') !== 'true'));
$('#my-account').addEventListener('click', () => setAccountOpen(false));
document.addEventListener('click', (e) => !e.target.closest('.account-menu') && setAccountOpen(false));
document.addEventListener('keydown', (e) => {
  if (e.key !== 'Escape' || $('#account-menu').hidden) return;
  setAccountOpen(false);
  $('#account-btn').focus();
});

// The section list opens from the menu button; picking a section, Escape or a click elsewhere closes it. On a desktop
// the button sits in the header and the list opens over the page (admin.css).
function setNavOpen(open) {
  $('.admin-nav').classList.toggle('is-open', open);
  $('.admin-nav__toggle').setAttribute('aria-expanded', String(open));
  if (open || !unfoldedByKey.size) return;
  unfoldedByKey.forEach((btn) => setGroup(btn, false, false));
  unfoldedByKey.clear();
  revealCurrentGroup();
}
$('.admin-nav__toggle').addEventListener('click', () => setNavOpen($('.admin-nav__toggle').getAttribute('aria-expanded') !== 'true'));
document.addEventListener('keydown', (e) => {
  if (e.key !== 'Escape' || !$('.admin-nav').classList.contains('is-open')) return;
  setNavOpen(false);
  if ($('.admin-nav').contains(document.activeElement)) $('.admin-nav__toggle').focus(); // not left on a hidden link
});
// Keyboard shortcuts (shortcuts.js): m opens the menu with every group unfolded, then a screen's letter opens it.
$$('#admin-nav-list a').forEach((a) => {
  const key = KEYS[a.hash.slice(1)];
  if (key) a.insertAdjacentHTML('beforeend', `<kbd class="admin-nav__key" aria-hidden="true">${esc(key.toUpperCase())}</kbd>`);
});
showShortcuts();
document.addEventListener('keydown', (e) => {
  if ($('#app').hidden) return;
  const key = plainKey(e);
  if (!key) return;
  if (!$('.admin-nav').classList.contains('is-open')) {
    if (key !== 'm') return;
    e.preventDefault();
    setNavOpen(true);
    $$('.admin-nav__heading[aria-expanded="false"]').forEach((btn) => (unfoldedByKey.add(btn), setGroup(btn, true, false)));
    ($('.admin-nav a[aria-current="page"]') ?? $('#admin-nav-list a'))?.focus();
    return;
  }
  const link = $$('#admin-nav-list a').find((a) => KEYS[a.hash.slice(1)] === key && !a.closest('li[hidden]'));
  if (!link) return;
  e.preventDefault();
  const here = link.hash === location.hash;
  link.click();
  if (here) $('#section').focus(); // no screen change to move focus off the closed menu
});
// The screen already open: choosing it again changes no address, so route() doesn't close the menu.
$('#admin-nav-list').addEventListener('click', (e) => e.target.closest('a') && setNavOpen(false));
$('.admin-nav__shade').addEventListener('click', () => setNavOpen(false));
// A change note's link while its address is already open (staff went on to another tab): no hashchange, so open the tab here.
$('#admin-change-notes').addEventListener('click', (e) => {
  if (e.target.closest('a')?.hash === location.hash) $('#section [data-tab="distributors"]')?.click();
});
// Skip link: jump past the header and menu to the open screen (a plain #hash would be read as a route).
$('.skip-link').addEventListener('click', (e) => (e.preventDefault(), ($('#app').hidden ? $('#main') : $('#section')).focus()));
document.addEventListener('click', (e) => !e.target.closest('.admin-nav') && setNavOpen(false));

// `cards` tables become stacked cards on phones: tag them and copy each column heading onto its cells.
const stackTables = (root) => {
  root.querySelectorAll('table.admin-table.cards').forEach((table) => {
    const heads = [];
    table.querySelectorAll('thead tr:last-child th').forEach((th) => {
      const hidden = th.querySelector('.visually-hidden');
      const label = hidden && th.textContent.trim() === hidden.textContent.trim() ? '' : th.dataset.sortLabel ?? th.textContent.trim(); // the full name of a shortened heading
      for (let i = 0; i < (Number(th.colSpan) || 1); i++) heads.push(label);
    });
    table.classList.add('is-stack');
    table.querySelectorAll('tbody tr').forEach((tr) => {
      let col = 0;
      [...tr.children].forEach((td) => {
        if (td.colSpan > 1) return void (col += td.colSpan);
        if (td.dataset.label === undefined) td.dataset.label = heads[col] ?? '';
        col++;
      });
    });
  });
};

// The header names the section, so a screen with tabs is headed by its open tab ("Out This Week"). A page about one thing
// (a customer, a survey) keeps that thing's name.
const crumbHeading = () => {
  const section = $('#section');
  const h1 = $('h1', section);
  const tab = $('.admin-tabs [aria-selected="true"]', section);
  if (!h1 || !h1.closest('#section')) return;
  const words = h1.firstChild?.nodeType === Node.TEXT_NODE ? h1.firstChild : null; // the title's words; the help icon after it stays
  if (!words) return;
  if (h1.dataset.base === undefined || (words.data !== h1.dataset.shown)) h1.dataset.base = words.data;
  let text = h1.dataset.base;
  if (tab && text.trim() === $('[data-nav-label]').textContent.trim()) {
    const clone = tab.cloneNode(true);
    clone.querySelectorAll('.admin-tab__badge').forEach((n) => n.remove());
    text = `${clone.textContent.trim()} `; // the space is the gap before the help icon
  }
  if (words.data !== text) words.data = text;
  h1.dataset.shown = text;
};
$('#section').addEventListener('keydown', tabKeys);
// A title's name drawn with titleLink (lib.js) opens its Title Info dialog on any screen, or from a dialog, without leaving it.
document.addEventListener('click', async (e) => {
  const link = e.target.closest('[data-title-info]');
  if (!link) return;
  const { showTitleInfo } = await import('./sections/titles.js');
  showTitleInfo({ sb, isOwner }, Number(link.dataset.titleInfo));
});
// A screen drawing a long list changes the page many times in a row: do the work once per frame, not once per change.
let tidyQueued = false;
const tidySection = () => {
  tidyQueued = false;
  decorateTabs($('#section'));
  stackTables($('#section'));
  crumbHeading();
};
new MutationObserver(() => {
  if (tidyQueued) return;
  tidyQueued = true;
  requestAnimationFrame(tidySection);
}).observe($('#section'), { subtree: true, childList: true, attributes: true, attributeFilter: ['aria-selected'] });

$('#admin-version').textContent = VERSION;

// A deploy while this tab is open can leave it with a mix of old and new scripts: offer a reload.
watchForUpdates({
  // The bar is a role="status" region, so it is announced; it doesn't take focus, which could land a keystroke
  // meant for a field on Reload.
  onUpdate: () => ($('#admin-update').hidden = false),
});
$('#admin-update-reload').addEventListener('click', () => {
  if (current?.module.hasUnsavedChanges?.() && !confirm('You have unsaved changes here. Reload anyway?')) return;
  location.reload();
});
$('#admin-update-later').addEventListener('click', () => ($('#admin-update').hidden = true));

start();
