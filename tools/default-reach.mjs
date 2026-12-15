#!/usr/bin/env node
// What a pending change to the catalog's distributor defaults would do in each shop (Check Reach in the catalog's
// Distributors tab: .github/workflows/default-reach.yml, started by worker/default-reach.js):
//
//   SUPABASE_ACCESS_TOKEN=… node tools/default-reach.mjs --version 3
//
// Reads the draft from the catalog (refusing when its version isn't the one asked for), asks every other shop in
// shops.json, one after another, what the change would do there (default_change_preview(): the shop tries the new defaults
// inside a subtransaction it rolls back, so nothing is written), then stores the answers with catalog_save_reach(). A shop
// that can't be asked is stored as { ok: false, error } and the rest go on. Exits 1 when the draft changed.
//
// The repository's Actions logs are public, so the log holds two counts and never a shop's id or name.

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { defaultChanges } from '../admin/default-changes.js';

const ROOT = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');
const DRAFT_CHANGED = 'The draft changed; nothing saved.';
/** A failure as stored for the shop (the catalog's owners see it, the log doesn't): short, and never a row's data. */
const reason = (err) => String(err?.message ?? err ?? 'Unknown error').slice(0, 200);

/**
 * @param version  the draft version Check Reach started from
 * @param shops    the shops.json list; the catalog (and any shop marked catalog) is never asked
 * @param catalog  the catalog's entry in shops.json
 * @param client   async (shop) => a Supabase client with that shop's service key
 * @param log      receives the run's one line
 */
export async function checkReach({ version, shops, catalog }, { client, log }) {
  const sb = await client(catalog);
  const { data: draft, error } = await sb.from('default_draft').select('version, base, target').eq('id', 1).maybeSingle();
  if (error) throw new Error(`Couldn't read the draft (${error.code ?? 'error'})`);
  if (!draft || draft.version !== version) {
    log(DRAFT_CHANGED);
    return { saved: false, shops: [] };
  }
  const changes = defaultChanges(draft.base, draft.target);

  const results = [];
  for (const shop of shops.filter((s) => s.id !== catalog.id && !s.catalog)) {
    let name = shop.id;
    try {
      const sbShop = await client(shop);
      // The name is for the catalog's owners to read; a shop whose settings can't be read still gets its answer.
      const { data: settings } = await sbShop.from('settings').select('shop_name').eq('id', 1).maybeSingle();
      name = settings?.shop_name || shop.id;
      const { data, error: err } = await sbShop.rpc('default_change_preview', { p_changes: changes });
      if (err) throw new Error(err.message);
      results.push({ id: shop.id, name, ok: true, ...data });
    } catch (err) {
      results.push({ id: shop.id, name, ok: false, error: reason(err) });
    }
  }

  const { data: saved, error: saveError } = await sb.rpc('catalog_save_reach', { p_version: version, p_reach: results });
  if (saveError) throw new Error(`Couldn't save the reach (${saveError.code ?? 'error'})`);
  if (saved !== true) {
    log(DRAFT_CHANGED);
    return { saved: false, shops: results };
  }
  log(`Checked ${results.length} shops; ${results.filter((r) => !r.ok).length} couldn't be read.`);
  return { saved: true, shops: results };
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const i = process.argv.indexOf('--version');
  const version = Number(process.argv[i + 1]);
  if (i < 0 || !Number.isInteger(version) || version < 1) {
    console.error('Usage: node tools/default-reach.mjs --version <draft version>');
    process.exit(2);
  }
  const { catalogShop, serviceClient } = await import('./catalog-job.mjs');
  const shops = JSON.parse(fs.readFileSync(path.join(ROOT, 'shops.json'), 'utf8')).shops;
  const result = await checkReach(
    { version, shops, catalog: catalogShop() },
    { client: serviceClient, log: (line) => console.log(line) },
  ).catch((err) => {
    console.error(reason(err));
    return null;
  });
  if (!result?.saved) process.exit(1);
}
