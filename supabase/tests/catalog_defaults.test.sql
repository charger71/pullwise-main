-- Catalog distributor defaults, step 2d, task 1 (20270516000000_catalog_defaults.sql): the master catalog's defaults, the one
-- draft and Apply. Run with tools/test-db.sh. One transaction, rolled back. A failed check raises an exception.
\set ON_ERROR_STOP on
set client_min_messages = warning;
begin;

insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'owner@example.com'),
  ('00000000-0000-0000-0000-0000000000a2', 'staff@example.com');
insert into public.staff (user_id, name, is_owner) values
  ('00000000-0000-0000-0000-0000000000a1', 'Olive Owner', true),
  ('00000000-0000-0000-0000-0000000000a2', 'Sam Staff', false);

-- PRH first, Lunar second, snS coming soon. DC issues and Titan Comics issues default to Lunar.
insert into public.distributors (key, name, status) values ('snS', 'Soon', 'coming_soon');
delete from public.distributor_publisher_defaults;
insert into public.distributor_publisher_defaults (publisher_key, format, distributor) values ('dc', 'issues', 'lunar'), ('titan comics', 'issues', 'lunar');
-- An Image title (so image is a publisher to pick) listed by PRH, and by Lunar until it was withdrawn.
insert into public.items (title, issue_number, publisher, category_id, status, distributor, sku)
values ('Saga', '1', 'Image Comics', (select id from public.categories where slug = 'comics'), 'pre_order', 'prh', 'prh saga');
-- Saving the title gave it its PRH listing.
insert into public.item_listings (item_id, distributor, stock_code, withdrawn_on)
select id, 'lunar', 'lunar saga', current_date from public.items where title = 'Saga';

create function pg_temp.become(p_user text) returns void language sql as $$
  select set_config('request.jwt.claim.sub', case p_user when 'owner' then '00000000-0000-0000-0000-0000000000a1'
    else '00000000-0000-0000-0000-0000000000a2' end, true) $$;
-- The error a call ends with, as "code message"; null when it works (its changes then stay).
create function pg_temp.error(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return null;
exception when others then
  return sqlstate || ' ' || sqlerrm;
end $$;
-- The defaults as they are, with one publisher setting changed.
create function pg_temp.with_pub(p_key text, p_value text) returns jsonb language sql as $$
  select jsonb_set(public._defaults_now(), array['publishers', p_key], coalesce(to_jsonb(p_value), 'null')) $$;
create function pg_temp.draft() returns jsonb language sql as $$ select public.catalog_defaults() -> 'draft' $$;
create function pg_temp.version() returns int language sql as $$ select (pg_temp.draft() ->> 'version')::int $$;
create function pg_temp.history() returns int language sql as $$ select count(*)::int from public.staff_audit where table_name = 'distributor_defaults' $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Only the catalog, only owners
-- ---------------------------------------------------------------------------------------------------------------------
create temp table calls (sql text);
insert into calls values ('select public.catalog_defaults()'), ('select public.save_default_draft(public._defaults_now(), null)'),
  ('select public.discard_default_draft()'), ('select public.start_default_reach(1)'), ('select public.apply_default_draft(1)');
do $$
declare
  c record;
begin
  perform pg_temp.become('owner');
  for c in select sql from calls loop
    assert pg_temp.error(c.sql) = 'P0001 Only the master catalog has these defaults.', format('a shop refuses %s: %s', c.sql, pg_temp.error(c.sql));
  end loop;
  assert pg_temp.error('select public.catalog_save_reach(1, ''[]'')') = 'P0001 Only the master catalog has these defaults.', 'a shop refuses a reach';
  assert not public._is_catalog(), 'not the catalog yet';
end $$;

do $$ begin perform public.mark_catalog(); perform public.mark_catalog(); end $$;
do $$
declare
  c record;
begin
  assert public._is_catalog() and (select count(*) from public.catalog_marker) = 1, 'marked once, twice is no error';
  perform pg_temp.become('staff');
  for c in select sql from calls loop
    assert pg_temp.error(c.sql) = '42501 Owners only.', format('staff who are not an owner are refused: %s gave %s', c.sql, pg_temp.error(c.sql));
  end loop;
  perform pg_temp.become('owner');
end $$;

do $$
begin
  assert not has_function_privilege('authenticated', 'public.mark_catalog()', 'execute')
     and not has_function_privilege('anon', 'public.mark_catalog()', 'execute')
     and has_function_privilege('service_role', 'public.mark_catalog()', 'execute'), 'mark_catalog is for the service role';
  assert not has_function_privilege('authenticated', 'public.catalog_save_reach(int, jsonb)', 'execute')
     and has_function_privilege('service_role', 'public.catalog_save_reach(int, jsonb)', 'execute'), 'catalog_save_reach is for the service role';
  assert has_function_privilege('authenticated', 'public.catalog_defaults()', 'execute')
     and has_function_privilege('authenticated', 'public.save_default_draft(jsonb, int)', 'execute')
     and has_function_privilege('authenticated', 'public.discard_default_draft()', 'execute')
     and has_function_privilege('authenticated', 'public.start_default_reach(int)', 'execute')
     and has_function_privilege('authenticated', 'public.apply_default_draft(int, boolean)', 'execute'), 'the owner functions are for signed-in users';
  assert not has_function_privilege('anon', 'public.catalog_defaults()', 'execute')
     and not has_function_privilege('anon', 'public.save_default_draft(jsonb, int)', 'execute')
     and not has_function_privilege('anon', 'public.apply_default_draft(int, boolean)', 'execute'), 'visitors can''t call them';
  assert not has_function_privilege('authenticated', 'public._is_catalog()', 'execute')
     and not has_function_privilege('authenticated', 'public._defaults_now()', 'execute')
     and not has_function_privilege('authenticated', 'public._defaults_changes(jsonb, jsonb)', 'execute')
     and not has_function_privilege('authenticated', 'public._default_target(jsonb, jsonb)', 'execute')
     and not has_function_privilege('authenticated', 'public._catalog_owner_check()', 'execute')
     and not has_function_privilege('anon', 'public._defaults_changes(jsonb, jsonb)', 'execute'), 'the helpers are internal';
  assert not has_table_privilege('authenticated', 'public.default_draft', 'select')
     and not has_table_privilege('anon', 'public.default_draft', 'select')
     and not has_table_privilege('authenticated', 'public.catalog_marker', 'select')
     and not has_table_privilege('authenticated', 'public.catalog_marker', 'insert'), 'the draft and the marker are not readable';
  assert has_table_privilege('service_role', 'public.default_draft', 'select'), 'the reach job reads the draft with the service key';
  assert has_table_privilege('anon', 'public.default_changes', 'select') and has_table_privilege('authenticated', 'public.default_changes', 'select')
     and not has_table_privilege('authenticated', 'public.default_changes', 'insert'), 'everyone reads default changes, nobody writes them';
end $$;

-- A backup never brings back the marker or the draft (backup_meta() and the restore both ask _restorable).
do $$
begin
  assert not public._restorable('catalog_marker') and not public._restorable('default_draft'), 'the marker and the draft are not restorable';
  assert public._restorable('default_changes') and public._restorable('items') and not public._restorable('catalog_sync_state'),
    'the rest as before';
  assert not has_function_privilege('authenticated', 'public._restorable(text)', 'execute'), '_restorable stays internal';
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Reading
-- ---------------------------------------------------------------------------------------------------------------------
do $$
declare
  v jsonb := public.catalog_defaults();
begin
  assert v -> 'defaults' = '{"ranks":{"prh":1,"lunar":2},"publishers":{"dc:issues":"lunar","titan comics:issues":"lunar"}}',
    'the defaults: ' || (v ->> 'defaults');
  assert v -> 'draft' = 'null' and v -> 'reach' = 'null' and v -> 'last' = 'null', 'no draft, no reach, never changed';
  assert v -> 'distributors' = '[{"key":"prh","name":"PRH","status":"active","titles":1,"default_rank":1},
                                 {"key":"lunar","name":"Lunar","status":"active","titles":0,"default_rank":2},
                                 {"key":"snS","name":"Soon","status":"coming_soon","titles":0,"default_rank":null}]',
    'the distributors, without Other; a withdrawn listing isn''t counted: ' || (v ->> 'distributors');
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- The draft
-- ---------------------------------------------------------------------------------------------------------------------
do $$
declare
  v_other constant text := 'P0001 Someone else changed this draft. Refresh and try again.';
  v jsonb;
begin
  v := public.save_default_draft(pg_temp.with_pub('dc:trades', 'prh'), null);
  assert v -> 'draft' ->> 'version' = '1', 'a new draft is version 1: ' || (v ->> 'draft');
  assert v -> 'draft' -> 'changes' = '[{"what":"trades","publisher":"dc","from":null,"to":"prh"}]', 'its changes: ' || (v -> 'draft' ->> 'changes');
  assert v -> 'draft' ->> 'by' = 'Olive Owner' and not (v -> 'draft' ->> 'stale')::boolean, 'who saved it; not stale';
  assert v -> 'defaults' -> 'publishers' = '{"dc:issues":"lunar","titan comics:issues":"lunar"}', 'a draft changes no default';
  assert pg_temp.error('select public.save_default_draft(pg_temp.with_pub(''dc:trades'', ''prh''), null)') = v_other,
    'a second new draft is refused while one exists';

  v := public.save_default_draft(pg_temp.with_pub('dc:trades', 'lunar'), 1);
  assert v -> 'draft' ->> 'version' = '2', 'saved again from version 1: version 2';
  assert v -> 'draft' -> 'changes' = '[{"what":"trades","publisher":"dc","from":null,"to":"lunar"}]', 'the new target: ' || (v -> 'draft' ->> 'changes');
  assert pg_temp.error('select public.save_default_draft(pg_temp.with_pub(''dc:trades'', ''prh''), 1)') = v_other, 'a save from version 1 again is refused';
  assert pg_temp.version() = 2, 'the refused save changed nothing';

  -- A new key set to null is no default: the same as the defaults, so the draft is deleted.
  v := public.save_default_draft(pg_temp.with_pub('dc:trades', null), 2);
  assert v -> 'draft' = 'null', 'saving the defaults themselves deletes the draft';

  -- The order.
  v := public.save_default_draft(jsonb_set(pg_temp.with_pub('dc:trades', 'prh'), '{ranks}', '{"lunar":1,"prh":2}'), null);
  assert v -> 'draft' -> 'changes' = '[{"what":"order","from":["prh","lunar"],"to":["lunar","prh"]},
                                      {"what":"trades","publisher":"dc","from":null,"to":"prh"}]', 'the order comes first: ' || (v -> 'draft' ->> 'changes');
  assert pg_temp.version() = 1, 'version 1';
  assert pg_temp.error('select public.save_default_draft(jsonb_set(public._defaults_now(), ''{ranks}'', ''{"lunar":1}''), 1)')
         = 'P0001 The list of distributors changed. Refresh and try again.', 'ranks without PRH are refused';
  assert pg_temp.error('select public.save_default_draft(jsonb_set(public._defaults_now(), ''{ranks}'', ''{"lunar":1,"prh":2,"snS":3}''), 1)')
         = 'P0001 The list of distributors changed. Refresh and try again.', 'ranks naming a coming-soon distributor are refused';
  assert pg_temp.error('select public.save_default_draft(jsonb_set(public._defaults_now(), ''{ranks}'', ''{"lunar":1,"prh":1}''), 1)')
         = 'P0001 Give each distributor its own place in the order.', 'two distributors in one place are refused';
  assert pg_temp.error('select public.save_default_draft(pg_temp.with_pub(''nobody:issues'', ''prh''), 1)') = 'P0001 Pick a publisher.',
    'a publisher no title has is refused';
  assert pg_temp.error('select public.save_default_draft(pg_temp.with_pub(''dc:covers'', ''prh''), 1)') = 'P0001 Pick issues or trades.',
    'a format other than issues or trades is refused';
  assert pg_temp.error('select public.save_default_draft(pg_temp.with_pub(''dc:trades'', ''snS''), 1)') = 'P0001 Pick a distributor.',
    'a coming-soon distributor is refused';
  assert pg_temp.error('select public.save_default_draft(pg_temp.with_pub(''dc:trades'', ''other''), 1)') = 'P0001 Pick a distributor.',
    'Other is refused';
  assert pg_temp.error('select public.save_default_draft(pg_temp.with_pub(''dc:trades'', ''nope''), 1)') = 'P0001 Pick a distributor.',
    'an unknown distributor is refused';
  assert pg_temp.version() = 1, 'the refused saves changed nothing';
  -- A publisher a title has may be added; one already in the defaults stays without any title.
  v := public.save_default_draft(pg_temp.with_pub(public.publisher_key('Image Comics') || ':issues', 'prh'), 1);
  assert v -> 'draft' -> 'changes' = jsonb_build_array(jsonb_build_object('what', 'issues', 'publisher', public.publisher_key('Image Comics'), 'from', null, 'to', 'prh')),
    'a publisher from the titles: ' || (v -> 'draft' ->> 'changes');

  v := public.discard_default_draft();
  assert v -> 'draft' = 'null', 'Discard deletes the draft';
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Check Reach and Apply
-- ---------------------------------------------------------------------------------------------------------------------
do $$
declare
  v jsonb;
begin
  perform public.save_default_draft(pg_temp.with_pub('dc:trades', 'prh'), null);
  perform public.save_default_draft(pg_temp.with_pub('dc:trades', 'prh') || '{"ranks":{"lunar":1,"prh":2}}', 1);
  assert pg_temp.version() = 2, 'version 2';
  assert pg_temp.error('select public.apply_default_draft(2)') = 'P0001 Check Reach first.', 'no reach: Apply is refused';
  assert pg_temp.error('select public.apply_default_draft(1)') = 'P0001 Someone else changed this draft. Refresh and try again.',
    'Apply names the version it shows';
  assert pg_temp.error('select public.start_default_reach(1)') = 'P0001 Someone else changed this draft. Refresh and try again.',
    'a check for another version is refused';
  assert public.start_default_reach(2) = 2, 'Check Reach starts for version 2';
  v := public.catalog_defaults() -> 'reach';
  assert v ->> 'started_at' is not null and v -> 'version' = 'null' and v -> 'shops' = 'null', 'started, no answer yet: ' || v::text;

  assert not public.catalog_save_reach(1, '[{"ok":true}]'), 'a reach for version 1 is thrown away';
  assert (select reach is null and reach_at is null from public.default_draft), 'and nothing is stored';
  assert pg_temp.error('select public.apply_default_draft(2)') = 'P0001 Check Reach first.', 'still no reach';

  assert public.catalog_save_reach(2, '[{"ok":true,"titles":3},{"ok":false}]'), 'a reach for version 2 is kept';
  v := public.catalog_defaults() -> 'reach';
  assert v ->> 'version' = '2' and v -> 'shops' = '[{"ok":true,"titles":3},{"ok":false}]' and v ->> 'at' is not null, 'the reach: ' || v::text;
  assert pg_temp.error('select public.apply_default_draft(2)') = 'P0001 Some shops couldn''t be checked. Confirm to apply anyway.',
    'a shop that couldn''t be checked needs a confirmation';

  update public.default_draft set reach_at = now() - interval '61 minutes';
  assert pg_temp.error('select public.apply_default_draft(2, true)') = 'P0001 The reach is more than an hour old. Check Reach again.',
    'a reach older than an hour is refused';
  update public.default_draft set reach_at = now();

  -- A default changed behind the draft's back (a migration, say).
  update public.distributor_publisher_defaults set distributor = 'prh' where publisher_key = 'titan comics';
  assert (pg_temp.draft() ->> 'stale')::boolean, 'the draft is stale';
  assert pg_temp.error('select public.apply_default_draft(2, true)') = 'P0001 The defaults changed since this draft was started. Discard it and start again.',
    'Apply refuses a stale draft';
  assert pg_temp.error('select public.start_default_reach(2)') = 'P0001 The defaults changed since this draft was started. Discard it and start again.',
    'so does Check Reach';
  update public.distributor_publisher_defaults set distributor = 'lunar' where publisher_key = 'titan comics';
  assert not (pg_temp.draft() ->> 'stale')::boolean, 'back as it was: not stale';
  assert (select default_rank from public.distributors where key = 'prh') = 1 and pg_temp.history() = 0
     and not exists (select 1 from public.default_changes), 'nothing applied yet';
end $$;

-- The good Apply.
do $$
declare
  v jsonb;
  v_changes constant jsonb := '[{"what":"order","from":["prh","lunar"],"to":["lunar","prh"]},{"what":"trades","publisher":"dc","from":null,"to":"prh"}]';
begin
  v := public.apply_default_draft(2, true);
  assert v -> 'draft' = 'null' and v -> 'reach' = 'null' and not exists (select 1 from public.default_draft), 'no draft afterwards';
  assert v -> 'defaults' = '{"ranks":{"prh":2,"lunar":1},"publishers":{"dc:issues":"lunar","dc:trades":"prh","titan comics:issues":"lunar"}}',
    'the defaults are written: ' || (v ->> 'defaults');
  assert pg_temp.history() = 1, 'one history row';
  assert (select summary from public.staff_audit where table_name = 'distributor_defaults')
         = '[{"key":"order","label":"Order","changed":{"rank":{"from":"prh,lunar","to":"lunar,prh"}}},
             {"key":"dc","label":"DC","changed":{"trades":{"from":"issues","to":"prh"}}}]',
    'the history: ' || (select summary::text from public.staff_audit where table_name = 'distributor_defaults');
  assert (select row_count = 2 and action = 'update' and staff_name = 'Olive Owner' from public.staff_audit where table_name = 'distributor_defaults'),
    'two settings changed, by the owner';
  assert (select count(*) from public.default_changes) = 1 and (select changes from public.default_changes) = v_changes,
    'one default change row with the same changes: ' || (select changes::text from public.default_changes);
  assert v -> 'last' ->> 'by' = 'Olive Owner', 'last changed by the owner';
end $$;

-- A removed default keeps its row, with no distributor.
do $$
declare
  v_id bigint := (select id from public.distributor_publisher_defaults where publisher_key = 'dc' and format = 'issues');
  v_was timestamptz := (select updated_at from public.distributor_publisher_defaults where publisher_key = 'dc' and format = 'issues');
  v jsonb;
begin
  v := public.save_default_draft(public._defaults_now() #- '{publishers,dc:issues}', null);
  assert v -> 'draft' -> 'changes' = '[{"what":"issues","publisher":"dc","from":"lunar","to":null}]', 'left out is removed: ' || (v -> 'draft' ->> 'changes');
  perform public.save_default_draft(pg_temp.with_pub('dc:issues', null), 1);
  perform public.start_default_reach(2);
  perform public.catalog_save_reach(2, '[{"ok":true}]');
  v := public.apply_default_draft(2);
  assert (select distributor is null and id = v_id from public.distributor_publisher_defaults where publisher_key = 'dc' and format = 'issues'),
    'the row stays, with no distributor';
  assert (select updated_at from public.distributor_publisher_defaults where publisher_key = 'dc' and format = 'issues') >= v_was, 'its updated_at moved';
  assert v -> 'defaults' -> 'publishers' = '{"dc:issues":null,"dc:trades":"prh","titan comics:issues":"lunar"}', 'removed: ' || (v -> 'defaults' ->> 'publishers');
  assert (select summary from public.staff_audit where table_name = 'distributor_defaults' order by id desc limit 1)
         = '[{"key":"dc","label":"DC","changed":{"issues":{"from":"lunar","to":"ranked"}}}]', 'a removed issues default is ranked in the history';
  assert (select count(*) from public.default_changes) = 2, 'a second default change row';
  assert (select count(*) from public.distributor_publisher_defaults) = 3, 'no row deleted';
end $$;

-- The places in the order. With gaps and a closed distributor between the others, a change to a publisher leaves them alone; a
-- new order is stored as 1 to n, the closed one last, as default_change_preview() tries it; the old order again is no change.
do $$
declare
  v_base jsonb;
  v jsonb;
begin
  insert into public.distributors (key, name, status, closed_on, default_rank) values
    ('gone', 'Gone', 'closed', public.shop_today() - 30, 3), ('never', 'Never Ranked', 'closed', public.shop_today() - 30, null);
  update public.distributors set default_rank = 6 where key = 'prh';
  v_base := public._defaults_now() -> 'ranks';
  assert v_base = '{"lunar":1,"gone":3,"prh":6,"never":null}', 'setup: ' || v_base;

  v := public.save_default_draft(jsonb_set(pg_temp.with_pub('dc:trades', 'lunar'), '{ranks}', '{"lunar":1,"prh":2}'), null);
  assert v -> 'draft' -> 'target' -> 'ranks' = v_base, 'the same order keeps its ranks: ' || (v -> 'draft' ->> 'target');
  assert jsonb_array_length(v -> 'draft' -> 'changes') = 1, 'only the publisher changes: ' || (v -> 'draft' ->> 'changes');

  v := public.save_default_draft(jsonb_set(public._defaults_now(), '{ranks}', '{"prh":1,"lunar":6}'), 1);
  assert v -> 'draft' -> 'target' -> 'ranks' = '{"prh":1,"lunar":2,"gone":3,"never":null}', 'a new order is 1 to n: ' || (v -> 'draft' ->> 'target');
  assert v -> 'draft' -> 'changes' = '[{"what":"order","from":["lunar","gone","prh"],"to":["prh","lunar","gone"]}]', 'its change: ' || (v -> 'draft' ->> 'changes');

  v := public.save_default_draft(jsonb_set(public._defaults_now(), '{ranks}', '{"lunar":1,"prh":2}'), 2);
  assert v -> 'draft' = 'null', 'the old order again: nothing to apply';
end $$;

rollback;
