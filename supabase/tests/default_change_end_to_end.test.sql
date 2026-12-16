-- Catalog distributor defaults, step 2d, task 8: a default change from the catalog's draft to the shop's note, through the
-- real functions in their real order, with the reach job's own code (default_change_end_to_end.mjs) in the middle. What the
-- owner was told (the reach) must be what then happens in the shop.
-- One database plays both: after Apply the "shop" is put back on the old defaults, so the hourly copy has something to bring.
-- Run with tools/test-db.sh. One transaction, rolled back. Skips quietly where node isn't available.
\set ON_ERROR_STOP on
set client_min_messages = warning;
\set node `command -v node >/dev/null 2>&1 && echo on || echo off`
\if :node
\else
\echo skipped: node is not available
\quit
\endif
begin;

insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000000a1', 'owner@example.com');
insert into public.staff (user_id, name, is_owner) values ('00000000-0000-0000-0000-0000000000a1', 'Olive Owner', true);
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', true);
select public.mark_catalog();
update public.distributor_rule set enabled = true;

-- PRH first, Lunar second; DC issues default to Lunar, so DC trades follow them there.
delete from public.distributor_publisher_defaults;
insert into public.distributor_publisher_defaults (publisher_key, format, distributor) values ('dc', 'issues', 'lunar');

-- As in default_change_notes.test.sql: a catalog title saved with one distributor's code, then given another's listing.
create function pg_temp.title(p_title text, p_publisher text, p_category text, p_distributor text) returns void language sql as $$
  insert into public.items (title, issue_number, publisher, category_id, status, distributor, sku, retail_price, foc_date, release_date,
                            catalog_id, home_distributor, home_sku, catalog_category)
  values (p_title, '1', p_publisher, (select id from public.categories where slug = p_category), 'pre_order', p_distributor, p_distributor || ' ' || p_title,
          4.99, public.shop_today() + 14, public.shop_today() + 40, 9000 + (select count(*) from public.items), p_distributor, p_distributor || ' ' || p_title, p_category) $$;
create function pg_temp.listing(p_title text, p_distributor text, p_cutoff int default 14) returns void language sql as $$
  insert into public.item_listings (item_id, distributor, stock_code, price_usd, foc_date, on_sale_date)
  select id, p_distributor, p_distributor || ' ' || p_title, 4.99, public.shop_today() + p_cutoff, public.shop_today() + 40
  from public.items where title = p_title $$;
create function pg_temp.reserve(p_title text, p_quantity int) returns void language sql as $$
  insert into public.reservations (order_id, item_id, quantity, status)
  select (select max(id) from public.reservation_orders), i.id, p_quantity, 'open' from public.items i where i.title = p_title $$;
create function pg_temp.send(p_title text, p_distributor text) returns void language sql as $$
  with o as (insert into public.order_submissions (foc_date, distributor, location_id)
             values (public.shop_today() + 14, p_distributor, public.default_location_id()) returning id)
  insert into public.order_submission_lines (submission_id, item_id, quantity) select o.id, i.id, 4 from o, public.items i where i.title = p_title $$;

insert into public.customers (email, first_name, phone) values ('ann@example.com', 'Ann', '555-0001');
insert into public.reservation_orders (name, phone, email, customer_id, kind) select first_name, phone, email, id, 'pull_list' from public.customers;

-- Where the titles are, and the defaults, before a change.
create temp table was_titles (title text, distributor text);
create temp table was_ranks (key text, default_rank int);
create temp table was_publishers (publisher_key text, format text, distributor text);
create function pg_temp.remember() returns void language sql as $$
  delete from was_titles; delete from was_ranks; delete from was_publishers;
  insert into was_titles select title, distributor from public.items;
  insert into was_ranks select key, default_rank from public.distributors;
  insert into was_publishers select publisher_key, format, distributor from public.distributor_publisher_defaults $$;
-- The titles that moved since: "DC Trade to prh, …".
create function pg_temp.moved() returns text language sql as $$
  select coalesce(string_agg(i.title || ' to ' || i.distributor, ', ' order by i.title), '-')
  from public.items i join was_titles w using (title) where i.distributor is distinct from w.distributor $$;
create function pg_temp.ranks() returns text language sql as $$
  select string_agg(key || ' ' || default_rank, ', ' order by default_rank, key) from public.distributors where default_rank is not null $$;

-- One hourly copy in a shop still on the old defaults: what index.ts does with the rows sync.js reads. Returns refresh_order_choices().
create function pg_temp.hourly_copy() returns jsonb language plpgsql as $$
declare
  v_distributors jsonb := (select jsonb_agg(jsonb_build_object('key', key, 'name', name, 'status', status, 'closed_on', closed_on, 'default_rank', default_rank))
                           from public.distributors);
  v_publishers   jsonb := (select jsonb_agg(jsonb_build_object('id', id, 'publisher_key', publisher_key, 'format', format, 'distributor', distributor))
                           from public.distributor_publisher_defaults);
  v_change       jsonb := (select jsonb_agg(jsonb_build_object('id', id, 'changes', changes, 'changed_at', changed_at)) from public.default_changes);
  v_new          bigint := (select max(id) from public.default_changes);
  v_applied      text := pg_temp.ranks();
  v_refresh      jsonb;
  r              jsonb;
begin
  -- The shop as it was before the change.
  update public.distributors d set default_rank = w.default_rank from was_ranks w where w.key = d.key;
  delete from public.distributor_publisher_defaults;
  insert into public.distributor_publisher_defaults (publisher_key, format, distributor) select * from was_publishers;
  delete from public.default_changes where id = v_new;

  foreach r in array array[public.catalog_apply_distributors(v_distributors), public.catalog_apply_publisher_defaults(v_publishers),
                           public.catalog_apply_default_changes(v_change)] loop
    assert (r ->> 'failed')::int = 0, 'the copy works: ' || r;
  end loop;
  assert pg_temp.ranks() = v_applied, 'the shop has the catalog''s ranks: ' || pg_temp.ranks();
  assert pg_temp.moved() = '-', 'nothing moves before the rule runs: ' || pg_temp.moved();
  v_refresh := public.refresh_order_choices();
  assert public.settle_default_changes() = 1, 'the change is settled in the same run';
  return v_refresh;
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- DC trades to PRH. DC Trade and DC Trade Two go. DC Issue has its own default, Image Comic is no DC book, No PRH isn't
-- carried there, Too Late has PRH's cutoff behind it, and Sent is already on order from Lunar.
-- ---------------------------------------------------------------------------------------------------------------------
select pg_temp.title('DC Trade', 'DC Comics', 'trades', 'lunar'), pg_temp.title('DC Trade Two', 'DC Black Label', 'trades', 'lunar'),
       pg_temp.title('DC Issue', 'DC Comics', 'comics', 'lunar'), pg_temp.title('Image Comic', 'Image Comics', 'comics', 'prh'),
       pg_temp.title('No PRH', 'DC Comics', 'trades', 'lunar'), pg_temp.title('Too Late', 'DC Comics', 'trades', 'lunar'),
       pg_temp.title('Sent', 'DC Comics', 'trades', 'lunar');
select pg_temp.listing('DC Trade', 'prh'), pg_temp.listing('DC Trade Two', 'prh'), pg_temp.listing('DC Issue', 'prh'),
       pg_temp.listing('Image Comic', 'lunar'), pg_temp.listing('Too Late', 'prh', -1), pg_temp.listing('Sent', 'prh');
select pg_temp.reserve('DC Trade', 2), pg_temp.reserve('Sent', 3);
select pg_temp.send('Sent', 'lunar');
do $$
begin
  assert (public.refresh_order_choices() ->> 'moved')::int = 0, 'setup: every title is where the rule wants it';
  perform pg_temp.remember();
  perform public.save_default_draft(jsonb_set(public._defaults_now(), '{publishers,dc:trades}', '"prh"'), null);
  perform public.start_default_reach(1);
end $$;

select jsonb_build_object('version', version, 'base', base, 'target', target) as draft from public.default_draft \gset
\set asked `DRAFT=:'draft' node "$PULLWISE_ROOT/supabase/tests/default_change_end_to_end.mjs"`
select public.default_change_preview(:'asked') as preview \gset
\set reach `DRAFT=:'draft' PREVIEW=:'preview' node "$PULLWISE_ROOT/supabase/tests/default_change_end_to_end.mjs"`
select set_config('t.asked', :'asked', true), set_config('t.reach', :'reach', true);

do $$
declare
  v_reach jsonb := current_setting('t.reach')::jsonb;
  v_copy  jsonb;
  v_notes jsonb;
begin
  assert current_setting('t.asked')::jsonb = public.catalog_defaults() -> 'draft' -> 'changes', 'the job asks about the changes the tab shows';
  assert jsonb_array_length(v_reach) = 1 and (v_reach -> 0 ->> 'ok')::boolean, 'the one shop answered: ' || v_reach;
  assert (v_reach -> 0) @> '{"rule_on":true,"titles":2,"customers":1,"copies":2}', 'the reach: 2 titles, Ann''s 2 copies: ' || v_reach;
  assert public.catalog_save_reach(1, v_reach), 'the reach is kept';
  assert pg_temp.moved() = '-', 'checking moves nothing';

  perform public.apply_default_draft(1);
  v_copy := pg_temp.hourly_copy();
  assert pg_temp.moved() = 'DC Trade to prh, DC Trade Two to prh', 'the titles that moved: ' || pg_temp.moved();
  assert (v_copy ->> 'moved')::int = (v_reach -> 0 ->> 'titles')::int, 'as many as the reach said: ' || v_copy;
  assert (select sku from public.items where title = 'DC Trade') = 'prh DC Trade', 'ordered by the new distributor''s code';
  assert (select distributor = 'lunar' and sku = 'lunar Sent' from public.items where title = 'Sent'), 'a title on order stays with its order';

  v_notes := public.admin_startup() -> 'default_notes';
  assert jsonb_array_length(v_notes) = 1 and v_notes -> 0 -> 'reached' = v_reach -> 0 -> 'reached'
     and v_notes -> 0 -> 'reached' = '[{"what":"trades","publisher":"dc","from":null,"to":"prh"}]', 'the note shows: ' || v_notes;
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- The order, in a shop that set a place of its own for one distributor only (Indy, third). The defaults have gaps, and a
-- closed distributor between the others: Lunar is fifth, so this shop goes to Indy before Lunar. The catalog puts Lunar
-- first: the order becomes Lunar, PRH, Indy, so PRH Or Indy stays.
-- ---------------------------------------------------------------------------------------------------------------------
insert into public.distributors (key, name, status, closed_on, default_rank) values ('gone', 'Gone', 'closed', public.shop_today() - 30, 2), ('indy', 'Indy', 'active', null, 9);
update public.distributors set default_rank = 5 where key = 'lunar';
insert into public.shop_distributors (distributor, rank) values ('indy', 3);
select pg_temp.title('Lunar Or PRH', 'Image Comics', 'comics', 'prh'), pg_temp.title('Lunar Or Indy', 'Image Comics', 'comics', 'indy'),
       pg_temp.title('PRH Or Indy', 'Image Comics', 'comics', 'prh'), pg_temp.title('Sent To PRH', 'Image Comics', 'comics', 'prh');
select pg_temp.listing('Lunar Or PRH', 'lunar'), pg_temp.listing('Lunar Or Indy', 'lunar'), pg_temp.listing('PRH Or Indy', 'indy'),
       pg_temp.listing('Sent To PRH', 'lunar');
select pg_temp.reserve('Lunar Or Indy', 1), pg_temp.reserve('PRH Or Indy', 5);
select pg_temp.send('Sent To PRH', 'prh');
do $$
begin
  assert (public.refresh_order_choices() ->> 'moved')::int = 0, 'setup: every title is where the rule wants it';
  assert public._effective_choices(null) = '{"order":["prh","indy","lunar"]}', 'setup: the shop''s order: ' || public._effective_choices(null);
  perform pg_temp.remember();
  -- As the tab sends it (activeRanks() in admin/default-changes.js): the active distributors share out the places they have.
  perform public.save_default_draft(jsonb_set(public._defaults_now(), '{ranks}', '{"lunar":1,"prh":5,"indy":9}'), null);
  perform public.start_default_reach(1);
end $$;

select jsonb_build_object('version', version, 'base', base, 'target', target) as draft from public.default_draft \gset
\set asked `DRAFT=:'draft' node "$PULLWISE_ROOT/supabase/tests/default_change_end_to_end.mjs"`
select public.default_change_preview(:'asked') as preview \gset
\set reach `DRAFT=:'draft' PREVIEW=:'preview' node "$PULLWISE_ROOT/supabase/tests/default_change_end_to_end.mjs"`
select set_config('t.asked', :'asked', true), set_config('t.reach', :'reach', true);

do $$
declare
  v_reach jsonb := current_setting('t.reach')::jsonb;
  v_copy  jsonb;
  v_notes jsonb;
begin
  assert current_setting('t.asked')::jsonb = public.catalog_defaults() -> 'draft' -> 'changes', 'the job asks about the changes the tab shows';
  -- Image Comic, Lunar Or Indy (Ann's copy) and Lunar Or PRH.
  assert (v_reach -> 0) @> '{"ok":true,"rule_on":true,"titles":3,"customers":1,"copies":1}', 'the reach: 3 titles, 1 copy: ' || v_reach;
  assert public.catalog_save_reach(1, v_reach), 'the reach is kept';

  perform public.apply_default_draft(1);
  v_copy := pg_temp.hourly_copy();
  assert pg_temp.moved() = 'Image Comic to lunar, Lunar Or Indy to lunar, Lunar Or PRH to lunar', 'the titles that moved: ' || pg_temp.moved();
  assert (v_copy ->> 'moved')::int = (v_reach -> 0 ->> 'titles')::int, 'as many as the reach said: ' || v_copy;
  assert pg_temp.ranks() = 'lunar 1, prh 2, indy 3, gone 4', 'the places are 1 to n, the closed distributor last: ' || pg_temp.ranks();
  assert (select rank from public.shop_distributors where distributor = 'indy') = 3, 'the shop''s own place is left alone';

  v_notes := public.admin_startup() -> 'default_notes';
  assert jsonb_array_length(v_notes) = 2, 'both changes have a note: ' || v_notes;
  assert exists (select 1 from jsonb_array_elements(v_notes) n
                 where n -> 'reached' = v_reach -> 0 -> 'reached' and n -> 'reached' -> 0 ->> 'what' = 'order'
                   and n -> 'effective' = '{"order":["lunar","prh","indy"]}'), 'the order''s note, with the shop''s order: ' || v_notes;
end $$;

rollback;
