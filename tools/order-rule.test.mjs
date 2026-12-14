// node tools/order-rule.test.mjs
import assert from 'node:assert/strict';
import { orderRule, realSql, PREVIEW_SQL, READY_SQL, ENABLED_SQL, SET_ON_SQL, SET_OFF_SQL } from './order-rule.mjs';

const shops = { shops: [
  { id: 'catalog', projectRef: 'refcatalog', catalog: true },
  { id: 'derby', projectRef: 'refderby' },
] };

/** A fake database. `rule` is what the switch holds now; `ready` the copied-listings measure; `stuck` makes the switch ignore a change. */
function fake({ preview = [], ready = { total: 200, unmarked: 0 }, rule = false, stuck = false, moved = 2, fail } = {}) {
  const calls = [];
  const logs = [];
  const sql = async (ref, query) => {
    calls.push({ ref, query });
    if (fail && fail.test(query)) throw new Error('Supabase API: 400');
    if (query === PREVIEW_SQL) return preview;
    if (query === READY_SQL) return [ready];
    if (query === ENABLED_SQL) return [{ enabled: rule }];
    if (query === SET_ON_SQL) { if (!stuck) rule = true; return [{ set_order_rule: moved }]; }
    if (query === SET_OFF_SQL) { if (!stuck) rule = false; return [{ set_order_rule: moved }]; }
    throw new Error(`unexpected query: ${query}`);
  };
  return { sql, log: (m) => logs.push(m), calls, logs };
}
const NAME = { prh: 'PRH', lunar: 'Lunar' };
const row = (title, from, fromCode, to, toCode, extra = {}) => ({ title, from_distributor: from, from_code: fromCode, to_distributor: to, to_code: toCode, from_name: NAME[from], to_name: NAME[to], locked: false, hidden: false, leftover: false, ...extra });
const rejects = async (p, re) => assert.rejects(p, re);

// The refusals make no call.
for (const [args, re] of [
  [{ shop: 'catalog', action: 'preview' }, /catalog/i],
  [{ shop: 'nope', action: 'preview' }, /unknown shop/i],
  [{ shop: 'derby', action: 'flip' }, /action/i],
  [{ shop: 'derby', action: undefined }, /action/i],
]) {
  const f = fake();
  await rejects(orderRule(args, { sql: f.sql, log: f.log, shops }), re);
  assert.equal(f.calls.length, 0, `no call for ${JSON.stringify(args)}`);
}

// Preview: lines for the moving titles, the totals, nothing about what is locked; writes nothing.
{
  const f = fake({ preview: [
    row('Saga #1', 'prh', '9781534300', 'lunar', '1226TN1091'),
    row('Batman #5', 'lunar', 'L-B5', 'prh', 'P-B5'),
    row('Sent #1', 'lunar', 'L-S1', 'prh', 'P-S1', { locked: true }),
  ] });
  await orderRule({ shop: 'derby', action: 'preview' }, { sql: f.sql, log: f.log, shops });
  assert.deepEqual(f.calls.map((c) => c.ref), ['refderby', 'refderby']);
  assert.ok(f.calls.every((c) => c.query === PREVIEW_SQL || c.query === READY_SQL), 'only reads');
  const out = f.logs.join('\n');
  assert.match(out, /^Saga #1: PRH 9781534300 → Lunar 1226TN1091$/m);
  assert.match(out, /^Batman #5: Lunar L-B5 → PRH P-B5$/m);
  assert.match(out, /2 titles would move\. 1 more is already ordered and would stay\./);
  assert.doesNotMatch(out, /Sent #1|L-S1|P-S1/, 'a locked title is never named');
  assert.doesNotMatch(out, /hidden|check this code/);
}

// Several locked: plural; none locked: no sentence about them; one title: singular.
{
  let f = fake({ preview: [row('A #1', 'prh', 'a', 'lunar', 'b'), row('L1', 'prh', '1', 'lunar', '1', { locked: true }), row('L2', 'prh', '2', 'lunar', '2', { locked: true })] });
  await orderRule({ shop: 'derby', action: 'preview' }, { sql: f.sql, log: f.log, shops });
  assert.match(f.logs.join('\n'), /1 title would move\. 2 more are already ordered and would stay\./);
  f = fake({ preview: [] });
  await orderRule({ shop: 'derby', action: 'preview' }, { sql: f.sql, log: f.log, shops });
  assert.match(f.logs.join('\n'), /^0 titles would move\.$/m);
}

// Hidden titles are counted and never named; leftover codes are flagged and counted.
{
  const f = fake({ preview: [
    row('Visible #1', 'prh', 'a', 'lunar', 'b'),
    row('Secret Plan #2', 'prh', 'SECRETCODE', 'lunar', 'HIDDENCODE', { hidden: true }),
    row('Quiet #3', 'prh', 'c', 'lunar', 'd', { hidden: true }),
    row('Stale #4', 'lunar', 'e', 'prh', 'f', { leftover: true }),
    row('Hidden Stale #5', 'lunar', 'HSECRET', 'prh', 'HSECRET2', { leftover: true, hidden: true }),
  ] });
  await orderRule({ shop: 'derby', action: 'preview' }, { sql: f.sql, log: f.log, shops });
  const out = f.logs.join('\n');
  assert.doesNotMatch(out, /Secret Plan|SECRETCODE|HIDDENCODE|Quiet #3/);
  assert.match(out, /5 titles would move\./);
  assert.doesNotMatch(out, /Hidden Stale|HSECRET/);
  assert.match(out, /3 of these are hidden from customers and not named here\./);
  assert.match(out, /^Stale #4: Lunar e → PRH f \(check this code: no distributor's file lists it\)$/m);
  assert.match(out, /2 of these have a code that no distributor's file lists \(1 is hidden\): check them before switching on\./);
  assert.match(out, /^Visible #1: PRH a → Lunar b$/m);
}

// Preview with the copy unfinished still prints, with the note.
{
  const f = fake({ preview: [row('A #1', 'prh', 'a', 'lunar', 'b')], ready: { total: 100, unmarked: 40 } });
  await orderRule({ shop: 'derby', action: 'preview' }, { sql: f.sql, log: f.log, shops });
  const out = f.logs.join('\n');
  assert.match(out, /A #1: PRH a → Lunar b/);
  assert.match(out, /hasn't finished copying the catalog's distributor listings/);
  assert.match(out, /after the next hourly update/);
}
{
  const f = fake({ preview: [], ready: { total: 0, unmarked: 0 } });
  await orderRule({ shop: 'derby', action: 'preview' }, { sql: f.sql, log: f.log, shops });
  assert.match(f.logs.join('\n'), /hasn't finished copying/);
}
// At or under 1% is normal, over is not.
{
  const f = fake({ preview: [], ready: { total: 200, unmarked: 2 } });
  await orderRule({ shop: 'derby', action: 'preview' }, { sql: f.sql, log: f.log, shops });
  assert.doesNotMatch(f.logs.join('\n'), /finished copying/);
}

// On: checks the copy, calls the function, reads the switch back, says how many moved.
{
  const f = fake({ moved: 4 });
  await orderRule({ shop: 'derby', action: 'on' }, { sql: f.sql, log: f.log, shops });
  assert.deepEqual(f.calls.map((c) => c.query), [READY_SQL, SET_ON_SQL, ENABLED_SQL]);
  assert.equal(SET_ON_SQL, 'select public.set_order_rule(true)');
  assert.match(f.logs.join('\n'), /on for derby\. 4 titles moved\./);
}
{
  const f = fake({ moved: 1 });
  await orderRule({ shop: 'derby', action: 'on' }, { sql: f.sql, log: f.log, shops });
  assert.match(f.logs.join('\n'), /1 title moved\./);
}
// On refuses, before set_order_rule, when the copy isn't finished (over 1%) or there is nothing to measure.
for (const ready of [{ total: 200, unmarked: 3 }, { total: 0, unmarked: 0 }]) {
  const f = fake({ ready });
  await rejects(orderRule({ shop: 'derby', action: 'on' }, { sql: f.sql, log: f.log, shops }), /hasn't finished copying the catalog's distributor listings.*after the next hourly update/s);
  assert.ok(!f.calls.some((c) => c.query === SET_ON_SQL), 'never calls set_order_rule');
}
// On fails when the switch isn't on afterwards (the function returns 0 without an error when the row is missing).
{
  const f = fake({ stuck: true, moved: 0 });
  await rejects(orderRule({ shop: 'derby', action: 'on' }, { sql: f.sql, log: f.log, shops }), /isn't on/);
}

// Off: no copy check, reads back.
{
  const f = fake({ rule: true, moved: 3, ready: { total: 0, unmarked: 0 } });
  await orderRule({ shop: 'derby', action: 'off' }, { sql: f.sql, log: f.log, shops });
  assert.deepEqual(f.calls.map((c) => c.query), [SET_OFF_SQL, ENABLED_SQL]);
  assert.equal(SET_OFF_SQL, 'select public.set_order_rule(false)');
  assert.match(f.logs.join('\n'), /off for derby\. 3 titles moved\./);
  const g = fake({ rule: true, stuck: true });
  await rejects(orderRule({ shop: 'derby', action: 'off' }, { sql: g.sql, log: g.log, shops }), /isn't off/);
}

// A database error is passed on as it is (the real sql never carries a response body).
{
  const f = fake({ fail: /set_order_rule\(true\)/ });
  await rejects(orderRule({ shop: 'derby', action: 'on' }, { sql: f.sql, log: f.log, shops }), /Supabase API: 400/);
}

// A request that throws may still have committed: read the switch back and say what it holds; the run still fails.
{
  const f = fake({ fail: /set_order_rule\(true\)/, rule: true });
  await rejects(orderRule({ shop: 'derby', action: 'on' }, { sql: f.sql, log: f.log, shops }), (e) => /request failed/.test(e.message) && /switch is on/.test(e.message) && !/refused/i.test(e.message));
  const g = fake({ fail: /set_order_rule\(false\)/, rule: true });
  await rejects(orderRule({ shop: 'derby', action: 'off' }, { sql: g.sql, log: g.log, shops }), /switch is on/);
  const h = fake({ fail: /set_order_rule|distributor_rule/ });
  await rejects(orderRule({ shop: 'derby', action: 'on' }, { sql: h.sql, log: h.log, shops }), /may or may not have gone through.*preview.*again/s);
}

// Nothing printed can run as a workflow command or break a line; the shop id in a refusal included.
{
  const f = fake({ preview: [row('::error::Bad\nTitle\u0007 #1', 'prh', '::set-output', 'lunar', 'x\r\ny')] });
  await orderRule({ shop: 'derby', action: 'preview' }, { sql: f.sql, log: f.log, shops });
  for (const m of f.logs) for (const line of m.split('\n')) assert.doesNotMatch(line, /^\s*::/);
  const out = f.logs.join('\n');
  assert.doesNotMatch(out, /[\u0000-\u0009\u000b-\u001f\u007f]/);
  assert.match(out, /Bad Title/);
  const g = fake();
  await rejects(orderRule({ shop: '::error::x\ny', action: 'on' }, { sql: g.sql, log: g.log, shops }), (e) => !/\n/.test(e.message) && !/^\s*::/.test(e.message));
}

// realSql: a failure is its status alone; a bad answer has a fixed message.
{
  const reply = (status, body) => async () => ({ ok: status < 400, status, text: async () => body, json: async () => JSON.parse(body) });
  await rejects(realSql('t', reply(400, '{"message":"duplicate key (sku)=(SECRET-123)"}'))('ref', 'select 1'), (e) => /HTTP 400/.test(e.message) && !/SECRET|duplicate/.test(e.message));
  await rejects(realSql('t', reply(200, 'not json SECRET-123'))('ref', 'select 1'), (e) => e.message === 'The database sent an answer that could not be read.');
  await rejects(realSql('t', reply(200, '{"a":1}'))('ref', 'select 1'), (e) => e.message === 'The database sent an answer that could not be read.');
  assert.deepEqual(await realSql('t', reply(200, '[{"a":1}]'))('ref', 'select 1'), [{ a: 1 }]);
  let seen;
  await realSql('tok', async (url, init) => { seen = { url, init }; return reply(201, '[]')(); })('abc', 'select 2');
  assert.equal(seen.url, 'https://api.supabase.com/v1/projects/abc/database/query');
  assert.equal(JSON.parse(seen.init.body).query, 'select 2');
}

// The queries read, and the switch queries are the two documented calls.
assert.match(PREVIEW_SQL, /order_rule_preview\(\)/);
assert.match(PREVIEW_SQL, /from_catalog = false/);
assert.match(READY_SQL, /from_catalog/);
console.log('order-rule: ok');
