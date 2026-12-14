-- A backup made before a column existed restores: columns the staged rows don't have take their defaults
-- (20270507000000_restore_older_backups.sql). Run with tools/test-db.sh. One transaction, rolled back.
\set ON_ERROR_STOP on
set client_min_messages = warning;
begin;

insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000000a1', 'owner@example.com');
insert into public.staff (user_id, name, is_owner) values ('00000000-0000-0000-0000-0000000000a1', 'Owner', true);
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000a1';
set local request.jwt.claim.role = 'authenticated';

do $$
declare
  v_row jsonb;
  s public.settings;
begin
  -- A title from before order_state existed.
  perform public.restore_stage_put('items', 0,
    '[{"id": 9201, "title": "OLD BACKUP", "issue_number": "1", "status": "pre_order"}]');
  perform public.restore_apply_all(array['items'], false);
  assert (select order_state from public.items where id = 9201) = 'order', 'a missing column takes its default';
  assert (select title from public.items where id = 9201) = 'OLD BACKUP', 'the columns it has are restored';

  -- A Replace restore of titles without the new columns.
  perform public.restore_stage_put('items', 0,
    '[{"id": 9202, "title": "REPLACED", "issue_number": "2", "status": "available"}]');
  perform public.restore_apply_all(array['items'], true);
  assert (select count(*) from public.items) = 1 and (select order_state from public.items where id = 9202) = 'order',
    'replace works without the new columns';

  -- A distributor row from before updated_at and default_rank existed.
  perform public.restore_stage_put('distributors', 0, '[{"key": "sns", "name": "Simon & Schuster", "status": "active"}]');
  perform public.restore_apply_all(array['distributors'], false);
  assert (select updated_at from public.distributors where key = 'sns') is not null, 'updated_at defaults';
  assert (select default_rank from public.distributors where key = 'sns') is null, 'default_rank stays null';

  -- A listing from before from_catalog existed, and one that has it.
  perform public.restore_stage_put('item_listings', 0, jsonb_build_array(jsonb_build_object('id', 9301, 'item_id', 9202, 'distributor', 'prh',
    'stock_code', 'P9301', 'price_usd', 4.99, 'updated_at', '2027-01-01T00:00:00Z')));
  perform public.restore_stage_put('item_listings', 1, jsonb_build_array(jsonb_build_object('id', 9302, 'item_id', 9202, 'distributor', 'prh',
    'stock_code', 'P9302', 'from_catalog', true, 'updated_at', '2027-01-01T00:00:00Z')));
  perform public.restore_apply_all(array['item_listings'], false);
  assert (select not from_catalog and price_usd = 4.99 from public.item_listings where id = 9301), 'a listing without from_catalog restores, unmarked';
  assert (select from_catalog from public.item_listings where id = 9302), 'a listing with from_catalog keeps it';

  -- A full row restores every value, including an explicit null where a default exists (settings.country).
  select to_jsonb(x) || '{"country": null, "city": "Restoreville"}' into v_row from public.settings x limit 1;
  if v_row is null then
    raise exception 'the test needs a settings row';
  end if;
  perform public.restore_stage_put('settings', 0, jsonb_build_array(v_row));
  perform public.restore_apply_all(array['settings'], true);
  select * into s from public.settings;
  assert s.country is null, 'an explicit null stays null: ' || coalesce(s.country, 'null');
  assert s.city = 'Restoreville', 'full rows restore every value';

  -- An empty chunk still works.
  perform public.restore_stage_put('categories', 0, '[]');
  perform public.restore_apply_all(array['categories'], false);
  perform public.restore_stage_put('categories', 0, '[]');
  perform public.restore_apply_all(array['categories'], true);
  assert (select count(*) from public.categories) = 0, 'an empty replace empties the table';
end $$;

rollback;
\echo 'restore_older_backups tests passed'
