// Start the reach check for the master catalog's pending change to the distributor defaults, from the catalog's
// Distributors tab (catalog shop only; worker/index.js routes it).
//
// POST /__default-reach { version } — starts the "Default reach" GitHub Action (tools/default-reach.mjs) on main for that
//                                     draft version. The result lands in the draft (catalog_save_reach), which the tab reads.
//
// Only the catalog's owners may: the caller's Supabase token must pass is_owner(). GitHub is called with the GITHUB_TOKEN
// Worker secret on the repository named by the GITHUB_REPO var, as worker/catalog-import.js does.

export const DEFAULT_REACH_PATH = '/__default-reach';
const WORKFLOW = 'default-reach.yml';
const json = (status, body) => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } });

export async function defaultReach(request, shop, env, fetchFn = fetch) {
  if (request.method !== 'POST') return json(405, { error: 'POST only' });
  if (!env.GITHUB_TOKEN || !env.GITHUB_REPO) return json(404, { error: 'Running the imports from here isn’t set up yet (the Worker’s GITHUB_TOKEN secret).' });

  const token = (request.headers.get('Authorization') ?? '').replace(/^Bearer\s+/i, '');
  if (!token) return json(401, { error: 'Sign in again.' });
  const check = await fetchFn(`${shop.supabaseUrl}/rest/v1/rpc/is_owner`, {
    method: 'POST',
    headers: { apikey: shop.anonKey, Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
    body: '{}',
  }).catch(() => null);
  if (!check?.ok || (await check.json().catch(() => false)) !== true) return json(403, { error: 'Only the catalog’s owners can check the reach.' });

  const { version } = await request.json().catch(() => ({}));
  if (!Number.isInteger(version) || version < 1) return json(400, { error: 'Say which draft version to check.' });

  const res = await fetchFn(`https://api.github.com/repos/${env.GITHUB_REPO}/actions/workflows/${WORKFLOW}/dispatches`, {
    method: 'POST',
    headers: { Authorization: `Bearer ${env.GITHUB_TOKEN}`, Accept: 'application/vnd.github+json', 'X-GitHub-Api-Version': '2022-11-28', 'User-Agent': 'pullwise-worker', 'Content-Type': 'application/json' },
    body: JSON.stringify({ ref: 'main', inputs: { version: String(version) } }),
  }).catch(() => null);
  if (res?.status !== 204) return json(502, { error: `GitHub didn’t start the check (${res?.status ?? 'no answer'}).` });
  return json(202, { started: true });
}
