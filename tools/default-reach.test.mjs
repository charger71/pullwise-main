// node tools/default-reach.test.mjs
import assert from 'node:assert/strict';
import { checkReach } from './default-reach.mjs';

const catalog = { id: 'catalog', catalog: true };
const shops = [catalog, { id: 'alpha', name: 'Alpha Comics' }, { id: 'beta', name: 'Beta Books' }];
const draft = (version) => ({
  version,
  base: { ranks: { prh: 1, lunar: 2 }, publishers: {} },
  target: { ranks: { prh: 2, lunar: 1 }, publishers: { 'dc:issues': 'lunar' } },
});

/** A fake client: the catalog answers the draft read and the save; a shop answers the preview (the throwing one fails). */
function fake({ draftVersion = 3, saved = true } = {}) {
  const calls = [];
  const client = async (shop) => ({
    from: (table) => ({ select: () => ({ eq: () => ({ maybeSingle: async () => ({ data: table === 'default_draft' ? draft(draftVersion) : null, error: null }) }) }) }),
    rpc: async (name, args) => {
      calls.push({ shop: shop.id, name, args });
      if (name === 'catalog_save_reach') return { data: saved, error: null };
      if (shop.id === 'beta') throw new Error('connection reset by Beta Books');
      return { data: { rule_on: true, reached: true, titles: 4, customers: 2, copies: 9 }, error: null };
    },
  });
  return { client, calls };
}
const LINE = /^(Checked \d+ shops; \d+ couldn't be read\.|The draft changed; nothing saved\.)$/;

// Two shops, the second throws: both are reported, the reach is saved once for version 3.
let f = fake();
let lines = [];
let out = await checkReach({ version: 3, shops, catalog }, { client: f.client, log: (l) => lines.push(l) });
assert.equal(out.saved, true);
assert.equal(out.shops.length, 2);
assert.equal(out.shops[0].ok, true);
assert.equal(out.shops[0].id, 'alpha');
assert.equal(out.shops[0].titles, 4);
assert.equal(out.shops[1].ok, false);
assert.ok(out.shops[1].error);
const saves = f.calls.filter((c) => c.name === 'catalog_save_reach');
assert.equal(saves.length, 1);
assert.equal(saves[0].args.p_version, 3);
assert.equal(saves[0].args.p_reach.length, 2);
// The preview got the draft's changes, in the catalog's order.
const preview = f.calls.find((c) => c.name === 'default_change_preview');
assert.deepEqual(preview.args.p_changes.map((c) => c.what), ['order', 'issues']);
assert.deepEqual(lines, ["Checked 2 shops; 1 couldn't be read."]);
for (const l of lines) assert.match(l, LINE);

// A draft at another version: nothing asked, nothing saved.
f = fake({ draftVersion: 4 });
lines = [];
out = await checkReach({ version: 3, shops, catalog }, { client: f.client, log: (l) => lines.push(l) });
assert.equal(out.saved, false);
assert.equal(f.calls.length, 0);
assert.deepEqual(lines, ['The draft changed; nothing saved.']);

// The draft changing while the shops were asked: the catalog refuses the save.
f = fake({ saved: false });
lines = [];
out = await checkReach({ version: 3, shops, catalog }, { client: f.client, log: (l) => lines.push(l) });
assert.equal(out.saved, false);
assert.deepEqual(lines, ['The draft changed; nothing saved.']);
for (const l of lines) assert.match(l, LINE);
