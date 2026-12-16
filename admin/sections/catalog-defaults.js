// Shop Settings → Distributors in the master catalog: the distributor defaults every shop follows unless its owner changed
// that setting. Nothing here changes a shop by itself: each edit goes into one draft the catalog's owners share
// (supabase/migrations/20270516000000_catalog_defaults.sql), Check Reach has a GitHub job work out what the draft would do in
// every shop (worker/default-reach.js), and Apply saves it for the shops' next hourly copy. What is on screen is always drawn
// from catalog_defaults(). The shops' own tab is settings-distributors.js, which this shares its pieces with.

import { $, $$, esc, must, toast, setStatus, openDialog, friendlyError, fmtDateTime, uid, solidIcon } from '../lib.js';
import { changeText, refusedSave } from '../distributors.js';
import { activeRanks, changeAudit, defaultChanges, reachRow, reachState, reachTotal, uncheckedShops, withPublisher } from '../default-changes.js';
import { FORMATS, changeWaiting, rankedItems, saveAtOnce, select, showChanges } from './settings-distributors.js';

const REACH_URL = '/__default-reach';
const POLL_MS = 10000;
const STATUS = { active: ['done', 'Active'], coming_soon: ['coming_soon', 'Coming soon'], closed: ['off', 'Closed'] };
const NO_DEFAULT = { issues: 'First in the list', trades: 'Same as issues' };
let lastSave = Promise.resolve(); // leaving the screen and coming back mid-save waits for it, or the old draft would show

const changesText = (n) => `${n} ${n === 1 ? 'change' : 'changes'} not applied`;

/** Draws the tab in `pane` and loads it. */
export function mountCatalogDefaults(pane, { sb }) {
  const rpc = (name, args) => must(sb.rpc(name, args));
  let s; // catalog_defaults(): the defaults, the draft and its reach
  let publishers = []; // distributor_publishers(): names, and the ones to pick from
  const added = new Set(); // keys of publishers kept on the list without a default
  let busy = false; // a save is on its way: a poll's answer would be older than it
  let notStarted = null; // { at, text }: the check with this started_at didn't reach GitHub
  let timer;

  pane.innerHTML = '<div data-dist></div><p class="admin-status dist-status" role="status"></p>';
  const box = $('[data-dist]', pane);
  const status = $('.dist-status', pane);
  const { control, focusIsHere, focusOn, wait, showError, wireMenu, dropHeld } = saveAtOnce({ pane, box, status, redraw: draw, reload });

  // ---- Reading --------------------------------------------------------------------------------------------------------
  async function load() {
    clearTimeout(timer);
    box.innerHTML = '<p class="admin-hint loading">Loading…</p>';
    setStatus(status, '');
    await lastSave;
    try {
      [s, publishers] = await Promise.all([rpc('catalog_defaults'), rpc('distributor_publishers')]);
    } catch (err) {
      loadFailed(err);
      return false;
    }
    draw();
    return true;
  }
  function loadFailed(err, before = '') {
    setStatus(status, '');
    box.innerHTML = `<p class="form-error" role="alert">${esc(before)}Couldn’t load the distributor defaults: ${esc(friendlyError(err))}</p>
      <button class="btn btn--ghost" type="button" data-retry>Try Again</button>`;
    $('[data-retry]', box).addEventListener('click', reload);
  }
  /** Load again from a button, which goes away with the old screen: focus moves on to what took its place. */
  async function reload() {
    const ok = await load();
    if (ok) setStatus(status, 'This is what’s saved now.');
    const next = ok ? $('h2', box) : $('[data-retry]', box);
    if (ok) next.tabIndex = -1;
    if (focusIsHere()) next.focus();
  }

  // ---- What is saved --------------------------------------------------------------------------------------------------
  const target = () => s.draft?.target ?? s.defaults;
  const changes = () => (s.draft ? defaultChanges(s.defaults, s.draft.target) : []);
  const nameOf = (key) => publishers.find((p) => p.key === key)?.name ?? key;
  const ranked = () => {
    const { ranks } = target();
    return s.distributors.filter((d) => d.status === 'active')
      .sort((a, b) => (ranks[a.key] ?? Infinity) - (ranks[b.key] ?? Infinity) || (a.key < b.key ? -1 : 1));
  };
  /** The publishers on the list, by name: those with a default, and those added or put back on no default just now. */
  const publisherRows = () => {
    const set = Object.entries(target().publishers).filter(([, distributor]) => distributor).map(([key]) => key.replace(/:[^:]*$/, ''));
    return [...new Set([...set, ...added])].map((key) => ({ key, name: nameOf(key) })).sort((a, b) => a.name.localeCompare(b.name));
  };
  function reachNow() {
    const state = reachState({ draft: s.draft, reach: s.reach, now: Date.now() });
    return state === 'running' && notStarted?.at === s.reach.started_at ? 'failed' : state;
  }

  // ---- Drawing --------------------------------------------------------------------------------------------------------
  function draw() {
    dropHeld();
    box.innerHTML = `<section class="fold fold--compact fold--static"><div class="fold__head"><h2>Distributors<span class="fold__note">Defaults for every shop</span></h2></div><div class="fold__body">
      ${distributorTable()}
      <h3 class="mt-24">Default Order</h3>
      <p class="admin-hint">Books go to the first distributor on this list that carries them, unless the publisher has its own default below.</p>
      <div data-slot data-edit>${ranked().length ? rankedItems(ranked()) : '<p>No distributor is active.</p>'}</div>
      <h3 class="mt-24">Default Publisher Choices</h3>
      <p class="admin-hint">Issues are titles in Comics; trades are titles in Trades and Omnibuses (collected editions and graphic novels).</p>
      <div data-edit>${publisherTable()}${addPublisher()}</div>
      <div data-bar></div>
      <div class="dist-last">
        <p class="card__meta">${s.last ? `Last changed by ${esc(s.last.by ?? 'Unknown')} on ${esc(fmtDateTime(s.last.at))}` : 'Never changed'}</p>
        ${s.last ? '<button class="btn btn--ghost btn--small" type="button" data-ctl="log">All Changes</button>' : ''}
      </div>
    </div></section>`;
    wire();
    drawBar();
    if (s.draft?.stale) $$('[data-edit] :is(button, select)', box).forEach((n) => (n.disabled = true)); // only Discard helps
  }

  const distributorTable = () => `<div class="admin-table-wrap"><table class="admin-table cards dist-table">
      <thead><tr><th scope="col">Distributor</th><th scope="col">Titles</th><th scope="col">Status</th></tr></thead>
      <tbody>${s.distributors.map((d) => {
        const [pill, label] = STATUS[d.status] ?? ['off', d.status];
        return `<tr>
        <td class="card-title"><strong>${esc(d.name)}</strong></td>
        <td class="card-key card-label">${d.titles.toLocaleString('en-US')}</td>
        <td class="card-wide"><span class="pill pill--${pill}">${esc(label)}</span></td>
      </tr>`;
      }).join('')}</tbody></table></div>`;

  function publisherTable() {
    const rows = publisherRows();
    if (!rows.length) return '<p class="empty">No publisher has a default of its own yet.</p>';
    const options = (format, now) => [
      ['', NO_DEFAULT[format]],
      ...s.distributors.filter((d) => d.status === 'active' || d.key === now).map((d) => [d.key, d.status === 'active' ? d.name : `${d.name} (closed)`]),
    ];
    const menu = (p, format, head) => {
      const now = target().publishers[`${p.key}:${format}`] ?? '';
      return `<td class="card-wide card-label" data-slot>${select(`${format}:${p.key}`, `${p.name}: ${head.toLowerCase()}`, options(format, now), now)}</td>`;
    };
    return `<div class="admin-table-wrap"><table class="admin-table cards dist-table">
      <thead><tr><th scope="col">Publisher</th>${FORMATS.map(([, head]) => `<th scope="col">${head}</th>`).join('')}<th scope="col"><span class="visually-hidden">Actions</span></th></tr></thead>
      <tbody>${rows.map((p) => `<tr>
        <td class="card-title"><strong>${esc(p.name)}</strong></td>
        ${FORMATS.map(([format, head]) => menu(p, format, head)).join('')}
        <td class="card-foot" data-slot><button class="icon-btn icon-btn--remove" type="button" data-ctl="${esc(`remove:${p.key}`)}" aria-label="Remove ${esc(p.name)}" title="Remove">${solidIcon('remove')}</button></td>
      </tr>`).join('')}</tbody></table></div>`;
  }

  function addPublisher() {
    const shown = new Set(publisherRows().map((p) => p.key));
    const id = uid('dist-add');
    return `<div class="field mt-16"><label for="${id}">Add a Publisher</label><div class="dist-add">
        <select id="${id}" data-ctl="add"><option value="">Pick a publisher</option>${publishers.filter((p) => !shown.has(p.key)).map((p) => `<option value="${esc(p.key)}">${esc(p.name)}</option>`).join('')}</select>
        <button class="btn btn--add" type="button" data-ctl="add-go">${solidIcon('add', 18)} Add</button></div></div>`;
  }

  /**
   * The draft's changes, their reach, and what can be done with them. Drawn on its own while a check runs. Its first line
   * ("count") takes focus when a button can't: focus only goes to Discard, which doesn't ask, after a Discard that failed.
   */
  function drawBar() {
    clearTimeout(timer);
    const bar = $('[data-bar]', box);
    if (!s.draft) return void (bar.innerHTML = '');
    const { stale } = s.draft;
    const state = reachNow();
    const list = changes();
    const button = (ctl, label, kind, off = false) => `<button class="btn btn--${kind}" type="button" data-ctl="${ctl}"${off ? ' disabled' : ''}>${label}</button>`;
    const discard = button('discard', 'Discard', 'ghost');
    const check = button('check', state === 'failed' ? 'Try Again' : 'Check Reach', state === 'ready' ? 'ghost' : 'primary', state === 'running');
    const apply = button('apply', 'Apply', state === 'ready' ? 'primary' : 'ghost', state !== 'ready');
    bar.innerHTML = `<section class="draft-bar" aria-label="Changes not applied" data-slot>
      ${stale
        ? '<p class="admin-status admin-status--error" tabindex="-1" data-ctl="count">The defaults changed since this draft was started. Discard it and start again.</p>'
        : `<p class="draft-bar__count" tabindex="-1" data-ctl="count">${changesText(list.length)}</p>
      <ul class="draft-bar__changes">${list.flatMap((c) => changeText(changeAudit(c, publishers), s.distributors)).map((line) => `<li>${esc(line)}</li>`).join('')}</ul>
      ${reachHtml(state)}`}
      <div data-slot><div class="admin-actions">${stale ? discard : check + apply + discard}</div></div>
    </section>`;
    control('check')?.addEventListener('click', checkReach);
    control('apply')?.addEventListener('click', applyDraft);
    control('discard').addEventListener('click', () => act(['discard', 'add'], 'Discarding…', () => rpc('discard_default_draft'), () => {
      added.clear();
      return 'Discarded. Nothing was changed.';
    }));
    // Also while a check that looks unstarted could still answer: the request may have got through without its reply.
    if (!stale && reachState({ draft: s.draft, reach: s.reach, now: Date.now() }) === 'running') timer = setTimeout(poll, POLL_MS);
  }

  function reachHtml(state) {
    if (state === 'none') return '<p class="admin-hint">Check Reach shows what these changes would do in each shop. After that you can apply them.</p>';
    if (state === 'running') return '<p class="admin-hint">Checking every shop. The result shows here when it’s in.</p>';
    if (state === 'failed') return `<p class="admin-status admin-status--error">${esc(notStarted?.at === s.reach.started_at ? notStarted.text : "The check didn't finish.")}</p>`;
    const none = (v) => (v === '' ? '–' : v.toLocaleString('en-US'));
    return `${state === 'old' ? '<p class="admin-status admin-status--error">The reach is more than an hour old. Check Reach again.</p>' : ''}
      <div class="admin-table-wrap"><table class="admin-table cards reach-table" aria-label="Reach">
      <thead><tr><th scope="col">Shop</th><th scope="col">Rule</th><th scope="col">Follows</th><th scope="col" class="center">Titles That Move</th><th scope="col" class="center">Customers</th><th scope="col" class="center">Copies</th></tr></thead>
      <tbody>${s.reach.shops.map((shop) => {
        const r = reachRow(shop);
        return `<tr${shop.ok ? '' : ' class="is-overdue"'}>
        <td class="card-title"><strong>${esc(r.name)}</strong></td>
        <td class="card-label">${shop.ok ? r.rule : '–'}</td>
        <td class="card-wide card-label">${esc(r.follows)}</td>
        ${[r.titles, r.customers, r.copies].map((v) => `<td class="center card-key card-label">${none(v)}</td>`).join('')}
      </tr>`;
      }).join('')}</tbody></table></div>
      <p class="reach-total">${esc(reachTotal(s.reach.shops))}</p>
      <p class="card__meta">Checked ${esc(fmtDateTime(s.reach.at))}</p>`;
  }

  // ---- Waiting for the reach ------------------------------------------------------------------------------------------
  async function poll() {
    if (!pane.isConnected) return; // the screen was left
    let got = null;
    if (!busy && !changeWaiting()) got = await rpc('catalog_defaults').catch(() => null); // one missed look: the next one tells
    if (!pane.isConnected || busy) return; // a save draws the screen, and starts this again, itself
    if (changeWaiting()) return void (timer = setTimeout(poll, POLL_MS)); // drawing would lose the change
    const was = document.activeElement?.dataset?.ctl;
    const before = reachNow();
    const draftIs = (x) => JSON.stringify([x.defaults, x.draft]);
    const changed = got && draftIs(got) !== draftIs(s);
    if (got) s = got;
    if (changed) {
      draw();
      setStatus(status, 'Someone else changed this draft. This is how it is now.');
      return was && focusOn([was, 'check', 'count', 'discard', 'add']);
    }
    const inBar = $('[data-bar]', box).contains(document.activeElement);
    drawBar();
    if (inBar) focusOn([was, 'apply', 'check']);
    const state = reachNow();
    if (state === before) return;
    if (state === 'ready') setStatus(status, 'The reach is in. Look it over before you apply.', 'ok');
    if (state === 'failed') setStatus(status, "The check didn't finish.", 'error');
  }

  // ---- Saving ---------------------------------------------------------------------------------------------------------
  /**
   * Do one thing with the draft and draw what the database says is saved. run: answers with catalog_defaults(); done: what to
   * say after, or { error } when it didn't work after all; ctls: where focus goes, the first one still there;
   * next: the control staff had moved on to, if any.
   */
  const act = (ctls, text, run, done, next) => (lastSave = actNow(ctls, text, run, done, next).catch((err) => console.error(err)));
  async function actNow(ctls, text, run, done, next) {
    busy = true;
    clearTimeout(timer);
    wait(text);
    try {
      s = await run();
    } catch (err) {
      return await failed(ctls, err);
    } finally {
      busy = false;
    }
    const said = done();
    const message = said.error ?? said;
    const kind = said.error ? 'error' : 'ok';
    draw();
    setStatus(status, message, kind);
    // Where the bar shows the reason beside its button, the status line only tells screen readers. The next message replaces it.
    if (said.error && $('[data-bar]', box).textContent.includes(message)) status.innerHTML = `<span class="visually-hidden">${esc(message)}</span>`;
    focusOn([next, ...ctls]);
    if (!pane.offsetParent) toast(`Distributors: ${message}`, kind); // on another tab or screen by now
  }
  /** Read it all again whatever went wrong: a refusal often means the draft changed, and after a timeout only this tells. */
  async function failed(ctls, err) {
    const refused = refusedSave(err);
    try {
      s = await rpc('catalog_defaults');
    } catch (again) {
      return loadFailed(again, refused ? `${friendlyError(err)} ` : 'Your last change may or may not have been saved. ');
    }
    busy = false;
    if (refused) return showError(ctls, friendlyError(err));
    showError(ctls, 'No answer came back, so your change may or may not have been saved. This is what’s saved now. If your change isn’t here, wait a few seconds and check again.', { checkAgain: true });
  }

  /** Save the draft with a new order (`keys`) or other publisher choices. */
  function edit(ctls, { keys = ranked().map((d) => d.key), choices = target().publishers }, next) {
    const p_target = { ranks: activeRanks(keys, target().ranks), publishers: choices };
    act(ctls, 'Saving…', () => rpc('save_default_draft', { p_target, p_version: s.draft?.version ?? null }),
      () => (s.draft ? `Saved as a draft. ${changesText(changes().length)}.` : 'Back to the defaults as they are. Nothing to apply.'), next);
  }

  /** Have the Worker start the job. Answers with why not, or null once it is on its way. */
  async function startJob(version) {
    try {
      const { data } = await sb.auth.getSession();
      const res = await fetch(REACH_URL, {
        method: 'POST',
        headers: { Authorization: `Bearer ${data?.session?.access_token ?? ''}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ version }),
      });
      if (res.ok) return null;
      return (await res.json().catch(() => null))?.error ?? `The check didn’t start (the server answered ${res.status}).`;
    } catch (err) {
      return friendlyError(err);
    }
  }
  function checkReach() {
    // While it runs, focus waits on the count: on Discard, a second Enter would delete the owners' shared draft.
    let text; // why it didn't start
    act(['check', 'count', 'discard'], 'Starting the check…', async () => {
      const version = await rpc('start_default_reach', { p_version: s.draft.version });
      text = await startJob(version);
      const got = await rpc('catalog_defaults');
      notStarted = text && got.reach ? { at: got.reach.started_at, text } : null;
      return got;
    }, () => (text ? { error: text } : 'Checking every shop…'));
  }

  async function applyDraft() {
    const unchecked = uncheckedShops(s.reach.shops);
    const { version } = s.draft;
    if (unchecked && !(await askUnchecked(unchecked))) return;
    act(['apply', 'count', 'discard', 'add'], 'Applying…', () => rpc('apply_default_draft', { p_version: version, p_unchecked_ok: unchecked > 0 }), () => {
      added.clear();
      return 'Applied. Shops get it with their next hourly update.';
    });
  }

  function wire() {
    const on = (ctl, fn) => control(ctl)?.addEventListener('click', fn);
    const order = ranked().map((d) => d.key);
    order.forEach((key, i) => [-1, 1].forEach((by) => on(`move:${key}:${by}`, () => {
      const keys = [...order];
      [keys[i], keys[i + by]] = [keys[i + by], keys[i]];
      edit([`move:${key}:${by}`, `move:${key}:${-by}`], { keys });
    })));
    for (const { key } of publisherRows()) {
      for (const [format] of FORMATS) {
        wireMenu(`${format}:${key}`, (choice, next) => {
          added.add(key); // back on no default, its row stays
          edit([`${format}:${key}`], { choices: withPublisher(target().publishers, key, { [format]: choice || null }) }, next);
        });
      }
      on(`remove:${key}`, () => {
        added.delete(key);
        if (FORMATS.some(([format]) => target().publishers[`${key}:${format}`])) return edit([`remove:${key}`, 'add'], { choices: withPublisher(target().publishers, key, { issues: null, trades: null }) });
        draw(); // it was only on the list
        setStatus(status, `${nameOf(key)} is off the list.`);
        focusOn(['add']);
      });
    }
    on('add-go', () => {
      const key = control('add').value;
      if (!key) {
        setStatus(status, 'Pick a publisher to add.', 'error');
        return control('add').focus();
      }
      added.add(key);
      draw();
      setStatus(status, `${nameOf(key)} is on the list. Pick where its issues or trades come from.`);
      focusOn([`issues:${key}`]);
    });
    on('log', () => showChanges(sb, s.distributors, 'distributor_defaults'));
  }

  load();
}

/** Ask before applying a change whose reach isn't known in every shop. */
function askUnchecked(n) {
  const dialog = openDialog('Apply Anyway?', `<p class="mt-0">${n} ${n === 1 ? 'shop' : 'shops'} couldn't be checked. Apply anyway?</p>
    <div class="admin-actions"><button class="btn btn--primary" type="button" data-go>Apply</button><button class="btn btn--ghost" type="button" data-cancel>Cancel</button></div>`);
  return new Promise((resolve) => {
    let yes = false;
    $('[data-go]', dialog).addEventListener('click', () => {
      yes = true;
      dialog.close();
    });
    $('[data-cancel]', dialog).addEventListener('click', () => dialog.close());
    dialog.addEventListener('close', () => resolve(yes)); // ✕, Cancel and Escape too
  });
}
