// node worker/default-reach.test.js
import assert from 'node:assert/strict';
import { DEFAULT_REACH_PATH, defaultReach } from './default-reach.js';

const shop = { id: 'catalog', supabaseUrl: 'https://abc.supabase.co', anonKey: 'anon', catalog: true };
const env = { GITHUB_TOKEN: 'ghtok', GITHUB_REPO: 'me/repo' };
const req = (method = 'POST', body = { version: 3 }, token = 'good') =>
  new Request(`https://catalog.x.com${DEFAULT_REACH_PATH}`, { method, headers: token ? { Authorization: `Bearer ${token}` } : {}, body: body && method !== 'GET' ? JSON.stringify(body) : undefined });

/** A fake fetch: is_owner, then GitHub's dispatch. */
function fake({ owner = true, dispatch = 204 } = {}) {
  const calls = [];
  const fn = async (url, init = {}) => {
    calls.push({ url, init });
    if (url === 'https://abc.supabase.co/rest/v1/rpc/is_owner') return new Response(JSON.stringify(init.headers.Authorization === 'Bearer good' && owner));
    assert.equal(url, 'https://api.github.com/repos/me/repo/actions/workflows/default-reach.yml/dispatches');
    assert.equal(init.headers.Authorization, 'Bearer ghtok');
    assert.ok(init.headers['User-Agent']);
    return new Response(null, { status: dispatch });
  };
  fn.calls = calls;
  return fn;
}
const status = async (request, f = fake(), e = env) => (await defaultReach(request, shop, e, f)).status;

assert.equal(DEFAULT_REACH_PATH, '/__default-reach');

// A good call dispatches on main with the version as a string.
let f = fake();
let res = await defaultReach(req(), shop, env, f);
assert.equal(res.status, 202);
assert.deepEqual(await res.json(), { started: true });
const dispatch = f.calls.find((c) => c.url.endsWith('/dispatches'));
assert.equal(dispatch.init.method, 'POST');
assert.equal(dispatch.init.body, '{"ref":"main","inputs":{"version":"3"}}');

// Refusals, none of them reaching GitHub.
f = fake();
assert.equal(await status(req('GET'), f), 405);
assert.equal(await status(req('POST', { version: 3 }, null), f), 401);
assert.equal(await status(req('POST', { version: 3 }, 'bad'), f), 403);
assert.equal(await status(req(), fake({ owner: false })), 403);
assert.equal(await status(req('POST', { version: 0 }), f), 400);
assert.equal(await status(req('POST', { version: 'x' }), f), 400);
assert.equal(await status(req('POST', { version: 2.5 }), f), 400);
assert.equal(await status(req('POST', {}), f), 400);
assert.ok(!f.calls.some((c) => c.url.includes('api.github.com')));
assert.equal((await defaultReach(req(), shop, env, fake({ owner: false }))).status, 403);
f = fake();
res = await defaultReach(req(), shop, { GITHUB_REPO: 'me/repo' }, f);
assert.equal(res.status, 404);
assert.deepEqual(await res.json(), { error: 'Checking the reach from here isn’t set up yet (the Worker’s GITHUB_TOKEN secret).' });
assert.equal(f.calls.length, 0);

// GitHub refusing the dispatch.
assert.equal(await status(req(), fake({ dispatch: 403 })), 502);
