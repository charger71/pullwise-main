// Run: node admin/distributors.test.js
import assert from 'node:assert/strict';
import { arrangeDistributors, distributorName, loadDistributors, storeOrderChoices } from './distributors.js';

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

console.log('distributors tests passed');
