// Admin smoke test: mounts every admin screen with a made-up Supabase client and reports the ones that throw,
// log errors, show an error message or leave an uncaught error behind. Open admin/smoke.html (see its text).
// The list of screens is read from the admin menu, so a new screen is picked up automatically.

const OWNER = { user_id: 'u1', name: 'Test Owner', email: 'owner@example.com', is_owner: true, created_at: '2026-01-01T00:00:00Z', last_sign_in_at: '2026-10-01T00:00:00Z' };
const SETTINGS = {
  id: 1, shop_name: 'Test Shop', tagline: 'Tagline', timezone: 'America/New_York', hold_days: 30, max_copies_per_title: 10, show_map: true,
  colors: { primary: '#c8102e', accent: '#ffd100', ink: '#141414', paper: '#fffaf0' }, hours: [], socials: {}, announcement: '',
  pull_list_email_enabled: false, pull_list_email_day: 4, pull_list_email_hour: 9, arrival_email_enabled: false, arrival_email_after_hour: 12, arrival_email_before_hour: 20,
};
const ITEM = { id: 1, title: 'Test Title', issue_number: '1', variant: null, publisher: 'Test Pub', status: 'pre_order', price: 3.99, foc_date: '2026-12-01', release_date: '2026-12-10', cover_url: null, hidden: false, staff_pick: false, featured: false, badges: [], category_id: 1, distributor: 'lunar', sku: 'T1' };
const TABLE_ROWS = {
  categories: [{ id: 1, name: 'Comics', slug: 'comics', sort: 0 }],
  items: [ITEM],
  settings: [SETTINGS],
  locations: [
    { id: 1, name: 'Test Shop', street: '1 Main St', city: 'Town', region: 'KY', postal_code: '40000', phone: '555-0100', hours: [{ days: ['Mo', 'Tu'], open: '11:00', close: '19:00' }], map_embed_url: null, is_default: true },
    { id: 2, name: 'Second Store', street: '2 Oak St', city: 'Village', region: 'KY', postal_code: '40001', phone: null, hours: [], map_embed_url: null, is_default: false },
  ],
  staff_notice: [{ id: 1, notice: '' }],
  trust_settings: [{ id: 1, pickup_pause_enabled: true, verification_enabled: true, unproven_weekly_cap_cents: 4000, warning_days: 7, pause_days: 14, monthly_warning_days: 21, monthly_pause_days: 35, auto_resume_on_pickup: true, reliability_started_at: '2026-11-01' }],
  trust_settings_log: [{ setting: 'verification_enabled', from_value: 'false', to_value: 'true', staff_name: 'Test Owner', created_at: '2026-11-01T15:00:00Z' }],
  staff: [{ user_id: 'u1', name: 'Test Owner', is_owner: true }],
  // The shop's distributors: the rule is on, and it doesn't order from Lunar.
  distributors: [{ key: 'lunar', name: 'Lunar', status: 'active', default_rank: 2 }, { key: 'prh', name: 'PRH', status: 'active', default_rank: 1 }, { key: 'other', name: 'Other', status: 'active', default_rank: null }],
  shop_distributors: [{ distributor: 'lunar', mode: 'ask_in_store', rank: null }],
  distributor_rule: [{ id: 1, enabled: true }],
  // Import → Recent Runs, the Backup Log (the made-up client ignores filters, so every log shows all).
  job_log: [
    { id: 2, job: 'restore', ok: false, message: 'owner@example.com: replace — customers FAILED (violates foreign key)', created_at: '2026-10-02T15:00:00Z' },
    { id: 1, job: 'backup', ok: true, message: 'owner@example.com: 1,234 rows in 20 tables (1.5 MB)', created_at: '2026-10-01T15:00:00Z' },
  ],
  // Notifications → Sent
  news_pushes: [
    { id: 2, title: 'Test Shop', body: 'Testing on my phone', url: '/app', test: true, sent_by_name: 'Test Owner', status: 'sent', error: null, devices: 1, sent: 1, failed: 0, created_at: '2026-11-02T15:00:00Z' },
    { id: 1, title: '20% off trades', body: 'This weekend only.', url: '/news/sale', test: false, sent_by_name: 'Test Owner', status: 'sent', error: null, devices: 143, sent: 141, failed: 2, created_at: '2026-11-01T15:00:00Z' },
  ],
};
const RPC_DATA = {
  // Shop Settings → Distributors: Lunar is off, and DC's trades were moved to PRH.
  distributor_settings: {
    enabled: true,
    distributors: [
      { key: 'prh', name: 'PRH', status: 'active', titles: 4812, mode: 'order', set_mode: null, rank: 1, set_rank: null },
      { key: 'lunar', name: 'Lunar', status: 'active', titles: 3290, mode: 'ask_in_store', set_mode: 'ask_in_store', rank: 2, set_rank: null },
    ],
    publishers: [{ key: 'dc', name: 'DC', spellings: ['DC', 'DC Black Label'], issues: { choice: 'lunar', default: 'lunar', set: false }, trades: { choice: 'prh', default: 'lunar', set: true } }],
    last: { at: '2026-12-01T15:00:00Z', by: 'Test Owner' },
  },
  // The same tab in the master catalog: two changes wait, and their reach is in but for one shop.
  catalog_defaults: {
    distributors: [
      { key: 'prh', name: 'PRH', status: 'active', titles: 4812, default_rank: 1 },
      { key: 'lunar', name: 'Lunar', status: 'active', titles: 3290, default_rank: 2 },
      { key: 'simon', name: 'Simon & Schuster', status: 'coming_soon', titles: 0, default_rank: null },
    ],
    defaults: { ranks: { prh: 1, lunar: 2 }, publishers: { 'dc:issues': 'lunar' } },
    draft: { version: 2, target: { ranks: { prh: 2, lunar: 1 }, publishers: { 'dc:issues': 'lunar', 'dc:trades': 'prh' } }, by: 'Test Owner', at: new Date().toISOString(), stale: false },
    reach: {
      version: 2, at: new Date().toISOString(), started_at: new Date(Date.now() - 60000).toISOString(),
      shops: [{ name: 'Test Shop', ok: true, rule_on: true, reached: [{ what: 'order' }], titles: 412, customers: 23, copies: 61 }, { name: 'Other Shop', ok: false, error: 'timeout' }],
    },
    last: { at: '2026-12-01T15:00:00Z', by: 'Test Owner' },
  },
  distributor_publishers: [{ key: 'dc', name: 'DC', titles: 900 }, { key: 'image', name: 'Image Comics', titles: 400 }],
  distributor_off_preview: { titles: 4812, also: [], also_total: 0, only: 4812, customers: 23, copies: 61, store_copies: 12, last_one: true },
  // Ordering → Can't Order: Lunar is off, so these two can't be ordered.
  staff_cant_order: [
    { item_id: 11, title: 'Starfall Rangers', issue_number: '4', variant: 'Cover A', publisher: 'Test Pub', release_date: '2027-01-14', foc_date: '2026-12-20', distributor: 'lunar', customers: 6, copies: 7, line_ids: [101, 102, 103, 104, 105, 106] },
    { item_id: 12, title: 'Grave Garden Vol. 2', issue_number: null, variant: null, publisher: 'Test Pub', release_date: '2027-02-04', foc_date: null, distributor: 'lunar', customers: 2, copies: 2, line_ids: [107, 108] },
  ],
  is_owner: true,
  push_news_reach: 143,
  staff_list: [OWNER],
  staff_health: { jobs: [{ name: 'flip-item-statuses', schedule: '0 * * * *', active: true, last_start: new Date().toISOString(), last_status: 'succeeded', last_message: '1 row', failed_7d: 0 }], arrival_waiting: 0, http_errors_24h: 0 },
  backup_meta: { tables: [], migration: '1' },
  backup_page: { count: 0, rows: [] },
  media_usage: [],
  // Dashboard and Analytics: reservations in progress, added up by the database.
  staff_line_summary: {
    open_copies: 4, arrived_copies: 2, arrived_orders: 1, overdue_lines: 1,
    by_foc: [{ foc_date: '2026-12-01', copies: 4, orders: 2 }],
    top: [{ copies: 6, item: ITEM }],
    money: { ready: 7.98, coming: 15.96, unpriced_ids: [] },
  },
  // Customers → Unclaimed and the pickup indicator.
  staff_pickup_summary: [{ customer_id: 1, first_name: 'Jane', last_name: 'Smith', name: 'Jane Smith', email: 'jane@example.com', phone: '5550100', account_state: 'approved', unapproved_reason: null, paused_at: '2026-11-10T15:00:00Z', paused_reason: 'auto', pickup_cadence: 'weekly', unclaimed_count: 2, unclaimed_copies: 3, unclaimed_cents: 1248, oldest_received_on: '2026-10-31', oldest_age_days: 16, warning_on: '2026-11-07', pause_on: '2026-11-14', last_pickup_at: '2026-10-30T18:00:00Z' }],
};

/** A Supabase query builder that answers every call with empty (or canned) data. */
function chain(table, single = false, error = null, data = undefined) {
  const state = { single };
  const proxy = new Proxy(function () {}, {
    get(_, key) {
      if (key === 'then') {
        if (data !== undefined) return (resolve) => resolve(error ? { data: null, error } : { data, error: null });
        const rows = TABLE_ROWS[table] ?? [];
        const out = state.single ? rows[0] ?? null : rows;
        return (resolve) => resolve(error ? { data: null, count: null, error } : { data: out, count: rows.length, error: null });
      }
      if (key === 'single' || key === 'maybeSingle') return () => ((state.single = true), proxy);
      return () => proxy;
    },
  });
  return proxy;
}
// ?break=1 makes every database call fail: the test should then report failures (a check that the test itself works).
const BREAK = new URLSearchParams(location.search).has('break');
const boom = { message: 'duplicate key value violates unique constraint "items_upc_idx"', code: '23505' };
const stubClient = () => ({
  from: (table) => (BREAK ? chain('__break__', false, boom) : chain(table)),
  // Like supabase-js, an RPC call is a query builder (.range() etc.) that resolves to its result.
  rpc: (name) => (BREAK ? chain('__break__', false, boom, null) : chain(name, false, null, name in RPC_DATA ? RPC_DATA[name] : [])),
  auth: {
    getUser: async () => ({ data: { user: { id: 'u1', email: 'owner@example.com' } } }),
    getSession: async () => ({ data: { session: { user: { id: 'u1' } } } }),
    updateUser: async () => ({ error: null }),
  },
  storage: { from: () => ({ list: async () => ({ data: [], error: null }), getPublicUrl: (p) => ({ data: { publicUrl: `https://example.com/${p}` } }), remove: async () => ({ error: null }), upload: async () => ({ error: null }) }) },
  functions: { invoke: async () => ({ data: {}, error: null }) },
  // Realtime (the Chat screen listens for new messages): a channel that never sends anything.
  channel: () => {
    const ch = { on: () => ch, subscribe: () => ch, unsubscribe: async () => 'ok' };
    return ch;
  },
  removeChannel: async () => 'ok',
});

/** More to open on a screen than what it starts with. */
const OPEN_MORE = {
  // Ordering's Can't Order tab, with its two titles
  reservations: async (el) => {
    el.querySelector('[data-view="cantorder"]').click();
    await new Promise((r) => setTimeout(r, 200));
    const rows = el.querySelectorAll('[data-cant] tbody tr').length;
    if (rows !== 2) throw new Error(`Can't Order shows ${rows} titles, not 2`);
  },
  // Its Distributors tab, and the dialog for turning one off
  settings: async (el) => {
    el.querySelector('[data-tab="distributors"]').click();
    await new Promise((r) => setTimeout(r, 200));
    const menu = el.querySelector('[data-ctl="mode:prh"]');
    stage.hidden = false; // the dialog only opens while its tab shows
    menu.dispatchEvent(new Event('pointerdown')); // picked with a pointer: a change made with keys waits
    menu.value = 'hide';
    menu.dispatchEvent(new Event('change'));
    await new Promise((r) => setTimeout(r, 200));
    const dialog = document.querySelector('dialog[open]');
    stage.hidden = true;
    if (!dialog) throw new Error('turning a distributor off did not ask first');
    dialog.close();
    // The master catalog's version of the tab, and the question before applying with a shop unchecked
    const pane = document.createElement('div');
    el.append(pane);
    const { mountCatalogDefaults } = await import('./sections/catalog-defaults.js');
    const sb = stubClient();
    const refuse = (message) => () => chain('', false, { code: 'P0001', message }, null);
    const answers = { apply_default_draft: refuse('Check Reach first.') }; // what this tab's client says instead of RPC_DATA
    const { rpc } = sb;
    sb.rpc = (name, args) => (!BREAK && answers[name] ? answers[name]() : rpc(name, args));
    const ctl = (name) => pane.querySelector(`[data-ctl="${name}"]`);
    mountCatalogDefaults(pane, { sb });
    await new Promise((r) => setTimeout(r, 200));
    const waiting = pane.querySelectorAll('.draft-bar__changes li').length;
    if (waiting !== 2) throw new Error(`the catalog's defaults show ${waiting} changes waiting, not 2`);
    const { fetch: realFetch, setTimeout: realTimeout } = window;
    const now = RPC_DATA.catalog_defaults;
    const said = (change) => (answers.catalog_defaults = () => chain('', false, null, { ...now, ...change }));
    const settle = () => new Promise((r) => realTimeout(r, 200));
    const focusIs = (name, after) => {
      if (document.activeElement !== ctl(name)) throw new Error(`focus after ${after} is on ${document.activeElement.dataset.ctl ?? 'nothing'}, not ${name}`);
    };
    const errorBy = (name) => {
      if (!ctl(name).closest('[data-slot]').querySelector('.dist-error')) throw new Error(`a refused ${name} did not show why beside its button`);
    };
    const refusedApply = async () => {
      ctl('apply').click();
      const ask = document.querySelector('dialog[open]');
      if (!ask) throw new Error('applying with a shop unchecked did not ask first');
      const closed = new Promise((r) => ask.addEventListener('close', r)); // can come most of a second after the click
      ask.querySelector('[data-go]').click();
      await closed;
      await settle();
      errorBy('apply');
    };
    stage.hidden = false; // focus only moves to what shows
    try {
      await refusedApply();
      focusIs('apply', 'a refused Apply');
      // Focus never moves to Discard by itself: it deletes the draft without asking. Here the reach went old, so Apply is off.
      const old = { reach: { ...now.reach, at: new Date(Date.now() - 2 * 3600e3).toISOString(), started_at: new Date(Date.now() - 3 * 3600e3).toISOString() } };
      said(old);
      await refusedApply();
      if (!ctl('apply').disabled) throw new Error('Apply still works with an old reach');
      focusIs('count', 'a refused Apply that is off now');
      // The defaults changed meanwhile: only Discard is left
      answers.start_default_reach = refuse('The defaults changed since this draft was started. Discard it and start again.');
      said({ draft: { ...now.draft, stale: true } });
      ctl('check').click();
      await settle();
      focusIs('count', 'Check Reach on a stale draft');
      // Discard itself refused
      answers.discard_default_draft = refuse('Owners only.');
      said(old);
      ctl('discard').click();
      await settle();
      errorBy('discard');
      focusIs('discard', 'a refused Discard');
      // A check that has started, then its next look, made now instead of in 10 seconds, finding someone else's draft
      const running = { reach: { version: null, at: null, started_at: new Date().toISOString(), shops: null } };
      let look;
      window.setTimeout = (fn, ms, ...args) => (ms === 10000 ? void (look = fn) : realTimeout(fn, ms, ...args));
      // A check that doesn't start: its bar shows why, so the status line says it only to screen readers
      const why = 'GitHub didn’t start the check (503).';
      const line = pane.querySelector('.dist-status');
      const toasts = () => [...document.querySelectorAll('#toasts .toast--error')].filter((t) => t.textContent === `Distributors: ${why}`).length;
      window.fetch = async () => new Response(JSON.stringify({ error: why }), { status: 502 });
      answers.start_default_reach = () => chain('', false, null, 2);
      said(running);
      ctl('check').click();
      await settle();
      if (!pane.querySelector('.draft-bar').textContent.includes(why)) throw new Error('a check that did not start did not show why beside its button');
      if (line.textContent !== why || !line.classList.contains('admin-status--error')) throw new Error(`a check that did not start left “${line.textContent}” in the status line, not why as an error`);
      if (line.firstElementChild?.className !== 'visually-hidden') throw new Error('why a check did not start shows twice');
      if (toasts()) throw new Error('why a check did not start came up as a toast with its tab showing');
      focusIs('check', 'a check that did not start');
      // The same in a fresh copy of the tab: answer is what the database says after it, leave what happens while it waits
      const checkIn = async (answer, leave) => {
        const tab = document.createElement('div');
        el.append(tab);
        said({});
        mountCatalogDefaults(tab, { sb });
        await settle();
        said(answer);
        tab.querySelector('[data-ctl="check"]').click();
        leave?.(tab);
        await settle();
        tab.remove();
        return tab.querySelector('.dist-status');
      };
      // Someone else discarded the draft meanwhile: there is no bar to show why, so the status line does
      const alone = await checkIn({ draft: null, reach: null });
      if (alone.textContent !== why || alone.firstElementChild) throw new Error('why a check did not start does not show once its draft is gone');
      // The owner is on another tab by the time the answer is in: a toast says why
      await checkIn(running, (tab) => (tab.hidden = true));
      if (toasts() !== 1) throw new Error('a check that did not start did not say why in a toast on another tab');
      window.fetch = async () => new Response('{"started":true}', { status: 202 });
      answers.start_default_reach = () => chain('', false, null, 2);
      said(running);
      ctl('check').click();
      await settle();
      if (!ctl('check').disabled || !look) throw new Error('Check Reach did not show the check running');
      focusIs('count', 'Check Reach');
      ctl('remove:dc').focus();
      said({ ...running, draft: { ...now.draft, version: 3, target: { ...now.draft.target, publishers: {} } } });
      await look();
      focusIs('count', 'someone else changed the draft');
    } finally {
      Object.assign(window, { fetch: realFetch, setTimeout: realTimeout });
      document.querySelector('dialog[open]')?.close();
      stage.hidden = true;
    }
  },
};

/** Checks that aren't a screen from the menu. */
const ALSO = {
  // The notes above the header about Pullwise default changes
  'change notes': async (el) => {
    const { mountChangeNotes } = await import('./change-notes.js');
    const notes = [
      { id: 8, reached: [{ what: 'trades', publisher: 'dc', from: null, to: 'prh' }], publishers: [{ key: 'dc', name: 'DC' }], effective: { order: ['prh', 'lunar'], 'dc:trades': 'prh' } },
      { id: 7, reached: [{ what: 'order', from: ['lunar', 'prh'], to: ['prh', 'lunar'] }], publishers: [], effective: { order: ['prh', 'lunar'] } },
    ];
    const sb = stubClient();
    const { rpc } = sb;
    const dismissed = [];
    let refuse = false;
    sb.rpc = (name, args) => {
      if (name !== 'dismiss_default_change') return rpc(name, args);
      if (refuse) return chain('', false, { code: '42501', message: 'Staff only.' }, null);
      dismissed.push(args.p_change);
      return chain('', false, null, null);
    };
    const settle = () => new Promise((r) => setTimeout(r, 100));
    const expect = (ok, problem) => {
      if (!ok) throw new Error(problem);
    };
    const shown = () => [...box.querySelectorAll('.admin-notice--change')];
    const link = () => box.querySelector('a[href="#settings/distributors"]');
    const box = document.createElement('div');
    el.append('Notes', box);

    await mountChangeNotes(box, { sb, isOwner: true, notes: undefined });
    expect(!box.childElementCount, 'a database without notes yet shows something');
    await mountChangeNotes(box, { sb, isOwner: false, notes });
    expect(shown().length === 2 && !link(), 'other staff should see both notes, without the link');
    let emptied = 0;
    await mountChangeNotes(box, { sb, isOwner: true, notes, onEmpty: () => emptied++ });
    expect(link()?.textContent === 'Review Distributor Settings', 'an owner gets no link to the settings');
    const said = shown().map((n) => n.querySelector('p').textContent);
    expect(said[0] === 'Pullwise changed the default for DC trades to PRH; your DC trades now go to PRH.', `the first note says: ${said[0]}`);
    expect(said[1] === 'Pullwise changed the default order: PRH now comes before Lunar.', `the second note says: ${said[1]}`);

    stage.hidden = false; // focus only moves to what shows
    try {
      const dismiss = () => {
        const button = shown()[0].querySelector('button');
        button.focus();
        button.click();
        return settle();
      };
      refuse = true;
      await dismiss();
      const error = shown()[0].querySelector('[role="alert"]');
      expect(shown().length === 2 && error.textContent.startsWith('Not dismissed: ') && error.parentElement.contains(document.activeElement), 'a refused Dismiss should keep the note, say why beside it and keep the focus');
      refuse = false;
      await dismiss();
      expect(shown().length === 1 && dismissed.join() === '8', 'Dismiss did not remove its note');
      expect(document.activeElement === shown()[0].querySelector('button'), 'the focus did not go to the next note');
      await dismiss();
      expect(!shown().length && dismissed.join() === '8,7' && emptied === 1, 'the last Dismiss did not leave the box empty');
    } finally {
      stage.hidden = true;
    }
  },
  // What only the master catalog has is in its guides and its Help search, and in no shop's
  'help in a shop and the catalog': async (el) => {
    const { mount } = await import('./sections/help.js');
    const wait = (ms) => new Promise((r) => setTimeout(r, ms));
    const GUIDES = [ // topic, the section's heading, words from it that the guide has nowhere else, a heading every shop keeps
      ['settings', 'Default Changes (Master Catalog)', 'discard deletes', 'When Pullwise Changes a Default'],
      ['import', 'Left Out (Master Catalog)', 'retailer bundles', 'Always Skip'],
    ];
    for (const isCatalog of [false, true]) {
      const where = isCatalog ? 'the catalog' : 'a shop';
      for (const [arg, heading, words, kept] of GUIDES) {
        await mount(el, { isOwner: true, arg, isCatalog });
        const headings = [...el.querySelectorAll('.help-article :is(h2, h3)')].map((h) => h.textContent);
        const text = el.querySelector('.help-article').textContent;
        if (headings.includes(heading) !== isCatalog || text.toLowerCase().includes(words) !== isCatalog) throw new Error(`in ${where}, the ${arg} guide ${isCatalog ? 'lacks' : 'shows'} "${heading}"`);
        if (!headings.includes(kept)) throw new Error(`in ${where}, the ${arg} guide lost "${kept}"`);
        if (text.includes(':::')) throw new Error(`in ${where}, the ${arg} guide shows a mark`);
        await mount(el, { isOwner: true, isCatalog });
        const search = el.querySelector('input[type="search"]');
        search.value = words;
        search.dispatchEvent(new Event('input', { bubbles: true }));
        await wait(600); // it waits for the typing to stop, then reads every guide
        if (el.querySelector(`[data-topic="${arg}"]`).hidden === isCatalog) throw new Error(`in ${where}, searching for "${words}" ${isCatalog ? 'misses' : 'finds'} the ${arg} guide`);
      }
    }
  },
  // The address a note links to
  'settings/distributors': async (el) => {
    sessionStorage.setItem('admin-settings-tab', 'shop'); // the tab left open last
    const { mount } = await import('./sections/settings.js');
    await mount(el, { sb: stubClient(), isOwner: true, arg: 'distributors' });
    await new Promise((r) => setTimeout(r, 400));
    const tab = el.querySelector('[data-tab][aria-selected="true"]').dataset.tab;
    if (tab !== 'distributors' || !el.querySelector('[data-tabpane="distributors"] [data-ctl="mode:prh"]')) throw new Error(`it opens the ${tab} tab`);
  },
};

const results = document.getElementById('results');
const stage = document.getElementById('stage');
const row = (name, ok, details) => results.insertAdjacentHTML('beforeend', `<tr><td>${name}</td><td>${ok ? '✓ passed' : '<strong class="form-error">✗ FAILED</strong>'}</td><td>${String(details).replace(/</g, '&lt;')}</td></tr>`);

async function main() {
  const html = await (await fetch('./index.html')).text();
  const sections = [...html.matchAll(/<a href="#([a-z]+)"/g)].map((m) => m[1]);
  if (!sections.length) throw new Error('Could not read the admin menu from index.html');
  let failed = 0;
  const check = async (name, run) => {
    const problems = [];
    const onError = (e) => problems.push(`uncaught: ${e.message ?? e.reason?.message ?? e.reason ?? e}`);
    const realConsoleError = console.error;
    console.error = (...a) => (problems.push(`console.error: ${a.map(String).join(' ').slice(0, 160)}`), realConsoleError.apply(console, a));
    window.addEventListener('error', onError);
    window.addEventListener('unhandledrejection', onError);
    const el = document.createElement('div');
    stage.append(el);
    try {
      await run(el);
      const shown = [...el.querySelectorAll('.form-error')].map((n) => n.textContent.trim()).filter(Boolean);
      if (shown.length) problems.push(`error shown on screen: ${shown[0].slice(0, 160)}`);
      if (!el.textContent.trim()) problems.push('screen is empty');
    } catch (err) {
      problems.push(`threw: ${err.message}`);
    }
    window.removeEventListener('error', onError);
    window.removeEventListener('unhandledrejection', onError);
    console.error = realConsoleError;
    el.remove();
    if (problems.length) failed++;
    row(name, !problems.length, problems.join(' | ') || 'opened');
  };
  for (const name of sections) {
    await check(name, async (el) => {
      const module = await import(`./sections/${name}.js`);
      await module.mount(el, { sb: stubClient(), isOwner: true });
      await new Promise((r) => setTimeout(r, 400)); // let the screen's own loading finish
      await OPEN_MORE[name]?.(el);
    });
  }
  for (const [name, run] of Object.entries(ALSO)) await check(name, run);
  const total = sections.length + Object.keys(ALSO).length;
  const summary = document.getElementById('summary');
  summary.textContent = failed ? `${failed} of ${total} checks failed.` : `All ${total} checks passed.`;
  summary.className = `admin-status ${failed ? 'form-error' : ''}`;
  document.title = `SMOKE ${failed ? 'FAIL' : 'PASS'}: ${total - failed}/${total}`;
}
main().catch((err) => {
  document.getElementById('summary').textContent = `Smoke test could not run: ${err.message}`;
  document.title = 'SMOKE FAIL';
});
