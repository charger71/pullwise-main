// Run: node admin/distributors.test.js
import assert from 'node:assert/strict';
import { arrangeDistributors, distributorName, loadDistributors } from './distributors.js';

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
