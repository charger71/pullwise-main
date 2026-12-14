-- Shops copy the catalog's listings (20270501000000_catalog_apply_listings.sql). Run with tools/test-db.sh.
-- One transaction, rolled back. A failed check raises an exception.
\set ON_ERROR_STOP on
set client_min_messages = warning;
begin;

do $$
declare
  old_ts timestamptz := timestamptz '2020-01-01 00:00:00+00';
  v_a bigint; v_b bigint;
  r jsonb; row_a jsonb; lst public.item_listings; n int;
begin
  insert into public.items (title, issue_number, distributor, sku, catalog_id) values ('Batman', '1', 'lunar', 'L500', 500) returning id into v_a;
  insert into public.items (title, issue_number, distributor, sku, catalog_id) values ('Robin', '1', 'lunar', 'L600', 600) returning id into v_b;

  -- A new listing for a title the shop has.
  row_a := '{"id": 1, "item_id": 500, "distributor": "prh", "stock_code": "P500", "full_title": "BATMAN #1", "price_usd": 4.99,
             "initial_order_date": "2027-03-01", "foc_date": "2027-03-10", "on_sale_date": "2027-04-07", "sales_status_code": "O", "withdrawn_on": null}';
  r := public.catalog_apply_listings(jsonb_build_array(row_a));
  assert (r->>'inserted')::int = 1 and (r->>'failed')::int = 0, 'inserted: ' || r;
  select * into lst from public.item_listings where item_id = v_a and distributor = 'prh';
  assert lst.stock_code = 'P500' and lst.full_title = 'BATMAN #1' and lst.price_usd = 4.99 and lst.on_sale_date = date '2027-04-07', 'listing copied';
  assert lst.last_seen_on is null, 'last_seen_on is not copied';

  -- The same page again writes nothing.
  alter table public.item_listings disable trigger item_listings_touch;
  update public.item_listings set updated_at = old_ts where id = lst.id;
  alter table public.item_listings enable trigger item_listings_touch;
  r := public.catalog_apply_listings(jsonb_build_array(row_a));
  assert (r->>'unchanged')::int = 1 and (r->>'inserted')::int = 0 and (r->>'updated')::int = 0, 'again: ' || r;
  assert (select updated_at from public.item_listings where id = lst.id) = old_ts, 'unchanged keeps updated_at';

  -- A changed date updates it.
  r := public.catalog_apply_listings(jsonb_build_array(jsonb_set(row_a, '{on_sale_date}', '"2027-04-14"')));
  assert (r->>'updated')::int = 1, 'changed: ' || r;
  assert (select on_sale_date from public.item_listings where id = lst.id) = date '2027-04-14', 'date changed';

  -- The shop's own listing for its title's current distributor is filled in, not duplicated.
  r := public.catalog_apply_listings(jsonb_build_array('{"item_id": 500, "distributor": "lunar", "stock_code": "L500", "full_title": "BATMAN 1", "price_usd": 3.99}'::jsonb));
  assert (r->>'updated')::int = 1, 'own listing updated: ' || r;
  select count(*) into n from public.item_listings where item_id = v_a;
  assert n = 2, 'two listings: ' || n;

  -- A code on another title from the catalog, with nothing on order, goes to the title the catalog names.
  r := public.catalog_apply_listings(jsonb_build_array('{"item_id": 500, "distributor": "lunar", "stock_code": "L600", "full_title": "ROBIN"}'::jsonb));
  assert (r->>'updated')::int = 1 and (r->>'inserted')::int = 0, 'the code changes title: ' || r::text;
  assert (select item_id from public.item_listings where distributor = 'lunar' and stock_code = 'L600') = v_a, 'moved';
  assert (select full_title from public.item_listings where distributor = 'lunar' and stock_code = 'L600') = 'ROBIN', 'with the row''s wording';

  -- A title this shop doesn't have.
  r := public.catalog_apply_listings(jsonb_build_array('{"item_id": 99999, "distributor": "prh", "stock_code": "P99", "price_usd": 1}'::jsonb));
  assert (r->>'unchanged')::int = 1, 'unknown title: ' || r;
  assert not exists (select 1 from public.item_listings where stock_code = 'P99'), 'nothing inserted for an unknown title';

  -- One bad row (a distributor this shop hasn't registered) is counted and the rest of the page goes on.
  r := public.catalog_apply_listings(jsonb_build_array(
    '{"item_id": 600, "distributor": "nope", "stock_code": "N1"}'::jsonb,
    '{"item_id": 600, "distributor": "prh", "stock_code": "P600", "price_usd": 2.5}'::jsonb));
  assert (r->>'failed')::int = 1 and (r->>'inserted')::int = 1 and r->>'error' like '%nope%', 'bad row: ' || r;
  assert exists (select 1 from public.item_listings where stock_code = 'P600'), 'later row applied';

  -- Only the service role can call it.
  assert not has_function_privilege('authenticated', 'public.catalog_apply_listings(jsonb)', 'execute'), 'authenticated may not call it';
  assert not has_function_privilege('anon', 'public.catalog_apply_listings(jsonb)', 'execute'), 'anon may not call it';
  assert has_function_privilege('service_role', 'public.catalog_apply_listings(jsonb)', 'execute'), 'service role may call it';
end $$;

-- A restore in Replace mode: the title, then its listing, with no "on conflict"; then the sync starts over.
do $$
declare
  v_id bigint;
  c public.catalog_sync_state;
begin
  perform set_config('app.restoring', 'on', true);
  insert into public.items (id, title, issue_number, distributor, sku) overriding system value values (9301, 'RESTORED', '1', 'prh', 'P9301');
  assert not exists (select 1 from public.item_listings where item_id = 9301), 'the mirror stays out of a restore';
  insert into public.item_listings (item_id, distributor, stock_code) values (9301, 'prh', 'P9301');

  -- Listings gone, and the cursors as a sync would have left them.
  delete from public.item_listings;
  update public.catalog_sync_state set list_cursors = '{"listings":{"id":5},"series":{"id":"a"}}', cursor_at = now(), cursor_id = 3 where id = 1;
  -- Hourly saves leave things alone.
  update public.catalog_sync_state set last_run_at = now(), list_cursors = list_cursors where id = 1;
  assert not exists (select 1 from public.item_listings), 'an ordinary save does not refill';
  update public.catalog_sync_state set cursor_at = now() where id = 1;
  assert not exists (select 1 from public.item_listings), 'a cursor move does not refill';
  assert (select list_cursors ? 'listings' from public.catalog_sync_state where id = 1), 'a cursor move keeps the listings cursor';

  -- The restore clears the position (app.restoring is still on).
  update public.catalog_sync_state set cursor_at = null, cursor_id = null where id = 1;
  assert exists (select 1 from public.item_listings where item_id = 9301 and stock_code = 'P9301'), 'listing is back';
  select * into c from public.catalog_sync_state where id = 1;
  assert not (c.list_cursors ? 'listings'), 'listings cursor cleared';
  assert c.list_cursors ? 'series', 'other cursors kept';

  -- Safe with nothing to do: no listings to add, a null list_cursors (column is not null today, so only the guard in the function).
  delete from public.item_listings;
  delete from public.items where id = 9301;
  update public.catalog_sync_state set cursor_at = now() where id = 1;
  update public.catalog_sync_state set cursor_at = null where id = 1;
  assert (select list_cursors from public.catalog_sync_state where id = 1) = '{"series":{"id":"a"}}'::jsonb, 'still fine with no listings';
end $$;

-- tools/restore.mjs --replace loads with triggers off (session_replication_role = replica): deleting titles there leaves
-- their listings behind. Clearing the position removes those orphans and leaves the others.
do $$
declare
  v_keep bigint; v_gone bigint;
begin
  perform set_config('app.restoring', 'off', true);
  insert into public.items (title, issue_number, distributor, sku) values ('Keeper', '1', 'prh', 'PKEEP') returning id into v_keep;
  insert into public.items (title, issue_number, distributor, sku) values ('Goner', '1', 'prh', 'PGONE') returning id into v_gone;
  set local session_replication_role = replica;
  delete from public.items where id = v_gone;
  set local session_replication_role = origin;
  assert exists (select 1 from public.item_listings where item_id = v_gone), 'setup: the orphan is still there';
  update public.catalog_sync_state set cursor_at = null, cursor_id = null where id = 1;
  assert not exists (select 1 from public.item_listings where item_id = v_gone), 'orphan listing removed';
  assert exists (select 1 from public.item_listings where item_id = v_keep and stock_code = 'PKEEP'), 'other listings intact';
end $$;

rollback;
\echo 'catalog_apply_listings tests passed'
