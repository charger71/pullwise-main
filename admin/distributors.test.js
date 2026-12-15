// Run: node admin/distributors.test.js
import assert from 'node:assert/strict';
import { arrangeDistributors, cantOrderQuestion, changeText, heldCount, markedText, distributorName, loadDistributors, lastOneText, menuChange, menuKey, MODE_LABELS, modeOptions, offSummary, orderReason, publisherOptions, refusedSave, savedText, shelfMarkedText, shelfOrderQuestion, storeOrderChoices } from './distributors.js';

const LUNAR = { key: 'lunar', name: 'Lunar', status: 'active', default_rank: 2 };
const PRH = { key: 'prh', name: 'PRH', status: 'active', default_rank: 1 };
const OTHER = { key: 'other', name: 'Other', status: 'active', default_rank: null };
const SANDS = { key: 'sands', name: 'Sands & Co', status: 'active', default_rank: 3 };
const ROWS = [OTHER, LUNAR, PRH];
const keys = (list) => list.map((d) => d.key);
const used = (list) => keys(list.filter((d) => d.used));

// Rule off: Lunar, PRH, the rest by name, Other last, whatever the ranks and the shop's choices say. Every active one is used.
{
  assert.deepEqual(keys(arrangeDistributors(ROWS, [], false)), ['lunar', 'prh', 'other']);
  const zeta = { key: 'a-zeta', name: 'Zeta', status: 'active', default_rank: 1 };
  const list = arrangeDistributors([zeta, ...ROWS, SANDS], [{ distributor: 'lunar', mode: 'hide', rank: 9 }], false);
  assert.deepEqual(keys(list), ['lunar', 'prh', 'sands', 'a-zeta', 'other']);
  assert.deepEqual(used(list), ['lunar', 'prh', 'sands', 'a-zeta', 'other'], 'choices do nothing while the rule is off');
}

// Rule on: by rank (the shop's, else the default), then default rank, then key. No rank comes after every rank, Other last.
{
  assert.deepEqual(keys(arrangeDistributors(ROWS, [], true)), ['prh', 'lunar', 'other']);
  assert.deepEqual(keys(arrangeDistributors(ROWS, [{ distributor: 'lunar', mode: null, rank: 1 }, { distributor: 'prh', mode: null, rank: 2 }], true)), ['lunar', 'prh', 'other']);
  assert.deepEqual(keys(arrangeDistributors(ROWS, [{ distributor: 'lunar', mode: null, rank: 1 }], true)), ['prh', 'lunar', 'other'], 'the same rank: the default decides');
  const unranked = ['b', 'a'].map((key) => ({ key, name: key, status: 'active', default_rank: null }));
  assert.deepEqual(keys(arrangeDistributors([...unranked, ...ROWS], [], true)), ['prh', 'lunar', 'a', 'b', 'other']);
  assert.deepEqual(keys(arrangeDistributors(ROWS, [{ distributor: 'other', mode: null, rank: 0 }], true)).at(-1), 'other');
}

// Used: the shop orders from them and they are open. Other always is.
{
  for (const mode of ['hide', 'ask_in_store']) {
    const list = arrangeDistributors(ROWS, [{ distributor: 'lunar', mode, rank: null }, { distributor: 'other', mode, rank: null }], true);
    const lunar = list.find((d) => d.key === 'lunar');
    assert.equal(lunar.used, false, mode);
    assert.equal(lunar.mode, mode);
    assert.deepEqual(used(list), ['prh', 'other'], mode);
  }
  for (const status of ['coming_soon', 'closed']) {
    for (const enabled of [true, false]) {
      assert.deepEqual(used(arrangeDistributors([...ROWS, { ...SANDS, status }], [{ distributor: 'sands', mode: 'order', rank: 1 }], enabled)).includes('sands'), false, `${status}, rule ${enabled}`);
    }
  }
  assert.deepEqual(arrangeDistributors([{ ...SANDS, status: 'closed' }, LUNAR], [], true), [
    { key: 'lunar', name: 'Lunar', status: 'active', mode: 'order', rank: 2, used: true },
    { key: 'sands', name: 'Sands & Co', status: 'closed', mode: 'ask_in_store', rank: 3, used: false },
  ], 'without a choice of the shop: the default mode and rank');
}

// Names
{
  const list = arrangeDistributors([...ROWS, SANDS], [], true);
  assert.equal(distributorName(list, 'sands'), 'Sands & Co');
  assert.equal(distributorName(list, 'prh'), 'PRH');
  for (const key of [null, undefined, '', 'gone']) assert.equal(distributorName(list, key), 'Unassigned');
}

// Store Order's choices: the used ones, then those turned off with titles still being ordered, then Other.
{
  const TODAY = '2026-12-14';
  const off = (...off) => arrangeDistributors([...ROWS, SANDS], off.map((distributor) => ({ distributor, mode: 'hide', rank: null })), true);
  const sent = [{ foc_date: '2026-12-14', all_titles: 1 }]; // a cutoff today is still open
  const choices = (list, cutoffs, remembered) => {
    const { dists, pick } = storeOrderChoices(list, new Map(Object.entries(cutoffs)), { today: TODAY, remembered });
    return `${keys(dists).join()} > ${pick}`;
  };
  assert.equal(choices(off(), {}), 'prh,lunar,sands,other > prh', 'all used');
  assert.equal(choices(off('lunar'), { lunar: sent }), 'prh,sands,lunar,other > prh', 'turned off with a sent title: offered, after the used ones');
  assert.equal(choices(off('lunar'), { lunar: [{ foc_date: '2026-12-20', all_titles: 0 }] }), 'prh,sands,other > prh', 'only waiting titles');
  assert.equal(choices(off('lunar'), { lunar: [{ foc_date: '2026-12-13', all_titles: 4 }, { foc_date: null, all_titles: 2 }] }), 'prh,sands,other > prh', 'no upcoming cutoff');
  assert.equal(choices(off('lunar'), { lunar: [] }), 'prh,sands,other > prh', 'nothing left');
  assert.equal(choices(off('prh', 'lunar'), { lunar: sent, prh: sent }), 'sands,prh,lunar,other > sands', 'several: in the shop\'s order, and never the first pick');
  assert.equal(choices(off('prh', 'lunar', 'sands'), { lunar: sent }), 'lunar,other > other', 'none but Other is used: it opens there');
  assert.equal(choices(off('lunar'), { lunar: sent }, 'lunar'), 'prh,sands,lunar,other > lunar', 'remembered and still offered: kept');
  assert.equal(choices(off('lunar'), { lunar: [] }, 'lunar'), 'prh,sands,other > prh', 'remembered and not offered any more');
  assert.equal(choices(off(), {}, 'sands'), 'prh,lunar,sands,other > sands');
  assert.equal(storeOrderChoices([], new Map(), { today: TODAY }).pick, undefined, 'no distributors at all');
}

// Reading them: the three tables, and an error of any of them is thrown.
{
  const client = (failing) => ({
    from: (table) => {
      const data = { distributors: ROWS, shop_distributors: [{ distributor: 'lunar', mode: 'hide', rank: null }], distributor_rule: { enabled: true } }[table];
      const q = Promise.resolve(table === failing ? { data: null, error: { message: 'Failed to fetch' } } : { data, error: null });
      return Object.assign(q, { select: () => q, eq: () => q, maybeSingle: () => q });
    },
  });
  const got = await loadDistributors(client());
  assert.equal(got.enabled, true);
  assert.deepEqual(used(got.list), ['prh', 'other']);
  for (const table of ['distributors', 'shop_distributors', 'distributor_rule']) await assert.rejects(loadDistributors(client(table)), /Couldn’t reach the server/, table);
}

// A row of the settings' history in words. The rows are as 20270513000000_distributor_settings.sql writes them.
{
  const change = (key, label, changed) => changeText({ summary: [{ key, label, changed }] }, [LUNAR, PRH, SANDS]);
  assert.deepEqual(MODE_LABELS, { order: 'We order from them', ask_in_store: 'Show, ask in store', hide: 'Don’t show' });
  assert.deepEqual(change('lunar', 'Lunar', { mode: { from: 'default:order', to: 'ask_in_store' } }), ['Lunar: We order from them (default) → Show, ask in store']);
  assert.deepEqual(change('lunar', 'Lunar', { mode: { from: 'hide', to: 'default:ask_in_store' } }), ['Lunar: Don’t show → Show, ask in store (default)']);
  assert.deepEqual(change('order', 'Order', { rank: { from: 'default:prh,lunar', to: 'lunar,prh' } }), ['Order: PRH, Lunar (default) → Lunar, PRH']);
  assert.deepEqual(change('order', 'Order', { rank: { from: 'sands', to: 'default:' } }), ['Order: Sands & Co → None (default)'], 'no distributor to order from');
  assert.deepEqual(change('dc', 'DC', { trades: { from: 'default:lunar', to: 'prh' } }), ['DC trades: Lunar (default) → PRH']);
  assert.deepEqual(change('dc', 'DC', { trades: { from: 'ranked', to: 'default:issues' } }), ['DC trades: First in the list → Same as issues (default)']);
  assert.deepEqual(change('image', 'Image Comics', { issues: { from: 'default:ranked', to: 'lunar' } }), ['Image Comics issues: First in the list (default) → Lunar']);

  // What this version doesn't know still reads as something.
  assert.deepEqual(change('lunar', 'Lunar', { mode: { from: 'later', to: 'default:constructor' } }), ['Lunar: later → constructor (default)']);
  assert.deepEqual(change('gone', null, { issues: { from: 'gone-co', to: 'prh' } }), ['gone issues: gone-co → PRH']);
  assert.deepEqual(change('lunar', 'Lunar', { account_no: { from: null, to: 12 } }), ['Lunar account no: Not set → 12']);
  assert.deepEqual(change('lunar', 'Lunar', { mode: null }), ['Lunar: Not set → Not set']);
  assert.deepEqual(changeText({ summary: [{ key: 'lunar', label: 'Lunar' }, 'x', null] }), ['Lunar: changed', 'Settings changed', 'Settings changed']);
  for (const row of [{}, { summary: null }, { summary: [] }, { summary: { a: 1 } }]) assert.deepEqual(changeText(row), ['Settings changed']);
  assert.deepEqual(changeText({ summary: [{ key: 'prh', label: 'PRH', changed: { mode: { from: 'order', to: 'hide' } } }, { key: 'dc', label: 'DC', changed: { issues: { from: 'lunar', to: 'prh' }, trades: { from: 'lunar', to: 'prh' } } }] }),
    ['PRH: We order from them → Don’t show', 'DC issues: lunar → prh', 'DC trades: lunar → prh'], 'one line per change; a key without a name is shown as it is');
}

// What turning a distributor off does, line by line
{
  const preview = { titles: 3290, also: [{ name: 'PRH', titles: 412 }], also_total: 412, only: 2878, customers: 23, copies: 61, store_copies: 12, last_one: false };
  const lines = [
    ['Lunar titles', '3,290'],
    ['Also at PRH', '412 stay orderable through PRH'],
    ['Lunar only', '2,878 can no longer be added or followed'],
    ['Already reserved', '23 customers, 61 copies on Lunar-only titles'],
    ['Store copies', '12 already entered won’t be ordered'],
  ];
  assert.deepEqual(offSummary(preview, 'Lunar'), lines);
  assert.deepEqual(offSummary({ ...preview, customers: 0, copies: 0, store_copies: 0 }, 'Lunar'), lines.slice(0, 3), 'nothing reserved or entered');
  assert.deepEqual(offSummary({ ...preview, titles: 1, also: [{ name: 'PRH', titles: 1 }], customers: 1, copies: 1, store_copies: 1 }, 'Lunar').map(([, text]) => text),
    ['1', '1 stays orderable through PRH', '2,878 can no longer be added or followed', '1 customer, 1 copy on Lunar-only titles', '1 already entered won’t be ordered']);
  assert.deepEqual(offSummary({ ...preview, also: [{ name: 'PRH', titles: 400 }, { name: 'Sands & Co', titles: 20 }] }, 'Lunar').slice(1, 3),
    [['Also at PRH', '400 stay orderable through PRH'], ['Also at Sands & Co', '20 stay orderable through Sands & Co']]);
  assert.deepEqual(offSummary({ ...preview, also: [], only: 0 }, 'Lunar')[1], ['Lunar only', '0 can no longer be added or followed']);
  // Already off: nothing stops now
  assert.deepEqual(offSummary(preview, 'Lunar', { alreadyOff: true })[2], ['Lunar only', '2,878 can’t be added or followed']);
}

// Turning off the last distributor the shop orders from: only those it could order from are named, the one turned off first.
{
  const CLOSED = { key: 'cosmo', name: 'Cosmo', status: 'closed' };
  const SOON = { key: 'comet', name: 'Comet', status: 'coming_soon' };
  const text = (names) => `You won’t be ordering from any distributor. Customers can’t reserve any ${names} title online.`;
  assert.equal(lastOneText(LUNAR, [PRH, LUNAR, CLOSED, SOON]), text('Lunar or PRH'), 'a closed or coming distributor isn’t named');
  assert.equal(lastOneText(PRH, [PRH, LUNAR, CLOSED]), text('PRH or Lunar'));
  assert.equal(lastOneText(LUNAR, [LUNAR, CLOSED]), text('Lunar'));
  assert.equal(lastOneText(LUNAR, [LUNAR, PRH, SANDS]), text('Lunar, PRH or Sands & Co'));
}

// The Distributors tab's menus: [value, label], the default first. The saved choice is always one of them.
{
  const order = ['order', 'We order from them'], ask = ['ask_in_store', 'Show, ask in store'], hide = ['hide', 'Don’t show'];
  assert.deepEqual(modeOptions({ status: 'active', set_mode: null }), [['', 'Default: We order from them'], order, ask, hide]);
  assert.deepEqual(modeOptions({ status: 'closed', set_mode: 'hide' }), [['', 'Default: Show, ask in store'], ask, hide], 'a closed one can’t be ordered from');
  assert.deepEqual(modeOptions({ status: 'closed', set_mode: 'order' }), [['', 'Default: Show, ask in store'], ['order', 'We order from them (closed)'], ask, hide], 'unless that is what is saved');

  const dists = [{ key: 'prh', name: 'PRH', mode: 'order' }, { key: 'lunar', name: 'Lunar', mode: 'hide' }, { key: 'sands', name: 'Sands & Co', mode: 'order' }];
  const rest = [['ranked', 'First in my list above'], ['prh', 'PRH'], ['sands', 'Sands & Co']];
  assert.deepEqual(publisherOptions({ choice: 'prh', default: 'prh', set: false }, dists), [['default', 'Default: PRH'], ...rest]);
  assert.deepEqual(publisherOptions({ choice: 'issues', default: 'issues', set: false }, dists), [['default', 'Default: Same as issues'], ...rest]);
  assert.deepEqual(publisherOptions({ choice: 'ranked', default: 'ranked', set: true }, dists), [['default', 'Default: First in my list above'], ...rest]);
  assert.deepEqual(publisherOptions({ choice: 'lunar', default: 'lunar', set: false }, dists), [['default', 'Default: Lunar (not used)'], ...rest]);
  assert.deepEqual(publisherOptions({ choice: 'lunar', default: 'prh', set: true }, dists), [['default', 'Default: PRH'], ...rest, ['lunar', 'Lunar (not used)']]);
}

// After a save
{
  assert.equal(savedText(0), 'Saved.');
  assert.equal(savedText(1), 'Saved. 1 title moved to another distributor.');
  assert.equal(savedText(1412), 'Saved. 1,412 titles moved to another distributor.');
  // The database answered, so nothing was saved
  for (const code of ['P0001', '42501', '57014', '40P01', 'PGRST202']) assert.equal(refusedSave({ code }), true, code);
  // No answer from it: the save may have gone through
  for (const code of [undefined, null, '', '504', '08006', 'EPIPE', 'ECONNRESET']) assert.equal(refusedSave({ code }), false, String(code));
}

// A menu that saves at once: a pick from the open menu saves; keys on the closed one, passing options on the way, wait.
{
  assert.equal(menuChange({ value: 'prh', saved: 'default', picked: true }), 'save');
  assert.equal(menuChange({ value: 'prh', saved: 'default', picked: false }), 'hold', 'by keys, or no telling how');
  assert.equal(menuChange({ value: 'default', saved: 'default', picked: false }), 'drop', 'back on what is saved');
  assert.equal(menuChange({ value: 'default', saved: 'default', picked: true }), 'drop');
  assert.equal(menuChange({ value: '', saved: '', picked: true }), 'drop', 'the default mode is an empty value');

  assert.equal(menuKey('Enter', { held: true, open: false }), 'save');
  assert.equal(menuKey('Escape', { held: true, open: false }), 'drop');
  for (const key of ['ArrowDown', 'Tab', 'p', ' ']) assert.equal(menuKey(key, { held: true, open: false }), null, key);
  for (const key of ['Enter', 'Escape']) {
    assert.equal(menuKey(key, { held: false, open: false }), null, `${key} with nothing waiting`);
    assert.equal(menuKey(key, { held: true, open: true }), null, `${key} belongs to the open menu`);
  }
}

// Ordering → Can't Order and Re-order: copies got another way
{
  assert.equal(cantOrderQuestion(7, 'Starfall Rangers #4'), 'Mark 7 copies of Starfall Rangers #4 as ordered? Do this once you’ve ordered them another way.');
  assert.equal(cantOrderQuestion(1, 'Moonlit Bureau #1 · Cover B'), 'Mark 1 copy of Moonlit Bureau #1 · Cover B as ordered? Do this once you’ve ordered them another way.');
  assert.equal(shelfOrderQuestion(2, 'Grave Garden Vol. 2'), 'Mark 2 shelf copies of Grave Garden Vol. 2 as ordered? Do this once you’ve ordered them another way.');
  assert.equal(shelfOrderQuestion(1, 'Grave Garden Vol. 2'), 'Mark 1 shelf copy of Grave Garden Vol. 2 as ordered? Do this once you’ve ordered them another way.');

  // Re-order's shelf Mark Ordered: only the copies staff confirmed; fewer when some changed meanwhile.
  assert.equal(shelfMarkedText(2, 2, 'Grave Garden Vol. 2'), 'Grave Garden Vol. 2: 2 shelf copies marked ordered.');
  assert.equal(shelfMarkedText(1, 1, 'Grave Garden Vol. 2'), 'Grave Garden Vol. 2: 1 shelf copy marked ordered.');
  assert.equal(shelfMarkedText(3, 1, 'Grave Garden Vol. 2'), 'Grave Garden Vol. 2: 1 of 3 shelf copies marked ordered. The others changed meanwhile and were left alone.');
  assert.equal(shelfMarkedText(2, 0, 'Grave Garden Vol. 2'), 'Grave Garden Vol. 2: 0 of 2 shelf copies marked ordered. They changed meanwhile and were left alone.');

  // After Mark Ordered, from the lines as they are now: copies, not lines.
  const line = (quantity, status) => ({ quantity, status });
  assert.equal(markedText([line(2, 'ordered'), line(5, 'ordered')]), '7 copies marked ordered.');
  assert.equal(markedText([line(1, 'ordered')]), '1 copy marked ordered.');
  assert.equal(markedText([line(3, 'ordered'), line(2, 'ordered'), line(2, 'open')]), '5 marked. 2 are on hold: the customer is paused or waiting for approval.');
  assert.equal(markedText([line(4, 'ordered'), line(1, 'open')]), '4 marked. 1 is on hold: the customer is paused or waiting for approval.');
  assert.equal(markedText([line(1, 'open'), line(1, 'open')]), '0 marked. 2 are on hold: the customer is paused or waiting for approval.');
  assert.equal(markedText([line(3, 'ordered'), line(1, 'not_ordered')]), '3 marked. 1 changed meanwhile and was left alone.');
  assert.equal(markedText([line(3, 'ordered'), line(1, 'open'), line(2, 'cancelled')]), '3 marked. 1 is on hold: the customer is paused or waiting for approval. 2 changed meanwhile and were left alone.');
  assert.equal(markedText([]), '0 marked. They changed meanwhile and were left alone.', 'lines gone (deleted meanwhile)');

  // Place Order's note about held copies leaves out the lines Can't Order lists: copies and customers (their orders).
  const held = [{ id: 1, quantity: 2, order_id: 10 }, { id: 2, quantity: 1, order_id: 10 }, { id: 3, quantity: 4, order_id: 11 }, { id: 4, quantity: 1, order_id: 12 }];
  assert.deepEqual(heldCount(held, new Set()), { copies: 8, customers: 3 });
  assert.deepEqual(heldCount(held, new Set([3, 4])), { copies: 3, customers: 1 });
  assert.deepEqual(heldCount(held, new Set([1, 2, 3, 4])), { copies: 0, customers: 0 });
}

// Title Info: why orders go where they go, as staff_title_listings() gives it. first: the other distributor the reason names.
{
  const row = (distributor, name, reason, orders_here = false) => ({ distributor, name, stock_code: 'X1', orders_here, reason });
  const opts = { publisher: 'DC', trades: true, first: 'Lunar' };
  assert.equal(orderReason(row('lunar', 'Lunar', 'publisher', true), opts), 'DC trades → Lunar');
  assert.equal(orderReason(row('lunar', 'Lunar', 'publisher', true), { ...opts, trades: false }), 'DC issues → Lunar');
  assert.equal(orderReason(row('prh', 'PRH', 'ranked', true), opts), 'First in your order');
  assert.equal(orderReason(row('prh', 'PRH', 'only', true), opts), 'The only one you use that lists it');
  assert.equal(orderReason(row('prh', 'PRH', 'on_order', true), opts), 'Copies are on order');
  assert.equal(orderReason(row('lunar', 'Lunar', 'stays', true), opts), 'Stays here: the other distributor’s cutoff has passed, or another title has its code');
  assert.equal(orderReason(row('lunar', 'Lunar', 'stays', true), {}), 'Stays here: the other distributor’s cutoff has passed, or another title has its code', 'names nobody');
  assert.equal(orderReason(row('prh', 'PRH', 'next'), opts), 'Next if Lunar stops listing it');
  assert.equal(orderReason(row('prh', 'PRH', 'off'), opts), 'You don’t order from them');
  assert.equal(orderReason(row('prh', 'PRH', 'unlisted'), opts), 'No longer lists it');
  for (const reason of ['rule_off', null, undefined, 'something_new', 'toString', '__proto__']) assert.equal(orderReason(row('prh', 'PRH', reason), opts), '', `nothing for ${reason}`);
  assert.equal(orderReason(row('prh', 'PRH', 'next'), { ...opts, first: '' }), '');
  assert.equal(orderReason(row('lunar', null, 'publisher', true), { publisher: '', trades: false }), 'Publisher’s choice → lunar', 'no publisher, no name: the key');
}

console.log('distributors tests passed');
