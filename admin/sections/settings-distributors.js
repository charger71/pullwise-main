// Shop Settings → Distributors: which distributors the shop orders from, in what order, and which publisher's books come from
// which. Every control saves on its own, a menu changed with keys once the person is done with it (supabase/migrations/20270513000000_distributor_settings.sql); what is on screen is
// always drawn from distributor_settings(), never from what was just picked. Owners only, as all of Shop Settings is.

import { $, $$, esc, must, toast, setStatus, openDialog, friendlyError, fmtDateTime, uid, solidIcon } from '../lib.js';
import { MODE_LABELS, menuChange, menuKey, modeOptions, publisherOptions, changeText, offSummary, lastOneText, savedText, refusedSave } from '../distributors.js';

const LOG_PAGE = 50;
let lastSave = Promise.resolve(); // leaving the screen and coming back mid-save waits for it, or the old settings would show
let held = null; // { menu, finish }: the menu changed with keys and not saved yet. One at most: the next control used saves it first
/** Is a change waiting? Shop Settings then asks before the screen is left. */
export const changeWaiting = () => !!held?.menu.isConnected;
const CAN_TELL_OPEN = CSS.supports('selector(:open)');
export const FORMATS = [['issues', 'Issues From'], ['trades', 'Trades From']];

/** What customers get with this choice in a distributor's menu ('' is the default). A closed one is never ordered from. */
const effectOf = (d, choice) => {
  if (choice === 'hide' || choice === 'ask_in_store') return choice;
  return d.status === 'active' ? 'order' : 'ask_in_store';
};
export const select = (ctl, label, options, value) =>
  `<select data-ctl="${esc(ctl)}" aria-label="${esc(label)}">${options.map(([v, text]) => `<option value="${esc(v)}"${v === value ? ' selected' : ''}>${esc(text)}</option>`).join('')}</select>`;

/** The distributors in order, first choice first, each with its arrows (data-ctl "move:<key>:<-1 or 1>"). */
export function rankedItems(list) {
  const arrow = (d, i, by) => `<button class="btn btn--ghost btn--small" type="button" data-move="${by}" data-ctl="${esc(`move:${d.key}:${by}`)}" aria-label="Move ${esc(d.name)} ${by < 0 ? 'up' : 'down'}"${list[i + by] ? '' : ' disabled'}>${by < 0 ? '↑' : '↓'}</button>`;
  return `<ol class="menu-order menu-order--ranked">${list.map((d, i) => `<li class="menu-order__item"><span class="menu-order__label">${i + 1}. ${esc(d.name)}</span><span class="menu-order__move">${arrow(d, i, -1)}${arrow(d, i, 1)}</span></li>`).join('')}</ol>`;
}

/**
 * What a tab of controls that save on their own needs, shared with the catalog's tab (catalog-defaults.js): finding a control
 * by its data-ctl, keeping focus, waiting, a message beside a control, and menus that wait for the person when changed with keys.
 * @param {{ pane: Element, box: Element, status: Element, redraw: () => void, reload: () => void }} tab  redraw: draw what is
 *   saved; reload: read it again, for Check Again
 */
export function saveAtOnce({ pane, box, status, redraw, reload }) {
  const control = (ctl) => $$('[data-ctl]', box).find((n) => n.dataset.ctl === ctl);
  const focusIsHere = () => [null, document.body].includes(document.activeElement) || pane.contains(document.activeElement);
  /** Back to the first of these controls that is there and works, unless staff have moved on meanwhile. */
  const focusOn = (ctls) => focusIsHere() && ctls.map(control).find((n) => n && !n.disabled)?.focus();
  function wait(text) {
    $$('button, select', box).forEach((n) => (n.disabled = true));
    setStatus(status, text);
  }
  /** Draw what is saved, with a message beside the control it is about. */
  function showError(ctls, text, { checkAgain = false } = {}) {
    setStatus(status, '');
    redraw();
    const at = ctls.map(control).find(Boolean)?.closest('[data-slot]') ?? box;
    const id = uid('dist-error');
    at.insertAdjacentHTML('beforeend', `<div class="dist-error"><p class="admin-status admin-status--error" role="alert" id="${id}">${esc(text)}</p>${checkAgain ? '<button class="btn btn--ghost btn--small" type="button" data-check>Check Again</button>' : ''}</div>`);
    $('[data-check]', at)?.addEventListener('click', reload);
    ctls.map(control).find(Boolean)?.setAttribute('aria-describedby', id);
    focusOn(ctls);
    if (!pane.offsetParent) toast(`Distributors: ${text}`, 'error'); // on another tab or screen by now
  }

  /**
   * Save a menu's changes with `choose(value, next)`: a pick at once, a change made with keys on the closed menu when Enter is
   * pressed or the menu is left. Escape puts the saved value back. Where the browser can't say if the menu is open, it waits.
   */
  function wireMenu(ctl, choose) {
    const menu = control(ctl);
    if (!menu) return;
    const saved = menu.value;
    let picked = false; // the last thing done to the menu was a pointer or opening it, not a key on the closed menu
    let maybeOpen = false; // only for a browser that can't tell
    const isOpen = () => (CAN_TELL_OPEN ? menu.matches(':open') : maybeOpen);
    const finish = (next) => {
      held = null;
      choose(menu.value, next);
    };
    const putBack = () => {
      held = null;
      menu.value = saved;
      setStatus(status, 'Back to what’s saved. Nothing was changed.');
    };
    menu.addEventListener('pointerdown', () => (picked = maybeOpen = true));
    menu.addEventListener('wheel', () => (picked = false), { passive: true }); // turns a closed menu in some browsers
    menu.addEventListener('keydown', (e) => {
      const does = menuKey(e.key, { held: held?.menu === menu, open: isOpen() });
      if (does) {
        e.preventDefault();
        return does === 'save' ? finish() : putBack();
      }
      picked = CAN_TELL_OPEN && isOpen();
      maybeOpen = e.key === ' ' || e.key === 'F4' || (e.altKey && e.key.startsWith('Arrow')) || (maybeOpen && !['Enter', 'Escape'].includes(e.key));
      if (CAN_TELL_OPEN) setTimeout(() => (picked ||= isOpen())); // this key opened it
    });
    menu.addEventListener('change', () => {
      maybeOpen = false;
      const does = menuChange({ value: menu.value, saved, picked });
      if (does === 'save') return finish();
      if (does === 'drop') return held?.menu === menu ? putBack() : undefined;
      held = { menu, finish };
      setStatus(status, `“${menu.selectedOptions[0].text}” isn’t saved yet. Press Enter or leave the menu to save it, or Escape to put back what was saved.`);
    });
    menu.addEventListener('blur', () => {
      // A moment later, when it shows why: the window lost focus (still waiting), the screen was closed after asking
      // (given up), or staff moved on (saved).
      setTimeout(() => {
        if (held?.menu !== menu || document.activeElement === menu) return;
        if (!menu.isConnected) return void (held = null);
        finish(movedTo());
      });
    });
  }

  const movedTo = () => (box.contains(document.activeElement) ? document.activeElement.dataset.ctl : null);
  // Another control used before the blur above has finished: the waiting change goes first, and that control waits its turn.
  for (const type of ['click', 'keydown', 'change']) {
    box.addEventListener(type, (e) => {
      if (!held || e.target === held.menu || !box.contains(held.menu)) return;
      e.preventDefault();
      e.stopPropagation();
      held.finish(movedTo());
    }, { capture: true });
  }

  return {
    control, focusIsHere, focusOn, wait, showError, wireMenu,
    /** Give up a change that waits: the menu it is in is about to be drawn again. */
    dropHeld: () => (held = null),
  };
}

/** Draws the tab in `pane` and loads it. */
export function mountDistributors(pane, { sb }) {
  const rpc = (name, args) => must(sb.rpc(name, args));
  let s; // distributor_settings(): what is saved
  let publishers = []; // distributor_publishers(): the ones to pick from
  const added = new Map(); // publishers on the list without a choice of their own, by key

  pane.innerHTML = '<div data-dist></div><p class="admin-status dist-status" role="status"></p>';
  const box = $('[data-dist]', pane);
  const status = $('.dist-status', pane);
  const { control, focusIsHere, focusOn, wait, showError, wireMenu, dropHeld } = saveAtOnce({ pane, box, status, redraw: draw, reload });

  // ---- Reading --------------------------------------------------------------------------------------------------------
  async function load() {
    box.innerHTML = '<p class="admin-hint loading">Loading…</p>';
    setStatus(status, '');
    await lastSave;
    try {
      [s, publishers] = await Promise.all([rpc('distributor_settings'), rpc('distributor_publishers')]);
    } catch (err) {
      loadFailed(err);
      return false;
    }
    draw();
    return true;
  }
  function loadFailed(err, before = '') {
    setStatus(status, '');
    box.innerHTML = `<p class="form-error" role="alert">${esc(before)}Couldn’t load the distributor settings: ${esc(friendlyError(err))}</p>
      <button class="btn btn--ghost" type="button" data-retry>Try Again</button>`;
    $('[data-retry]', box).addEventListener('click', reload);
  }
  /** Load again from a button, which goes away with the old screen: focus moves on to what took its place. */
  async function reload() {
    const ok = await load();
    if (ok && s.enabled) setStatus(status, 'This is what’s saved now.');
    const next = ok ? $('h2, p', box) : $('[data-retry]', box);
    if (ok) next.tabIndex = -1;
    if (focusIsHere()) next.focus();
  }

  // ---- Drawing --------------------------------------------------------------------------------------------------------
  const used = () => s.distributors.filter((d) => d.mode === 'order');
  const publisherRows = () => [
    ...s.publishers,
    ...[...added.values()].filter((p) => !s.publishers.some((x) => x.key === p.key) && publishers.some((x) => x.key === p.key)),
  ];

  function draw() {
    dropHeld();
    if (!s.enabled) {
      box.innerHTML = '<p>Distributor choices aren’t turned on for this shop yet. Contact Pullwise to turn them on.</p>';
      return;
    }
    box.innerHTML = `<section class="fold fold--compact fold--static"><div class="fold__head"><h2>Distributors<span class="fold__note">Who you order from, and what customers see for the rest</span></h2></div><div class="fold__body">
      <p class="admin-hint mt-0">Titles from a distributor you don’t order from can’t be added to pull lists or followed. A title more than one distributor carries stays orderable if you use any of them.</p>
      ${distributorTable()}
      <h3 class="mt-24" tabindex="-1" data-ctl="order">When More Than One Carries a Book</h3>
      ${rankedList()}
      <h3 class="mt-24">Publisher Choices</h3>
      <p class="admin-hint">Issues are titles in Comics; trades are titles in Trades and Omnibuses (collected editions and graphic novels). Every row starts on the default; change one only if you buy that publisher elsewhere.</p>
      ${publisherTable()}
      ${addPublisher()}
      <div class="dist-last">
        <p class="card__meta">${s.last ? `Last changed by ${esc(s.last.by ?? 'Unknown')} on ${esc(fmtDateTime(s.last.at))}` : 'Never changed'}</p>
        ${s.last ? '<button class="btn btn--ghost btn--small" type="button" data-ctl="log">All Changes</button>' : ''}
      </div>
    </div></section>`;
    wire();
  }

  const distributorTable = () => `<div class="admin-table-wrap"><table class="admin-table cards dist-table">
      <thead><tr><th scope="col">Distributor</th><th scope="col">Titles</th><th scope="col">Your Shop</th></tr></thead>
      <tbody>${s.distributors.map((d) => `<tr>
        <td class="card-title"><strong>${esc(d.name)}</strong>${d.status === 'closed' ? ' <span class="card__meta">closed</span>' : ''}</td>
        ${d.status === 'coming_soon'
          ? '<td class="card__meta card-key">Coming soon</td><td class="card__meta card-wide">Not available yet</td>'
          : `<td class="card-key card-label">${d.titles.toLocaleString('en-US')}</td>
        <td class="card-wide" data-slot>${select(`mode:${d.key}`, `${d.name}: your shop`, modeOptions(d), d.set_mode ?? '')}</td>`}
      </tr>`).join('')}</tbody></table></div>`;

  function rankedList() {
    const list = used();
    const own = s.distributors.some((d) => d.set_rank != null);
    return `<p class="admin-hint">Books go to the first distributor on this list that carries them, unless the publisher has its own choice below.</p>
      <div data-slot>
      ${list.length
        ? rankedItems(list)
        : '<p>You aren’t ordering from any distributor.</p>'}
      ${own ? '<button class="btn btn--ghost btn--small mt-8" type="button" data-ctl="order-default" aria-label="Use Default order">Use Default</button>' : '<p class="card__meta mt-8">Default order</p>'}
      </div>
      <p class="admin-hint mt-12">Distributors set different cutoffs for the same book. PRH often closes a week earlier than Lunar, or gives no cutoff at all; those titles are under No Cutoff on Place Order.</p>`;
  }

  function publisherTable() {
    const rows = publisherRows();
    if (!rows.length) return '<p class="empty">No publisher has a choice of its own yet.</p>';
    return `<div class="admin-table-wrap"><table class="admin-table cards dist-table">
      <thead><tr><th scope="col">Publisher</th>${FORMATS.map(([, head]) => `<th scope="col">${head}</th>`).join('')}<th scope="col"><span class="visually-hidden">Actions</span></th></tr></thead>
      <tbody>${rows.map((p) => {
        const others = p.spellings.filter((x) => x.toLowerCase() !== p.name.toLowerCase()).slice(0, 3);
        return `<tr>
        <td class="card-title"><strong>${esc(p.name)}</strong>${others.length ? ` <span class="card__meta">includes ${esc(others.join(', '))}</span>` : ''}</td>
        ${FORMATS.map(([format, head]) => `<td class="card-wide card-label" data-slot>${select(`${format}:${p.key}`, `${p.name}: ${head.toLowerCase()}`, publisherOptions(p[format], s.distributors), p[format].set ? p[format].choice : 'default')}${p[format].set ? ' <span class="pill pill--info mt-4">Changed</span>' : ''}</td>`).join('')}
        <td class="card-foot" data-slot>${FORMATS.some(([format]) => p[format].set) ? `<button class="btn btn--ghost btn--small" type="button" data-ctl="${esc(`default:${p.key}`)}" aria-label="Use Default for ${esc(p.name)}">Use Default</button>` : ''}</td>
      </tr>`;
      }).join('')}</tbody></table></div>`;
  }

  function addPublisher() {
    const shown = new Set(publisherRows().map((p) => p.key));
    const id = uid('dist-add');
    return `<div class="field mt-16"><label for="${id}">Add a Publisher</label><div class="dist-add">
        <select id="${id}" data-ctl="add"><option value="">Pick a publisher</option>${publishers.filter((p) => !shown.has(p.key)).map((p) => `<option value="${esc(p.key)}">${esc(p.name)}</option>`).join('')}</select>
        <button class="btn btn--add" type="button" data-add data-ctl="add-go">${solidIcon('add', 18)} Add</button></div></div>`;
  }

  // ---- Saving ---------------------------------------------------------------------------------------------------------
  /**
   * Save one change (`calls`: [function, arguments] pairs, one after another) and draw what the database says is saved.
   * `ctls`: where focus goes after, the first one that is still there; `next`: the control staff had moved on to, if any.
   */
  const save = (ctls, calls, next) => (lastSave = saveNow(ctls, calls, next).catch((err) => console.error(err)));
  async function saveNow(ctls, calls, next) {
    wait('Saving…');
    let moved = 0;
    let done = 0;
    try {
      for (const [name, args] of calls) {
        const got = await rpc(name, args);
        s = got.settings;
        moved += got.moved;
        done++;
      }
    } catch (err) {
      return saveFailed(ctls, err, done > 0);
    }
    draw();
    setStatus(status, savedText(moved), 'ok');
    focusOn([next, ...ctls]);
    if (!pane.offsetParent) toast(`Distributors: ${savedText(moved)}`); // on another tab or screen by now
  }
  /** Read the settings again whatever went wrong: a refusal can mean they changed, and after a timeout only this tells. */
  async function saveFailed(ctls, err, some) {
    const refused = refusedSave(err);
    try {
      s = await rpc('distributor_settings');
    } catch (again) {
      if (!refused) return loadFailed(again, 'Your last change may or may not have been saved. ');
    }
    if (refused) return showError(ctls, `${some ? 'Only partly saved' : 'Not saved'}: ${friendlyError(err)}`);
    showError(ctls, 'No answer came back, so your change may or may not have been saved. This is what’s saved now. If your change isn’t here, wait a few seconds and check again.', { checkAgain: true });
  }

  async function changeMode(d, choice, next) {
    const ctls = [`mode:${d.key}`];
    const effect = effectOf(d, choice);
    if (effect !== 'order' && effect !== d.mode) {
      wait('Checking what this changes…');
      let preview;
      try {
        preview = await rpc('distributor_off_preview', { p_distributor: d.key });
      } catch (err) {
        return showError(ctls, `Not changed: ${friendlyError(err)}`);
      }
      setStatus(status, '');
      const picked = pane.offsetParent ? await askOff(d, effect, preview, s.distributors) : null; // left the tab: nothing is asked or changed
      next = null; // the question took focus; it goes back to the menu
      if (!picked || picked === d.mode) {
        draw();
        if (!pane.offsetParent) toast(`Distributors: ${d.name} was not changed.`, 'error');
        return focusOn(ctls);
      }
      if (picked !== effect) choice = picked;
    }
    save(ctls, [['set_shop_distributor', { p_distributor: d.key, p_mode: choice || null }]], next);
  }

  function changePublisher(p, ctls, formats, choice, next) {
    added.set(p.key, { key: p.key, name: p.name, spellings: p.spellings, ...NO_CHOICE }); // back on the default, its row stays
    save(ctls, formats.map((format) => ['set_shop_publisher_choice', { p_publisher: p.key, p_format: format, p_choice: choice }]), next);
  }

  function wire() {
    const on = (ctl, event, fn) => control(ctl)?.addEventListener(event, fn);
    for (const d of s.distributors) wireMenu(`mode:${d.key}`, (choice, next) => changeMode(d, choice, next));
    const order = used().map((d) => d.key);
    order.forEach((key, i) => [-1, 1].forEach((by) => on(`move:${key}:${by}`, 'click', () => {
      const keys = [...order];
      [keys[i], keys[i + by]] = [keys[i + by], keys[i]];
      save([`move:${key}:${by}`, `move:${key}:${-by}`], [['set_shop_distributor_order', { p_keys: keys }]]);
    })));
    on('order-default', 'click', () => save(['order-default', 'order'], [['set_shop_distributor_order', { p_keys: null }]]));
    for (const p of publisherRows()) {
      for (const [format] of FORMATS) wireMenu(`${format}:${p.key}`, (choice, next) => changePublisher(p, [`${format}:${p.key}`], [format], choice, next));
      on(`default:${p.key}`, 'click', () => changePublisher(p, [`default:${p.key}`, `issues:${p.key}`, 'add'], FORMATS.map(([format]) => format).filter((format) => p[format].set), 'default'));
    }
    $('[data-add]', box).addEventListener('click', () => {
      const p = publishers.find((x) => x.key === control('add').value);
      if (!p) {
        setStatus(status, 'Pick a publisher to add.', 'error');
        return control('add').focus();
      }
      added.set(p.key, { key: p.key, name: p.name, spellings: [], ...NO_CHOICE });
      draw();
      setStatus(status, `${p.name} is on the list. Pick where its issues or trades come from.`);
      focusOn([`issues:${p.key}`]);
    });
    on('log', 'click', () => showChanges(sb, s.distributors));
  }

  load();
}

/** A publisher without a choice, the shop's or the default's: the order of preference decides. */
const NO_CHOICE = { issues: { choice: 'ranked', default: 'ranked', set: false }, trades: { choice: 'issues', default: 'issues', set: false } };

/**
 * Ask before customers stop getting a distributor's titles, or (it is off already) see them another way.
 * @returns {Promise<'ask_in_store'|'hide'|null>}  null: nothing changes
 */
function askOff(d, mode, preview, dists) {
  const alreadyOff = d.mode !== 'order';
  const u = uid('dist-off');
  const name = esc(d.name);
  const sure = preview.last_one && !alreadyOff; // nothing new stops being orderable when it is already off
  const option = (value, hint = '') => `<label class="choice-list__option"><input type="radio" name="${u}" value="${value}"${value === mode ? ' checked' : ''}${hint ? ` aria-describedby="${u}-hint"` : ''}> ${MODE_LABELS[value]}</label>${hint ? `<p class="field__hint mt-0" id="${u}-hint">${hint}</p>` : ''}`;
  const dialog = openDialog(alreadyOff ? 'Change What Customers See?' : `Stop Ordering from ${d.name}?`, `
    <dl class="info-list mt-0 mb-16">${offSummary(preview, d.name, { alreadyOff }).map(([label, text]) => `<dt>${esc(label)}</dt><dd>${esc(text)}</dd>`).join('')}</dl>
    <fieldset class="choice-list"><legend>What should customers see for ${name}-only titles?</legend>
      ${option('ask_in_store')}${option('hide', 'This also takes copies already on your shelf off the website.')}
    </fieldset>
    <p class="admin-hint mt-12">Existing reservations stay on customers’ lists. They’re under Ordering → Can’t Order, so you can call customers or order elsewhere. Titles already sent to ${name} stay on order.</p>
    <p class="admin-hint">If you turn ${name} back on later, titles whose ${name} cutoff has passed stay with the distributor they moved to.</p>
    ${sure ? `<p class="form-error">${esc(lastOneText(d, dists))}</p>
    <div class="field field--check"><input id="${u}-sure" type="checkbox" required><label for="${u}-sure">I understand</label></div>` : ''}
    <div class="admin-actions dist-off__actions"><button class="btn btn--primary" type="button" data-go${sure ? ' disabled' : ''}>${alreadyOff ? 'Save' : `Stop Ordering from ${name}`}</button><button class="btn btn--ghost" type="button" data-cancel>Cancel</button></div>`);
  return new Promise((resolve) => {
    let answer = null;
    $(`#${u}-sure`, dialog)?.addEventListener('change', (e) => ($('[data-go]', dialog).disabled = !e.target.checked));
    $('[data-go]', dialog).addEventListener('click', () => {
      answer = $('input[type=radio]:checked', dialog).value;
      dialog.close();
    });
    $('[data-cancel]', dialog).addEventListener('click', () => dialog.close());
    dialog.addEventListener('close', () => resolve(answer)); // ✕, Cancel and Escape too
  });
}

/** Every change to the settings, newest first, a page at a time. table: the staff_audit table_name they are logged under. */
export function showChanges(sb, dists, table = 'distributor_settings') {
  const d = openDialog('All Changes', `<ul class="job-log" data-changes></ul><p class="admin-status" role="status"></p>
    <button class="btn btn--ghost btn--small mt-8" type="button" data-more hidden>Show Older Changes</button>`);
  const list = $('[data-changes]', d);
  const status = $('.admin-status', d);
  const more = $('[data-more]', d);
  let last = null; // the oldest one shown
  async function page() {
    more.disabled = true;
    setStatus(status, 'Loading…');
    try {
      let q = sb.from('staff_audit').select('id,created_at,staff_name,summary').eq('table_name', table).order('id', { ascending: false }).limit(LOG_PAGE);
      if (last != null) q = q.lt('id', last);
      const rows = await must(q);
      const before = list.children.length;
      list.insertAdjacentHTML('beforeend', rows.map((r) => `<li tabindex="-1"><span class="job-log__when">${esc(fmtDateTime(r.created_at))}</span><span>${esc(r.staff_name ?? 'Unknown')}</span><span class="job-log__msg">${changeText(r, dists).map(esc).join('<br>')}</span></li>`).join(''));
      setStatus(status, list.children.length ? '' : 'No changes yet.');
      if (last != null) list.children[before]?.focus();
      last = rows.at(-1)?.id ?? last;
      more.hidden = rows.length < LOG_PAGE;
      more.textContent = 'Show Older Changes';
    } catch (err) {
      setStatus(status, `Couldn’t load the changes: ${friendlyError(err)}`, 'error');
      more.hidden = false;
      more.textContent = 'Try Again';
    }
    more.disabled = false;
  }
  more.addEventListener('click', page);
  page();
}
