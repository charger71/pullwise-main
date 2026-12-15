-- Distributor settings, step 2c, task 1 (20270512000000_rule_state_upkeep.sql): a title whose order_state alone changes keeps
-- its updated_at, and a new title from the hourly copy starts in the state the shop's distributors give it.
-- Run with tools/test-db.sh. One transaction, rolled back. A failed check raises an exception.
\set ON_ERROR_STOP on
set client_min_messages = warning;
begin;

-- A catalog title row and a catalog listing row. Lunar: $4.99, cutoff in 14 days, out in 40. PRH: $5.99, 21 and 47.
create function pg_temp.day(p_days int) returns text language sql as $$ select (public.shop_today() + p_days)::text $$;
create function pg_temp.terms(p_distributor text) returns jsonb language sql as $$
  select case when p_distributor = 'prh' then jsonb_build_object('price', 5.99, 'foc', pg_temp.day(21), 'out', pg_temp.day(47))
              else jsonb_build_object('price', 4.99, 'foc', pg_temp.day(14), 'out', pg_temp.day(40)) end $$;
-- DC comics default to Lunar; everyone else's go to PRH first.
create function pg_temp.add_title(p_id bigint, p_distributor text, p_sku text, p_publisher text default 'Image Comics') returns void language plpgsql as $$
declare
  t jsonb := pg_temp.terms(p_distributor);
  r jsonb;
begin
  r := public.catalog_apply(jsonb_build_array(jsonb_build_object(
    'id', p_id, 'title', 'T' || p_id, 'issue_number', '1', 'publisher', p_publisher, 'category_slug', 'comics', 'distributor', p_distributor,
    'sku', p_sku, 'retail_price', t -> 'price', 'foc_date', t -> 'foc', 'release_date', t -> 'out', 'status', 'pre_order')));
  assert (r ->> 'inserted')::int = 1, format('setup: title %s is inserted: %s', p_id, r);
end $$;
create function pg_temp.add_listing(p_id bigint, p_distributor text, p_code text) returns void language plpgsql as $$
declare
  t jsonb := pg_temp.terms(p_distributor);
  r jsonb;
begin
  r := public.catalog_apply_listings(jsonb_build_array(jsonb_build_object(
    'item_id', p_id, 'distributor', p_distributor, 'stock_code', p_code, 'price_usd', t -> 'price', 'foc_date', t -> 'foc', 'on_sale_date', t -> 'out')));
  assert (r ->> 'inserted')::int = 1, format('setup: listing %s is inserted: %s', p_code, r);
end $$;
-- What a title holds: "distributor code state" ("-" for null).
create function pg_temp.holds(p_id bigint) returns text language sql as $$
  select concat_ws(' ', coalesce(distributor, '-'), coalesce(sku, '-'), order_state) from public.items where catalog_id = p_id $$;
-- now() stands still inside this transaction, so a move of updated_at shows as it leaving this old time.
create function pg_temp.age() returns void language plpgsql as $$
begin
  alter table public.items disable trigger items_touch;
  update public.items set updated_at = '2020-01-01 00:00:00+00';
  alter table public.items enable trigger items_touch;
end $$;
create function pg_temp.touched() returns text language sql as $$
  select string_agg(title, ', ' order by title) from public.items where updated_at > '2020-01-01 00:00:00+00' $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- _distributor_state
-- ---------------------------------------------------------------------------------------------------------------------
do $$
begin
  insert into public.distributors (key, name, status) values ('gone', 'Gone', 'closed'), ('soon', 'Soon', 'coming_soon');
  assert public._distributor_state(null) = 'order', 'no distributor: order';
  assert public._distributor_state('other') = 'order', 'Other: order';
  assert public._distributor_state('lunar') = 'order', 'active, no setting: order';
  assert public._distributor_state('gone') = 'ask', 'closed, no setting: ask';
  assert public._distributor_state('soon') = 'ask', 'coming soon, no setting: ask';

  insert into public.shop_distributors (distributor, rank) values ('lunar', 1);
  assert public._distributor_state('lunar') = 'order', 'active, only a rank set: order';
  update public.shop_distributors set mode = 'order';
  assert public._distributor_state('lunar') = 'order', 'mode order: order';
  update public.shop_distributors set mode = 'ask_in_store';
  assert public._distributor_state('lunar') = 'ask', 'mode ask_in_store: ask';
  update public.shop_distributors set mode = 'hide';
  assert public._distributor_state('lunar') = 'hide', 'mode hide: hide';
  insert into public.shop_distributors (distributor, mode) values ('gone', 'order');
  assert public._distributor_state('gone') = 'ask', 'closed, mode order: still ask';
  update public.shop_distributors set mode = 'hide' where distributor = 'gone';
  assert public._distributor_state('gone') = 'hide', 'closed, mode hide: hide';
  delete from public.shop_distributors;

  assert not has_function_privilege('anon', 'public._distributor_state(text)', 'execute')
     and not has_function_privilege('authenticated', 'public._distributor_state(text)', 'execute'), 'only other functions call it';
  assert not has_function_privilege('anon', 'public.catalog_apply(jsonb)', 'execute')
     and not has_function_privilege('authenticated', 'public.catalog_apply(jsonb)', 'execute')
     and has_function_privilege('service_role', 'public.catalog_apply(jsonb)', 'execute'), 'catalog_apply keeps its grants';
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- A new title's state, before the rule runs
-- ---------------------------------------------------------------------------------------------------------------------
do $$
begin
  -- Rule off: the shop's settings do nothing.
  insert into public.shop_distributors (distributor, mode) values ('lunar', 'hide');
  perform pg_temp.add_title(1, 'lunar', 'L1');
  perform pg_temp.add_title(2, 'prh', 'P2');
  assert pg_temp.holds(1) = 'lunar L1 order', 'off: a Lunar title is order: ' || pg_temp.holds(1);
  assert pg_temp.holds(2) = 'prh P2 order', 'off: a PRH title is order: ' || pg_temp.holds(2);

  update public.shop_distributors set mode = 'ask_in_store';
  update public.distributor_rule set enabled = true, changed_at = now();
  perform pg_temp.add_title(3, 'lunar', 'L3');
  perform pg_temp.add_title(4, 'prh', 'P4');
  perform pg_temp.add_title(5, 'other', 'O5');
  perform pg_temp.add_title(6, null, null);
  assert pg_temp.holds(3) = 'lunar L3 ask', 'on, Lunar ask in store: a new Lunar title is ask: ' || pg_temp.holds(3);
  assert pg_temp.holds(4) = 'prh P4 order', 'on: a new PRH title is order: ' || pg_temp.holds(4);
  assert pg_temp.holds(5) = 'other O5 order', 'on: a new Other title is order: ' || pg_temp.holds(5);
  assert pg_temp.holds(6) = '- - order', 'on: a new title without a distributor is order: ' || pg_temp.holds(6);
  -- Another title has the row's code, so the new one is inserted without a distributor.
  perform pg_temp.add_title(7, 'lunar', 'L3');
  assert pg_temp.holds(7) = '- - order', 'the state follows the distributor inserted, not the row''s: ' || pg_temp.holds(7);

  -- The rule has no listing for these two, so they are always orderable: no code, or a listing that is another title's.
  perform pg_temp.add_title(11, 'lunar', null);
  assert pg_temp.holds(11) = 'lunar - order', 'a new Lunar title without a code is order: ' || pg_temp.holds(11);
  perform pg_temp.add_title(12, 'lunar', 'L12');
  update public.items set sku = 'L12-NEW' where catalog_id = 12; -- its first listing stays with it
  perform pg_temp.add_title(13, 'lunar', 'L12');
  assert pg_temp.holds(13) = 'lunar L12 order', 'a new Lunar title whose listing is another title''s is order: ' || pg_temp.holds(13);
  assert (select i.catalog_id from public.item_listings l join public.items i on i.id = l.item_id where l.stock_code = 'L12') = 12,
    'setup: the listing is still the other title''s';

  update public.shop_distributors set mode = 'hide';
  perform pg_temp.add_title(8, 'lunar', 'L8');
  assert pg_temp.holds(8) = 'lunar L8 hide', 'on, Lunar hidden: a new Lunar title is hide: ' || pg_temp.holds(8);
  assert pg_temp.holds(3) = 'lunar L3 ask', 'titles already there wait for the rule: ' || pg_temp.holds(3);
end $$;

-- PRH lists the title too: the rule sends it there.
set local request.jwt.claim.role = 'service_role';
do $$
begin
  update public.shop_distributors set mode = 'ask_in_store';
  perform pg_temp.add_title(9, 'lunar', 'L9');
  perform pg_temp.add_listing(9, 'prh', 'P9');
  assert pg_temp.holds(9) = 'lunar L9 ask', 'the listing alone changes nothing: ' || pg_temp.holds(9);
  perform pg_temp.age();
  perform public.refresh_order_choices();
  assert pg_temp.holds(9) = 'prh P9 order', 'after the rule it is ordered from PRH: ' || pg_temp.holds(9);
  assert pg_temp.holds(3) = 'lunar L3 ask', 'a title only Lunar lists agrees with the rule: ' || pg_temp.holds(3);
  assert pg_temp.holds(11) = 'lunar - order', 'the rule agrees about a title without a code: ' || pg_temp.holds(11);
  assert pg_temp.holds(13) = 'lunar L12 order', 'and about one whose listing is another title''s: ' || pg_temp.holds(13);
  -- T1 (order to ask) and T8 (hide to ask) changed state in the same run and kept their time.
  assert pg_temp.holds(1) = 'lunar L1 ask' and pg_temp.holds(8) = 'lunar L8 ask', 'the others follow the setting';
  assert pg_temp.touched() = 'T9', 'only the title that moved has a new updated_at: ' || coalesce(pg_temp.touched(), 'none');
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- updated_at
-- ---------------------------------------------------------------------------------------------------------------------
do $$
declare
  f text;
begin
  -- Lunar back on, then off again. T10 is DC, so it moves to Lunar and back to PRH; T9 stays with PRH.
  perform pg_temp.add_title(10, 'lunar', 'L10', 'DC Comics');
  perform pg_temp.add_listing(10, 'prh', 'P10');
  perform public.apply_order_choices();
  assert pg_temp.holds(10) = 'prh P10 order', 'setup: Lunar is off, so PRH: ' || pg_temp.holds(10);

  perform pg_temp.age();
  delete from public.shop_distributors;
  assert public.apply_order_choices() = 1, 'Lunar on: one title moves';
  assert pg_temp.holds(10) = 'lunar L10 order', 'Lunar on: the DC title: ' || pg_temp.holds(10);
  assert pg_temp.holds(3) = 'lunar L3 order', 'Lunar on: its other titles are order again: ' || pg_temp.holds(3);
  assert pg_temp.touched() = 'T10', 'a title that moves to another distributor has a new updated_at: ' || coalesce(pg_temp.touched(), 'none');

  insert into public.shop_distributors (distributor, mode) values ('lunar', 'ask_in_store');
  perform public.apply_order_choices();
  perform pg_temp.age();
  update public.shop_distributors set mode = 'hide';
  assert public.apply_order_choices() = 0 and pg_temp.holds(3) = 'lunar L3 hide', 'only states change: ' || pg_temp.holds(3);
  assert pg_temp.touched() is null, 'a run that only changes states leaves every updated_at: ' || pg_temp.touched();

  -- Anything else is an edit.
  update public.items set title = 'T3' where catalog_id = 3;
  assert pg_temp.touched() = 'T3', 'a save that isn''t about the state moves updated_at';
  foreach f in array array['distributor = ''prh''', 'sku = ''L3-NEW''', 'retail_price = null', 'foc_date = null', 'release_date = release_date + 7'] loop
    perform pg_temp.age();
    execute format('update public.items set order_state = case order_state when ''hide'' then ''ask'' else ''hide'' end, %s where catalog_id = 3', f);
    assert pg_temp.touched() = 'T3', 'the state together with ' || f || ' moves updated_at';
  end loop;
end $$;

rollback;
