// Master catalog sync: copies the distributors, new and changed titles, the Series and Artists lists, the publisher
// defaults and each title's distributor listings, from the catalog project into this shop, then applies the shop's
// distributor rule (public.refresh_order_choices, which does nothing while the shop's switch is off).
//
//   POST  x-cron-secret: <CRON_SECRET>      the hourly tick (public.catalog_sync_tick)
//         body { "manual": true }            Titles → Sync now (public.staff_catalog_sync_now)
//
// Secrets: CRON_SECRET; CATALOG_URL and CATALOG_ANON_KEY (set for every shop except the catalog itself; without them
// this does nothing, except record the mistake for Sync now). Reads the catalog's public titles and lists with its anon key, so it can
// never change the catalog. The rules for what changes in the shop are in public.catalog_apply() (titles) and
// catalog_apply_series / _series_merges / _artists / _artist_renames (20270204000000_catalog_sync_lists.sql) and
// catalog_apply_listings (20270501000000_catalog_apply_listings.sql). The listings are read again from the start once
// a week, so a listing passed over (hidden title, failed copy, distributor not registered yet) comes back then.
// The distributors are copied before the titles (items.distributor refers to them); catalog_apply_distributors and
// catalog_apply_publisher_defaults are in 20270506000000_catalog_apply_rule.sql. A shop can deploy before the
// catalog's database has the new tables and columns: those streams are skipped, and the titles still copy. The rule is
// applied once after the lists, when the titles are all copied and the listings were read.
// Deploy with:  supabase functions deploy catalog-sync --no-verify-jwt   (supabase/config.toml has it)

import { createClient } from 'npm:@supabase/supabase-js@2';
import { runSync, runLists, summaryAll, STREAMS, FIRST } from './sync.js';

const SUPABASE_URL = Deno.env.get('SUPABASE_URL')!;
const db = createClient(SUPABASE_URL, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
const json = (status: number, body: unknown) => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });

Deno.serve(async (req) => {
  if (req.method !== 'POST') return json(405, { error: 'POST only' });
  const secret = Deno.env.get('CRON_SECRET');
  if (!secret || req.headers.get('x-cron-secret') !== secret) return json(401, { error: 'Not allowed' });

  const catalogUrl = Deno.env.get('CATALOG_URL')?.replace(/\/+$/, '');
  const catalogKey = Deno.env.get('CATALOG_ANON_KEY');
  if (catalogUrl && catalogUrl === SUPABASE_URL.replace(/\/+$/, '')) return json(200, { skipped: 'this is the catalog' });
  if (!catalogUrl || !catalogKey) {
    // The catalog itself has neither; every other shop gets them from tools/add-shop.mjs. When staff pressed Sync now
    // (only shown on shops), say so in the sync state, which the button reads, rather than leave it waiting.
    const manual = (await req.json().catch(() => null))?.manual === true;
    if (!manual) return json(200, { skipped: 'no catalog configured' });
    const message = 'This shop isn’t connected to the master catalog (the CATALOG_URL and CATALOG_ANON_KEY function secrets are missing).';
    await db.from('catalog_sync_state').update({ last_run_at: new Date().toISOString(), last_error: message }).eq('id', 1);
    return json(500, { error: message });
  }

  const { data: state, error: stateError } = await db.from('catalog_sync_state').select('cursor_at,cursor_id,list_cursors').eq('id', 1).single();
  if (stateError) return json(500, { error: stateError.message });
  const now = new Date().toISOString();
  const started = Date.now();
  const BUDGET_MS = 100_000;

  const fetchPage = async (url: string) => {
    const res = await fetch(url, { headers: { apikey: catalogKey, Authorization: `Bearer ${catalogKey}` } });
    if (!res.ok) throw new Error(`catalog answered ${res.status}: ${(await res.text()).slice(0, 200)}`);
    return res.json();
  };
  const applyWith = (rpc: string) => async (rows: unknown[]) => {
    const { data, error } = await db.rpc(rpc, { p_rows: rows });
    if (error) throw new Error(error.message);
    return data;
  };
  const saveState = async (patch: Record<string, unknown>) => {
    const { error } = await db.from('catalog_sync_state').update(patch).eq('id', 1);
    if (error) throw new Error(error.message);
  };

  try {
    const cursors = { ...(state.list_cursors ?? {}) };
    const listDeps = {
      now: () => Date.now(),
      fetchPage,
      apply: applyWith,
      saveCursors: (c: Record<string, unknown>) => saveState({ list_cursors: c }),
    };
    // The distributors first (one tiny page: a title under a new distributor needs it), then the titles (they are what
    // customers see), then the lists with whatever time is left.
    // If the distributors fail, the titles stop too: one under a distributor not here yet fails its foreign key, and the cursor would move past it.
    const first = await runLists({ catalogUrl, cursors, titlesDone: false, startedAt: started, budgetMs: BUDGET_MS, names: FIRST }, listDeps);
    const totals = await runSync({ catalogUrl, cursor: { at: state.cursor_at, id: state.cursor_id }, budgetMs: BUDGET_MS }, {
      now: () => Date.now(),
      fetchPage,
      apply: applyWith(STREAMS.items.rpc),
      saveCursor: ({ at, id }: { at: string; id: number }) => saveState({ cursor_at: at, cursor_id: id }),
    });
    const rest = await runLists({ catalogUrl, cursors, titlesDone: totals.done, startedAt: started, budgetMs: BUDGET_MS }, listDeps);
    const lists: Record<string, { failed?: number; error?: string | null } | null> = { ...first, ...rest };
    // The rule, once, when every title was copied and the listings were read (they are what it chooses between). A failure
    // is the run's failure, after the cursors are saved above.
    let moved = 0;
    let ruleError: string | null = null;
    let noteError: string | null = null;
    if (totals.done && lists.listings) {
      const { data, error } = await db.rpc('refresh_order_choices');
      if (error) ruleError = error.message;
      else moved = Number(data?.moved ?? 0);
      // Then each default change's note: whether it reached this shop. It needs the refresh to have run, so a refresh failure skips it.
      if (!error) {
        const { error: settleError } = await db.rpc('settle_default_changes');
        // A shop that hasn't deployed the function yet is not an error.
        if (settleError && !['PGRST202', '42883'].includes(settleError.code ?? '')) noteError = settleError.message;
      }
    }
    const failed = totals.failed + Object.values(lists).reduce((n, t) => n + (t?.failed ?? 0), 0) + (ruleError ? 1 : 0) + (noteError ? 1 : 0);
    // The rule's failure first: it is what failed the run.
    const lastError = ruleError ? `Distributor choices: ${ruleError}` : noteError ? `Default change notes: ${noteError}` : totals.error ?? Object.values(lists).find((t) => t?.error)?.error ?? null;
    await db.from('catalog_sync_state').update({
      last_run_at: now, ...(ruleError ? {} : { last_ok_at: now }), last_error: lastError,
      last_inserted: totals.inserted, last_updated: totals.updated,
    }).eq('id', 1);
    const message = [summaryAll({ items: totals, ...lists }, moved), ruleError && `Distributor choices failed (${ruleError})`, noteError && `Default change notes failed (${noteError})`].filter(Boolean).join('; ') || null;
    if (message) await db.from('job_log').insert({ job: 'catalog_sync', ok: !failed, message, detail: { ...totals, lists, moved } });
    return json(ruleError ? 500 : 200, { ...totals, lists, moved, ...(ruleError ? { error: lastError } : {}) });
  } catch (err) {
    const message = (err as Error).message;
    await db.from('catalog_sync_state').update({ last_run_at: now, last_error: message }).eq('id', 1);
    await db.from('job_log').insert({ job: 'catalog_sync', ok: false, message });
    return json(500, { error: message });
  }
});
