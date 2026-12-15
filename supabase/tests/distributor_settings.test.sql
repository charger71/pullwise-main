-- Distributor settings, step 2c, task 2 (20270513000000_distributor_settings.sql): the owner's settings, what turning a distributor
-- off would do, and the history. Run with tools/test-db.sh. One transaction, rolled back. A failed check raises an exception.
\set ON_ERROR_STOP on
set client_min_messages = warning;
begin;

insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'owner@example.com'),
  ('00000000-0000-0000-0000-0000000000a2', 'staff@example.com'),
  ('00000000-0000-0000-0000-0000000000c1', 'customer@example.com');
insert into public.staff (user_id, name, is_owner) values
  ('00000000-0000-0000-0000-0000000000a1', 'Olive Owner', true),
  ('00000000-0000-0000-0000-0000000000a2', 'Sam Staff', false);

-- As in order_choices.test.sql: a catalog title saved with one distributor's code, then given the other's listing.
-- Lunar: $4.99, cutoff in 14 days, out in 40. PRH: $5.99, cutoff in 21 days, out in 47.
create function pg_temp.title(p_title text, p_publisher text, p_category text, p_distributor text) returns void language sql as $$
  insert into public.items (title, issue_number, publisher, category_id, status, distributor, sku, retail_price, foc_date, release_date,
                            catalog_id, home_distributor, home_sku, catalog_category)
  values (p_title, '1', p_publisher, (select id from public.categories where slug = p_category), 'pre_order', p_distributor, p_distributor || ' ' || p_title,
          case when p_distributor = 'prh' then 5.99 else 4.99 end,
          public.shop_today() + case when p_distributor = 'prh' then 21 else 14 end,
          public.shop_today() + case when p_distributor = 'prh' then 47 else 40 end,
          9000 + (select count(*) from public.items), p_distributor, p_distributor || ' ' || p_title, p_category) $$;
create function pg_temp.listing(p_title text, p_distributor text) returns void language sql as $$
  insert into public.item_listings (item_id, distributor, stock_code, price_usd, foc_date, on_sale_date)
  select id, p_distributor, p_distributor || ' ' || p_title, case when p_distributor = 'prh' then 5.99 else 4.99 end,
         public.shop_today() + case when p_distributor = 'prh' then 21 else 14 end,
         public.shop_today() + case when p_distributor = 'prh' then 47 else 40 end
  from public.items where title = p_title $$;
create function pg_temp.id(p_title text) returns bigint language sql as $$ select id from public.items where title = p_title $$;
-- What the title holds: "distributor price cutoff release state", the dates as days from today.
create function pg_temp.holds(p_title text) returns text language sql as $$
  select concat_ws(' ', distributor, retail_price, foc_date - public.shop_today(), release_date - public.shop_today(), order_state)
         || case when sku = distributor || ' ' || title then '' else ' code ' || sku end
  from public.items where title = p_title $$;
create function pg_temp.become(p_user text) returns void language sql as $$
  select set_config('request.jwt.claim.sub', case p_user when 'owner' then '00000000-0000-0000-0000-0000000000a1'
    when 'staff' then '00000000-0000-0000-0000-0000000000a2' else '00000000-0000-0000-0000-0000000000c1' end, true) $$;
-- The error a call ends with, as "code message"; null when it works (its changes then stay).
create function pg_temp.error(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return null;
exception when others then
  return sqlstate || ' ' || sqlerrm;
end $$;
create function pg_temp.history() returns int language sql as $$ select count(*)::int from public.staff_audit where table_name = 'distributor_settings' $$;
create function pg_temp.last_change() returns jsonb language sql as $$
  select summary from public.staff_audit where table_name = 'distributor_settings' order by id desc limit 1 $$;
create function pg_temp.distributor(p_key text) returns jsonb language sql as $$
  select d from jsonb_array_elements(public.distributor_settings() -> 'distributors') d where d ->> 'key' = p_key $$;
create function pg_temp.publisher(p_key text) returns jsonb language sql as $$
  select p from jsonb_array_elements(public.distributor_settings() -> 'publishers') p where p ->> 'key' = p_key $$;
create function pg_temp.reservations() returns text language sql as $$
  select string_agg(concat_ws(' ', r.id, r.order_id, r.item_id, r.quantity, r.status), ', ' order by r.id) from public.reservations r $$;

select pg_temp.title('Both', 'Image Comics', 'comics', 'lunar'), pg_temp.title('Lunar Only', 'Image Comics', 'comics', 'lunar'),
       pg_temp.title('Sent', 'Image Comics', 'comics', 'lunar'), pg_temp.title('Prh Only', 'Image Comics', 'comics', 'prh'),
       pg_temp.title('DC Trade', 'DC Black Label', 'trades', 'lunar');
select pg_temp.listing('Both', 'prh'), pg_temp.listing('DC Trade', 'prh');

-- Lunar Only: Ann has 3 copies on two orders, a guest 2, and the store wants 3. Sent: 4 copies ordered, and the store's.
insert into public.customers (email, first_name, phone) values ('ann@example.com', 'Ann', '555-0001');
insert into public.reservation_orders (name, phone, email, customer_id, kind) values
  ('Ann', '555-0001', 'ann@example.com', (select id from public.customers where name = 'Ann'), 'pull_list'),
  ('Ann', '555-0001', 'ann@example.com', (select id from public.customers where name = 'Ann'), 'order'),
  ('Guest', '555-0002', 'guest@example.com', null, 'order');
insert into public.reservations (order_id, item_id, quantity, status)
select o.id, pg_temp.id(v.title), v.quantity, v.status::public.reservation_status
from (values ('Ann', 'pull_list', 'Lunar Only', 2, 'open'), ('Ann', 'order', 'Lunar Only', 1, 'open'), ('Guest', 'order', 'Lunar Only', 2, 'open'),
             ('Ann', 'pull_list', 'Sent', 4, 'ordered'), ('Guest', 'order', 'Sent', 1, 'open'),
             ('Ann', 'pull_list', 'Both', 6, 'open')) v (name, kind, title, quantity, status)
join public.reservation_orders o on o.name = v.name and o.kind = v.kind;
insert into public.shop_order_lines (item_id, quantity, status) values
  (pg_temp.id('Lunar Only'), 3, 'open'), (pg_temp.id('Sent'), 2, 'open'), (pg_temp.id('Both'), 8, 'open');
insert into public.order_submissions (foc_date, distributor, location_id) values (public.shop_today() + 14, 'lunar', public.default_location_id());
insert into public.order_submission_lines (submission_id, item_id, quantity) select max(id), pg_temp.id('Sent'), 4 from public.order_submissions;

-- ---------------------------------------------------------------------------------------------------------------------
-- Who may call them
-- ---------------------------------------------------------------------------------------------------------------------
create temp table calls (sql text);
insert into calls values ('select public.distributor_settings()'), ('select * from public.distributor_publishers()'),
  ('select public.distributor_off_preview(''lunar'')'), ('select public.set_shop_distributor(''lunar'', ''hide'')'),
  ('select public.set_shop_distributor_order(null)'), ('select public.set_shop_publisher_choice(''dc'', ''trades'', ''prh'')');
grant select on calls to authenticated;
set local role authenticated;
set local request.jwt.claim.role = 'authenticated';
do $$
declare
  c record;
begin
  for c in select sql from calls loop
    perform pg_temp.become('customer');
    assert pg_temp.error(c.sql) = '42501 Owners only.', format('a customer is refused: %s gave %s', c.sql, pg_temp.error(c.sql));
    perform pg_temp.become('staff');
    assert pg_temp.error(c.sql) = '42501 Owners only.', format('staff who are not an owner are refused: %s gave %s', c.sql, pg_temp.error(c.sql));
  end loop;
  perform pg_temp.become('owner');
  assert (public.distributor_settings() ->> 'enabled')::boolean = false, 'an owner may read the settings, and the rule is off';
  assert pg_temp.error('select public._title_sent(1)') like '42501 permission denied%', '_title_sent is internal';
  assert pg_temp.error('select public._distributor_settings_hold()') like '42501 permission denied%', '_distributor_settings_hold is internal';
  assert pg_temp.error('select public._distributor_settings_save(''[]'')') like '42501 permission denied%', '_distributor_settings_save is internal';
  assert pg_temp.error('select * from public._publisher_names()') like '42501 permission denied%', '_publisher_names is internal';
end $$;
reset role;
do $$
begin
  assert not has_function_privilege('anon', 'public.distributor_settings()', 'execute')
     and not has_function_privilege('anon', 'public.distributor_publishers()', 'execute')
     and not has_function_privilege('anon', 'public.distributor_off_preview(text)', 'execute')
     and not has_function_privilege('anon', 'public.set_shop_distributor(text, text)', 'execute')
     and not has_function_privilege('anon', 'public.set_shop_distributor_order(text[])', 'execute')
     and not has_function_privilege('anon', 'public.set_shop_publisher_choice(text, text, text)', 'execute'), 'visitors can''t call any of them';
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- The rule is off: the settings can be read but not changed
-- ---------------------------------------------------------------------------------------------------------------------
do $$
declare
  v_off constant text := 'P0001 Distributor choices aren''t turned on for this shop yet.';
begin
  assert pg_temp.error('select public.set_shop_distributor(''lunar'', ''hide'')') = v_off, 'rule off: a mode is refused';
  assert pg_temp.error('select public.set_shop_distributor_order(''{lunar,prh}'')') = v_off, 'rule off: an order is refused';
  assert pg_temp.error('select public.set_shop_publisher_choice(''dc'', ''trades'', ''prh'')') = v_off, 'rule off: a publisher choice is refused';
  assert not exists (select 1 from public.shop_distributors) and not exists (select 1 from public.shop_publisher_choices) and pg_temp.history() = 0,
    'rule off: nothing is written';
  assert (select jsonb_agg(d ->> 'key') from jsonb_array_elements(public.distributor_settings() -> 'distributors') d) = '["prh", "lunar"]',
    'the distributors in the default order, without Other: ' || (public.distributor_settings() ->> 'distributors');
  assert pg_temp.distributor('lunar') = '{"key": "lunar", "name": "Lunar", "status": "active", "titles": 4, "mode": "order", "set_mode": null, "rank": 2, "set_rank": null}',
    'Lunar without a setting: ' || pg_temp.distributor('lunar')::text;
  assert public.distributor_settings() -> 'last' = 'null', 'never changed: last is null';
end $$;

select public.set_order_rule(true);
do $$
begin
  assert (public.distributor_settings() ->> 'enabled')::boolean, 'the rule is on';
  assert pg_temp.holds('Both') = 'prh 5.99 21 47 order', 'setup: Both follows the default order, PRH first: ' || pg_temp.holds('Both');
  assert pg_temp.holds('DC Trade') = 'lunar 4.99 14 40 order', 'setup: DC trades are Lunar''s by default: ' || pg_temp.holds('DC Trade');
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- _title_sent
-- ---------------------------------------------------------------------------------------------------------------------
savepoint before_sent;
do $$
declare
  v_item bigint := pg_temp.id('Lunar Only');
  v_loc2 bigint;
  v_sub  bigint;
begin
  assert public._title_sent(pg_temp.id('Sent')), 'copies sent and the title not out: sent';
  assert not public._title_sent(v_item) and public._title_sent(null) = false, 'nothing sent, or no title: not sent';
  update public.reservations set status = 'ordered' where item_id = v_item;
  update public.shop_order_lines set status = 'ordered' where item_id = v_item;
  assert public._title_locked(v_item) and not public._title_sent(v_item), 'copies marked ordered by hand lock a title but were not sent';

  insert into public.order_submissions (distributor, location_id, submitted_at) values ('lunar', public.default_location_id(), now() - interval '3 days') returning id into v_sub;
  insert into public.order_submission_lines (submission_id, item_id, quantity) values (v_sub, v_item, 4);
  assert public._title_sent(v_item), 'a number sent: sent';
  insert into public.order_submissions (distributor, location_id, submitted_at) values ('lunar', public.default_location_id(), now() - interval '2 days') returning id into v_sub;
  insert into public.order_submission_lines (submission_id, item_id, quantity) values (v_sub, v_item, 0);
  assert not public._title_sent(v_item), 'the latest number sent is 0: not sent';
  insert into public.locations (name) values ('Second') returning id into v_loc2;
  insert into public.order_submissions (distributor, location_id, submitted_at) values ('lunar', v_loc2, now() - interval '4 days') returning id into v_sub;
  insert into public.order_submission_lines (submission_id, item_id, quantity) values (v_sub, v_item, 1);
  assert public._title_sent(v_item), 'another location still has copies sent: sent';
  update public.items set status = 'available' where id = v_item;
  assert not public._title_sent(v_item), 'the title is out: no longer waiting on what was sent';
end $$;
rollback to before_sent;

-- ---------------------------------------------------------------------------------------------------------------------
-- What turning a distributor off would do
-- ---------------------------------------------------------------------------------------------------------------------
do $$
declare
  v jsonb;
begin
  v := public.distributor_off_preview('lunar');
  assert v = '{"titles": 4, "also": [{"name": "PRH", "titles": 2}], "also_total": 2, "only": 2, "customers": 2, "copies": 5, "store_copies": 3, "last_one": false}',
    'turning Lunar off: ' || v::text;
  assert (v ->> 'titles')::int = (pg_temp.distributor('lunar') ->> 'titles')::int, 'the same number of titles as the settings show';

  -- Hidden, canceled and withdrawn titles don't count, but customers' copies of a hidden title do. A title withdrawn by PRH is Lunar's alone.
  update public.items set hidden = true where title = 'Lunar Only';
  v := public.distributor_off_preview('lunar');
  assert v ->> 'titles' = '3' and v ->> 'only' = '1' and v ->> 'copies' = '5' and v ->> 'customers' = '2' and v ->> 'store_copies' = '3', 'a hidden title is left out, but not its copies: ' || v::text;
  assert pg_temp.distributor('lunar') ->> 'titles' = '3', 'and out of the settings'' number';
  update public.items set hidden = false where title = 'Lunar Only';
  update public.item_listings set withdrawn_on = public.shop_today() where stock_code in ('lunar Sent', 'prh Both');
  v := public.distributor_off_preview('lunar');
  assert v ->> 'titles' = '3' and v ->> 'also_total' = '1' and v ->> 'only' = '2' and v ->> 'copies' = '11' and v ->> 'store_copies' = '11', 'withdrawn listings are left out: ' || v::text;
  assert pg_temp.distributor('lunar') ->> 'titles' = '3' and pg_temp.distributor('prh') ->> 'titles' = '2', 'and out of the settings'' numbers';
  update public.item_listings set withdrawn_on = null where stock_code in ('lunar Sent', 'prh Both');

  -- A title with two of Lunar's codes counts once.
  insert into public.item_listings (item_id, distributor, stock_code) values (pg_temp.id('Lunar Only'), 'lunar', 'lunar second code');
  v := public.distributor_off_preview('lunar');
  assert v ->> 'titles' = '4' and v ->> 'only' = '2' and v ->> 'copies' = '5', 'two codes, one title: ' || v::text;
  assert pg_temp.distributor('lunar') ->> 'titles' = '4', 'one title in the settings too';
  delete from public.item_listings where stock_code = 'lunar second code';

  -- PRH already off.
  insert into public.shop_distributors (distributor, mode) values ('prh', 'ask_in_store');
  v := public.distributor_off_preview('lunar');
  assert v ->> 'last_one' = 'true' and v -> 'also' = '[]' and v ->> 'also_total' = '0' and v ->> 'only' = '4' and v ->> 'copies' = '11', 'with PRH off already: ' || v::text;
  delete from public.shop_distributors;

  assert pg_temp.error('select public.distributor_off_preview(''nobody'')') = 'P0001 Pick a distributor.', 'an unknown distributor is refused';
  assert pg_temp.error('select public.distributor_off_preview(''other'')') = 'P0001 Pick a distributor.', 'Other can''t be turned off';
  assert pg_temp.error('select public.distributor_off_preview(null)') = 'P0001 Pick a distributor.', 'no distributor is refused';
end $$;

-- The sent titles it leaves out are the ones _title_sent names, also with several locations, a latest number of 0 and a title that is out.
savepoint before_agree;
do $$
declare
  v_loc2 bigint;
  v_sub  bigint;
  v      jsonb;
begin
  insert into public.locations (name) values ('Second') returning id into v_loc2;
  perform pg_temp.title('S' || n, 'Image Comics', 'comics', 'lunar') from generate_series(1, 5) n;
  insert into public.reservations (order_id, item_id, quantity) select o.id, i.id, 10 from public.reservation_orders o, public.items i where o.name = 'Guest' and i.title ~ '^S\d$';
  -- S1 sent then set to 0; S2 the same, but the second location still has copies; S3 sent and out; S4 0 then 2; S5 nothing.
  insert into public.order_submissions (distributor, location_id, submitted_at) values ('lunar', public.default_location_id(), now() - interval '3 days') returning id into v_sub;
  insert into public.order_submission_lines (submission_id, item_id, quantity)
  values (v_sub, pg_temp.id('S1'), 4), (v_sub, pg_temp.id('S2'), 4), (v_sub, pg_temp.id('S3'), 4), (v_sub, pg_temp.id('S4'), 0);
  insert into public.order_submissions (distributor, location_id, submitted_at) values ('lunar', v_loc2, now() - interval '4 days') returning id into v_sub;
  insert into public.order_submission_lines (submission_id, item_id, quantity) values (v_sub, pg_temp.id('S2'), 1);
  insert into public.order_submissions (distributor, location_id, submitted_at) values ('lunar', public.default_location_id(), now() - interval '2 days') returning id into v_sub;
  insert into public.order_submission_lines (submission_id, item_id, quantity) values (v_sub, pg_temp.id('S1'), 0), (v_sub, pg_temp.id('S2'), 0), (v_sub, pg_temp.id('S4'), 2);
  update public.items set status = 'available' where title = 'S3';
  assert (select string_agg(title, ' ' order by title) from public.items where title ~ '^S\d$' and public._title_sent(id)) = 'S2 S4', 'setup: S2 and S4 are sent';
  v := public.distributor_off_preview('lunar');
  assert (v ->> 'copies')::int = 5 + 30, 'S1, S3 and S5 count, S2 and S4 don''t: ' || v::text;
  assert (v ->> 'copies')::int = (select sum(r.quantity) from public.reservations r join public.items i on i.id = r.item_id
                                  where r.status = 'open' and (i.title ~ '^S\d$' or i.title in ('Sent', 'Lunar Only')) and not public._title_sent(i.id)),
    'the same titles as _title_sent leaves';
end $$;
rollback to before_agree;

-- customers and copies are what Can't Order will list for the titles that stop being orderable: one title for each way a title can
-- stop, or not, compared with what really happens. store_copies are the store's open copies on the same titles that stop being
-- ordered. First with PRH in use, then with PRH off already.
savepoint before_cant;
select pg_temp.title(t, 'DC Comics', 'comics', 'lunar')
from unnest(array['Hidden', 'Sent Reorder', 'By Hand', 'Sent Both', 'Moves', 'Withdrawn', 'All Withdrawn', 'Gone Before', 'Other Held', 'Out', 'Canceled', 'Taken']) t;
select pg_temp.listing(t, 'prh') from unnest(array['By Hand', 'Sent Both', 'Moves', 'Withdrawn', 'Other Held', 'Taken']) t;
insert into public.reservation_orders (name, phone, kind) select 'Person ' || n, '555-1' || n, 'order' from generate_series(1, 30) n;
-- The number is the copies: each line its own, and each its own guest.
insert into public.reservations (order_id, item_id, quantity, status, reorder)
select o.id, pg_temp.id(v.title), v.n, v.status::public.reservation_status, v.reorder
from (values ('Hidden', 1, 'open', false), ('Hidden', 2, 'open', true), ('Sent Reorder', 3, 'open', false), ('Sent Reorder', 4, 'open', true),
             ('By Hand', 5, 'ordered', false), ('By Hand', 6, 'open', false), ('By Hand', 7, 'open', true),
             ('Sent Both', 8, 'open', false), ('Sent Both', 9, 'open', true), ('Moves', 10, 'open', false), ('Moves', 11, 'open', true),
             ('Withdrawn', 12, 'ordered', false), ('Withdrawn', 13, 'open', false), ('All Withdrawn', 14, 'ordered', false), ('All Withdrawn', 15, 'open', false),
             ('Gone Before', 16, 'open', false), ('Other Held', 17, 'ordered', false), ('Other Held', 18, 'open', false), ('Out', 19, 'open', true),
             ('Canceled', 20, 'open', false), ('Taken', 21, 'open', false)) v (title, n, status, reorder)
join public.reservation_orders o on o.name = 'Person ' || v.n;
insert into public.order_submissions (distributor, location_id) values ('lunar', public.default_location_id());
insert into public.order_submission_lines (submission_id, item_id, quantity)
select max(s.id), pg_temp.id(t), 5 from public.order_submissions s, unnest(array['Sent Reorder', 'Sent Both', 'Out']) t group by t;
-- The store's copies: a hidden title and one held by copies marked ordered by hand stop being ordered; one that moves, or was sent, doesn't.
insert into public.shop_order_lines (item_id, quantity, status)
select pg_temp.id(v.title), v.n, 'open' from (values ('Hidden', 22), ('By Hand', 23), ('Moves', 24), ('Sent Both', 25)) v (title, n);
update public.items set hidden = true where title = 'Hidden';
update public.items set status = 'available' where title = 'Out';
update public.items set status = 'canceled' where title = 'Canceled';
update public.items set distributor = 'prh', sku = 'prh Other Held' where title = 'Other Held'; -- on order from PRH, which then withdraws it
update public.item_listings set withdrawn_on = public.shop_today() where stock_code in ('lunar Withdrawn', 'lunar All Withdrawn', 'lunar Gone Before', 'prh Other Held');
select pg_temp.title('Holder', 'DC Comics', 'comics', null);
update public.items set distributor = 'prh', sku = 'prh Taken' where title = 'Holder'; -- the listing stays with Taken
create function pg_temp.cant_order(p_titles bigint[], out customers bigint, out copies bigint) language sql as $$
  select count(distinct coalesce(-o.customer_id, o.id)), coalesce(sum(r.quantity), 0)
  from public.reservations r join public.items i on i.id = r.item_id join public.reservation_orders o on o.id = r.order_id
  where r.status = 'open' and i.status <> 'canceled' and i.order_state <> 'order' and (r.reorder or not public._title_sent(i.id)) and i.id = any (p_titles) $$;
-- The store's open copies that stop being ordered: on a title that waits (_order_waits), so the order screens leave them out.
create function pg_temp.cant_store(p_titles bigint[]) returns bigint language sql as $$
  select coalesce(sum(s.quantity), 0)
  from public.shop_order_lines s join public.items i on i.id = s.item_id
  where s.status = 'open' and i.status <> 'canceled' and i.order_state <> 'order' and not public._title_sent(i.id) and i.id = any (p_titles) $$;
do $$
declare
  v           jsonb;
  v_prh       text;
  v_orderable bigint[];
  c           record;
begin
  foreach v_prh in array array['order', 'ask_in_store'] loop
    perform public.set_shop_distributor('prh', v_prh);
    v_orderable := (select array_agg(id) from public.items where order_state = 'order' and title <> 'Taken');
    v := public.distributor_off_preview('lunar');
    perform public.set_shop_distributor('lunar', 'ask_in_store');
    c := pg_temp.cant_order(v_orderable);
    -- Lunar Only's 3, Hidden's 22 and By Hand's 23; with PRH off, Both's 8 and Moves' 24 too.
    assert (v ->> 'store_copies')::bigint = pg_temp.cant_store(v_orderable)
       and pg_temp.cant_store(v_orderable) = case v_prh when 'order' then 48 else 80 end,
      format('PRH on %s: the store''s copies that stop being ordered are %s, the preview said %s', v_prh, pg_temp.cant_store(v_orderable), v);
    if v_prh = 'order' then
      -- Lunar Only's 5, then 1 + 2 + 4 + 6 + 7 + 9 + 13 + 15 + 19.
      assert c.copies = 81 and c.customers = 11, format('setup, PRH on: %s', c);
      assert pg_temp.holds('Taken') = 'lunar 4.99 14 40 ask', 'Taken stays with Lunar, as PRH''s code is another title''s: ' || pg_temp.holds('Taken');
      assert pg_temp.holds('By Hand') = 'lunar 4.99 14 40 ask' and pg_temp.holds('Moves') = 'prh 5.99 21 47 order' and pg_temp.holds('Other Held') like 'prh % order', 'setup: By Hand stays, Moves moves, Other Held is still orderable';
    end if;
    -- With PRH on, Taken's 21 copies are the one case the preview leaves out, as its comment says. With PRH off Taken is Lunar's alone.
    assert (v ->> 'copies')::bigint = c.copies + case v_prh when 'order' then 0 else 21 end
       and (v ->> 'customers')::bigint = c.customers + case v_prh when 'order' then 0 else 1 end, format('PRH on %s: Can''t Order lists %s, the preview said %s', v_prh, c, v);
    perform public.set_shop_distributor('lunar', null);
  end loop;
end $$;
rollback to before_cant;

-- ---------------------------------------------------------------------------------------------------------------------
-- A distributor off and on
-- ---------------------------------------------------------------------------------------------------------------------
do $$
declare
  v        jsonb;
  v_before text := pg_temp.reservations();
begin
  v := public.set_shop_distributor('lunar', 'ask_in_store');
  assert v ->> 'moved' = '1' and v -> 'settings' = public.distributor_settings(), 'one title moves, and the settings come back: ' || v::text;
  assert pg_temp.distributor('lunar') ->> 'mode' = 'ask_in_store' and pg_temp.distributor('lunar') ->> 'set_mode' = 'ask_in_store', 'Lunar is on ask in store: ' || pg_temp.distributor('lunar')::text;
  assert pg_temp.holds('Lunar Only') = 'lunar 4.99 14 40 ask', 'Lunar Only can''t be ordered: ' || pg_temp.holds('Lunar Only');
  assert pg_temp.holds('DC Trade') = 'prh 5.99 21 47 order', 'DC Trade moves to PRH: ' || pg_temp.holds('DC Trade');
  assert pg_temp.holds('Sent') = 'lunar 4.99 14 40 ask', 'Sent keeps its distributor: ' || pg_temp.holds('Sent');
  assert pg_temp.reservations() = v_before, 'reservations are unchanged';
  assert pg_temp.history() = 1 and pg_temp.last_change() = '[{"key": "lunar", "label": "Lunar", "changed": {"mode": {"from": "default:order", "to": "ask_in_store"}}}]',
    'one history row: ' || pg_temp.last_change()::text;
  assert (select user_id = auth.uid() and staff_name = 'Olive Owner' and action = 'update' and row_count = 1 from public.staff_audit where table_name = 'distributor_settings'), 'who and what';
  assert public.distributor_settings() -> 'last' = jsonb_build_object('at', now(), 'by', 'Olive Owner'), 'last changed by: ' || (public.distributor_settings() ->> 'last');

  perform public.set_shop_distributor('lunar', 'ask_in_store');
  assert pg_temp.history() = 1, 'the value already stored writes no history';
  perform public.set_shop_distributor('lunar', 'hide');
  assert pg_temp.holds('Lunar Only') like '% hide' and pg_temp.history() = 2 and pg_temp.last_change() #> '{0,changed,mode}' = '{"from": "ask_in_store", "to": "hide"}', 'then hide: ' || pg_temp.last_change()::text;

  v := public.set_shop_distributor('lunar', null);
  assert v ->> 'moved' = '1' and not exists (select 1 from public.shop_distributors), 'back to the default: no row is left';
  assert pg_temp.holds('DC Trade') = 'lunar 4.99 14 40 order', 'DC Trade is what it was: ' || pg_temp.holds('DC Trade');
  assert pg_temp.holds('Lunar Only') = 'lunar 4.99 14 40 order' and pg_temp.holds('Sent') = 'lunar 4.99 14 40 order', 'and the others';
  assert pg_temp.reservations() = v_before, 'reservations are still unchanged';
  assert pg_temp.history() = 3 and pg_temp.last_change() #> '{0,changed,mode}' = '{"from": "hide", "to": "default:order"}', 'history: ' || pg_temp.last_change()::text;
  perform public.set_shop_distributor('prh', null);
  assert pg_temp.history() = 3 and not exists (select 1 from public.shop_distributors), 'a default that is already there writes nothing';
end $$;

-- Lunar's cutoff on DC Trade passes while it is with PRH, whose cutoff is still ahead: it stays there.
savepoint before_late;
do $$
begin
  perform public.set_shop_distributor('lunar', 'ask_in_store');
  update public.item_listings set foc_date = public.shop_today() - 1 where stock_code = 'lunar DC Trade';
  assert public.set_shop_distributor('lunar', null) ->> 'moved' = '0', 'Lunar''s cutoff has passed: nothing moves back';
  assert pg_temp.holds('DC Trade') = 'prh 5.99 21 47 order', 'DC Trade stays with PRH, orderable: ' || pg_temp.holds('DC Trade');
end $$;
rollback to before_late;

-- ---------------------------------------------------------------------------------------------------------------------
-- The order of preference
-- ---------------------------------------------------------------------------------------------------------------------
do $$
declare
  v_n int := pg_temp.history();
  k   text;
begin
  assert public.set_shop_distributor_order('{lunar,prh}') ->> 'moved' = '1', 'Lunar first: one title moves';
  assert pg_temp.holds('Both') = 'lunar 4.99 14 40 order', 'Both goes to Lunar: ' || pg_temp.holds('Both');
  assert public.distributor_settings() #>> '{distributors,0,key}' = 'lunar' and pg_temp.distributor('lunar') ->> 'rank' = '1' and pg_temp.distributor('prh') ->> 'set_rank' = '2', 'Lunar is listed first';
  assert pg_temp.history() = v_n + 1 and pg_temp.last_change() =
    '[{"key": "order", "label": "Order", "changed": {"rank": {"from": "default:prh,lunar", "to": "lunar,prh"}}}]', 'one history row for the whole order: ' || pg_temp.last_change()::text;
  perform public.set_shop_distributor_order('{lunar,prh}');
  assert pg_temp.history() = v_n + 1, 'the order already stored writes no history';

  foreach k in array array['{lunar}', '{}', '{lunar,prh,other}', '{lunar,lunar}', '{lunar,prh,prh}', '{lunar,NULL}', '{lunar,nobody}'] loop
    assert pg_temp.error(format('select public.set_shop_distributor_order(%L)', k)) = 'P0001 The list of distributors changed. Refresh and try again.', 'refused: ' || k;
  end loop;
  assert pg_temp.holds('Both') like 'lunar %' and pg_temp.history() = v_n + 1, 'a refused order changes nothing';

  -- A mode and a rank share a row; each goes on its own. A distributor that is off isn't in the order.
  perform public.set_shop_distributor('lunar', 'hide');
  assert pg_temp.error('select public.set_shop_distributor_order(''{lunar,prh}'')') = 'P0001 The list of distributors changed. Refresh and try again.', 'Lunar is off: not in the order';
  perform public.set_shop_distributor('lunar', null);
  assert (select mode is null and rank = 1 from public.shop_distributors where distributor = 'lunar'), 'the mode goes, the rank stays';
  perform public.set_shop_distributor('lunar', 'order');
  assert public.set_shop_distributor_order(null) ->> 'moved' = '1' and pg_temp.holds('Both') = 'prh 5.99 21 47 order', 'the default order puts Both back: ' || pg_temp.holds('Both');
  assert (select string_agg(concat_ws(' ', distributor, mode, rank), ', ') from public.shop_distributors) = 'lunar order', 'the rank goes, the mode stays';
  assert pg_temp.last_change() = '[{"key": "order", "label": "Order", "changed": {"rank": {"from": "lunar,prh", "to": "default:prh,lunar"}}}]', 'history: ' || pg_temp.last_change()::text;
  perform public.set_shop_distributor('lunar', null);
  assert not exists (select 1 from public.shop_distributors), 'nothing left';
  v_n := pg_temp.history();
  perform public.set_shop_distributor_order(null);
  assert pg_temp.history() = v_n, 'the default order again writes no history';
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Publisher choices
-- ---------------------------------------------------------------------------------------------------------------------
select pg_temp.title('DC Comic', 'DC Comics', 'comics', 'lunar'), pg_temp.title('Image Trade', 'Image Comics', 'trades', 'prh');
select pg_temp.listing('DC Comic', 'prh'), pg_temp.listing('Image Trade', 'lunar');
do $$
declare
  v_n   int := pg_temp.history();
  v_dc  constant text := '{"key": "dc", "name": "DC", "spellings": ["DC Black Label", "DC Comics"], "issues": {"set": false, "choice": "lunar", "default": "lunar"}, "trades": {"set": false, "choice": "lunar", "default": "lunar"}}';
  v_sql text;
begin
  assert pg_temp.publisher('dc') = v_dc::jsonb, 'DC without a choice: ' || pg_temp.publisher('dc')::text;
  assert pg_temp.publisher('titan') ->> 'name' = 'Titan' and pg_temp.publisher('titan') -> 'spellings' = '[]', 'a default for a publisher the shop has no titles from: ' || pg_temp.publisher('titan')::text;
  assert pg_temp.publisher('image') is null, 'no default and no choice: not listed';

  assert public.set_shop_publisher_choice('dc', 'trades', 'prh') ->> 'moved' = '1', 'DC trades to PRH: one title moves';
  assert pg_temp.holds('DC Trade') like 'prh %' and pg_temp.holds('DC Comic') like 'lunar %' and pg_temp.holds('Image Trade') like 'prh %', 'DC Trade only';
  assert pg_temp.publisher('dc') -> 'trades' = '{"set": true, "choice": "prh", "default": "lunar"}' and pg_temp.publisher('dc') -> 'issues' = v_dc::jsonb -> 'issues', 'shown on trades only: ' || pg_temp.publisher('dc')::text;
  assert pg_temp.history() = v_n + 1 and pg_temp.last_change() = '[{"key": "dc", "label": "DC", "changed": {"trades": {"from": "default:lunar", "to": "prh"}}}]', 'history: ' || pg_temp.last_change()::text;
  perform public.set_shop_publisher_choice('dc', 'trades', 'prh');
  assert pg_temp.history() = v_n + 1, 'the choice already stored writes no history';

  perform public.set_shop_publisher_choice('dc', 'trades', 'ranked');
  assert (select distributor is null from public.shop_publisher_choices where publisher_key = 'dc' and format = 'trades'), 'ranked stores no distributor';
  assert pg_temp.publisher('dc') -> 'trades' = '{"set": true, "choice": "ranked", "default": "lunar"}', 'ranked: ' || pg_temp.publisher('dc')::text;
  assert pg_temp.history() = v_n + 2 and pg_temp.last_change() #> '{0,changed,trades}' = '{"from": "prh", "to": "ranked"}', 'history: ' || pg_temp.last_change()::text;
  perform public.set_shop_publisher_choice('dc', 'trades', 'ranked');
  assert pg_temp.history() = v_n + 2, 'ranked again writes no history';

  assert public.set_shop_publisher_choice('dc', 'trades', 'default') ->> 'moved' = '1', 'the default again: one title moves';
  assert not exists (select 1 from public.shop_publisher_choices), 'default deletes the row';
  assert pg_temp.holds('DC Trade') = 'lunar 4.99 14 40 order' and pg_temp.publisher('dc') = v_dc::jsonb, 'and DC Trade is back with Lunar: ' || pg_temp.holds('DC Trade');
  assert pg_temp.history() = v_n + 3 and pg_temp.last_change() #> '{0,changed,trades}' = '{"from": "ranked", "to": "default:lunar"}', 'history: ' || pg_temp.last_change()::text;
  perform public.set_shop_publisher_choice('dc', 'trades', 'default');
  assert pg_temp.history() = v_n + 3, 'default again writes no history';

  -- A publisher without a default: trades follow the issues choice.
  perform public.set_shop_publisher_choice('image', 'issues', 'lunar');
  assert pg_temp.publisher('image') = '{"key": "image", "name": "Image Comics", "spellings": ["Image Comics"], "issues": {"set": true, "choice": "lunar", "default": "ranked"}, "trades": {"set": false, "choice": "issues", "default": "issues"}}',
    'Image, issues chosen: ' || pg_temp.publisher('image')::text;
  assert pg_temp.holds('Both') like 'lunar %' and pg_temp.holds('Image Trade') like 'lunar %', 'both formats go to Lunar';
  assert pg_temp.last_change() = '[{"key": "image", "label": "Image Comics", "changed": {"issues": {"from": "default:ranked", "to": "lunar"}}}]', 'history: ' || pg_temp.last_change()::text;
  perform public.set_shop_publisher_choice('image', 'issues', 'default');
  perform public.set_shop_publisher_choice('image', 'trades', 'prh');
  assert pg_temp.last_change() #> '{0,changed,trades}' = '{"from": "default:issues", "to": "prh"}', 'trades that followed the issues: ' || pg_temp.last_change()::text;
  perform public.set_shop_publisher_choice('image', 'trades', 'default');

  -- A closed distributor is on ask in store by default. What history says stays when the distributor opens again.
  insert into public.distributors (key, name, status) values ('shut', 'Shut', 'closed');
  perform public.set_shop_distributor('shut', 'hide');
  update public.distributors set status = 'active' where key = 'shut';
  assert pg_temp.last_change() #> '{0,changed,mode}' = '{"from": "default:ask_in_store", "to": "hide"}', 'a closed distributor: ' || pg_temp.last_change()::text;
  perform public.set_shop_distributor('shut', null);
  assert pg_temp.last_change() #> '{0,changed,mode}' = '{"from": "hide", "to": "default:order"}', 'and open again: ' || pg_temp.last_change()::text;
  delete from public.distributors where key = 'shut';

  -- Refused.
  v_n := pg_temp.history();
  insert into public.distributors (key, name, status) values ('soon', 'Soon', 'coming_soon');
  foreach v_sql in array array['select public.set_shop_publisher_choice(''nobody'', ''issues'', ''prh'')', 'select public.set_shop_publisher_choice(''nobody'', ''issues'', ''default'')',
                               'select public.set_shop_publisher_choice(null, ''issues'', ''prh'')'] loop
    assert pg_temp.error(v_sql) = 'P0001 Pick a publisher.', 'refused: ' || v_sql;
  end loop;
  foreach v_sql in array array['select public.set_shop_publisher_choice(''dc'', ''issues'', ''nobody'')', 'select public.set_shop_publisher_choice(''dc'', ''issues'', ''soon'')',
                               'select public.set_shop_publisher_choice(''dc'', ''issues'', ''other'')', 'select public.set_shop_publisher_choice(''dc'', ''issues'', null)',
                               'select public.set_shop_publisher_choice(''dc'', ''trades'', ''issues'')',
                               'select public.set_shop_distributor(''nobody'', ''hide'')', 'select public.set_shop_distributor(''soon'', ''hide'')',
                               'select public.set_shop_distributor(''other'', ''hide'')', 'select public.set_shop_distributor(null, ''hide'')'] loop
    assert pg_temp.error(v_sql) = 'P0001 Pick a distributor.', 'refused: ' || v_sql;
  end loop;
  assert pg_temp.error('select public.set_shop_publisher_choice(''dc'', ''comics'', ''prh'')') = 'P0001 Pick issues or trades.'
     and pg_temp.error('select public.set_shop_publisher_choice(''dc'', null, ''prh'')') = 'P0001 Pick issues or trades.', 'a bad format is refused';
  assert pg_temp.error('select public.set_shop_distributor(''lunar'', ''ask'')') = 'P0001 Pick order, ask_in_store or hide.', 'a bad mode is refused';
  assert pg_temp.error('select public.set_shop_distributor_order(''{prh,lunar,soon}'')') = 'P0001 The list of distributors changed. Refresh and try again.', 'one that isn''t open yet is not in the order';
  assert not exists (select 1 from public.shop_publisher_choices) and not exists (select 1 from public.shop_distributors) and pg_temp.history() = v_n, 'refused: nothing is written';

  -- A choice for a publisher the shop no longer has titles from can still be removed, and only removed.
  insert into public.shop_publisher_choices values ('gone', 'issues', 'prh');
  assert pg_temp.publisher('gone') ->> 'name' = 'gone' and pg_temp.publisher('gone') -> 'spellings' = '[]', 'it is listed by its key: ' || pg_temp.publisher('gone')::text;
  assert pg_temp.error('select public.set_shop_publisher_choice(''gone'', ''issues'', ''lunar'')') = 'P0001 Pick a publisher.', 'it can''t be changed';
  perform public.set_shop_publisher_choice('gone', 'issues', 'default');
  assert not exists (select 1 from public.shop_publisher_choices) and pg_temp.last_change() = '[{"key": "gone", "label": "gone", "changed": {"issues": {"from": "prh", "to": "default:ranked"}}}]', 'it can be removed: ' || pg_temp.last_change()::text;

  -- A default the catalog took back (its row stays, without a distributor) is no default.
  update public.distributor_publisher_defaults set distributor = null where publisher_key = 'titan';
  assert pg_temp.publisher('titan') is null, 'a removed default is not listed';
  assert pg_temp.error('select public.set_shop_publisher_choice(''titan'', ''issues'', ''prh'')') = 'P0001 Pick a publisher.', 'nor a publisher to pick';
  update public.distributor_publisher_defaults set distributor = null where publisher_key = 'dc' and format = 'trades';
  assert pg_temp.publisher('dc') -> 'trades' = '{"set": false, "choice": "issues", "default": "issues"}', 'trades without a default follow the issues: ' || pg_temp.publisher('dc')::text;

  begin
    insert into public.distributors (key, name) values ('default', 'Default');
    assert false, 'no distributor can be called default';
  exception when check_violation then null;
  end;
  begin
    insert into public.distributors (key, name) values ('ranked', 'Ranked');
    assert false, 'no distributor can be called ranked';
  exception when check_violation then null;
  end;
  begin
    insert into public.distributors (key, name) values ('issues', 'Issues');
    assert false, 'no distributor can be called issues';
  exception when check_violation then null;
  end;
  begin
    insert into public.distributors (key, name) values ('none', 'None');
    assert false, 'nor none, as before';
  exception when check_violation then null;
  end;
end $$;

-- The shop's publishers, however they are spelled.
select pg_temp.title('DH1', 'Dark Horse Comics', 'comics', 'prh'), pg_temp.title('DH2', 'DARK HORSE', 'comics', 'prh'), pg_temp.title('DH3', 'Dark Horse Manga', 'trades', 'prh'),
       pg_temp.title('DH4', ' Dark Horse Comics ', 'comics', 'prh'), pg_temp.title('Press1', 'R&D "PRESS" <b>', 'comics', 'prh'), pg_temp.title('Press2', 'R and D "Press" <b>', 'comics', 'prh'),
       pg_temp.title('Null', null, 'comics', 'prh'), pg_temp.title('Blank', '  ', 'comics', 'prh'), pg_temp.title('Dots', '...', 'comics', 'prh');
do $$
declare
  v text := (select string_agg(format('%s=%s=%s', p.key, p.name, p.titles), '; ') from public.distributor_publishers() p);
begin
  assert v = 'dark horse=Dark Horse=4; dc=DC=2; image=Image Comics=5; r and d press b=R&D "PRESS" <b>=2', 'one row per publisher, by name, none for a blank one: ' || v;
  perform public.set_shop_publisher_choice('dark horse', 'issues', 'ranked');
  assert pg_temp.publisher('dark horse') -> 'spellings' = '["Dark Horse Comics", "DARK HORSE", "Dark Horse Manga"]', 'its spellings, the most used first: ' || pg_temp.publisher('dark horse')::text;
  perform public.set_shop_publisher_choice('dark horse', 'issues', 'default');
  -- The name is the one the demand report shows.
  insert into public.reservations (order_id, item_id, quantity)
  select o.id, i.id, 1 from public.reservation_orders o, public.items i
  where o.name = 'Guest' and i.publisher is not null and not exists (select 1 from public.reservations r where r.order_id = o.id and r.item_id = i.id);
  assert not exists (select name from public.distributor_publishers() except select publisher from public.analytics_publisher_demand()), 'names as in the demand report';
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- The staff log has the setting, not the titles it moved; what staff change on titles is still logged
-- ---------------------------------------------------------------------------------------------------------------------
do $$
declare
  v_n int := (select count(*) from public.staff_audit where table_name = 'items');
begin
  assert public.set_shop_distributor('lunar', 'hide') ->> 'moved' <> '0', 'setup: titles move';
  assert (select count(*) from public.staff_audit where table_name = 'items') = v_n, 'saving a setting logs no titles';
  update public.items set title = 'Lunar Only Renamed' where title = 'Lunar Only';
  assert (select count(*) from public.staff_audit where table_name = 'items') = v_n + 1, 'a title edited later in the same transaction is logged';
  update public.items set title = 'Lunar Only' where title = 'Lunar Only Renamed';
  -- While the switch is on, only titles are left out.
  perform set_config('app.applying_distributors', 'on', true);
  update public.categories set name = name || ' x' where slug = 'comics';
  assert (select table_name from public.staff_audit order by id desc limit 1) = 'categories', 'other tables are always logged';
  perform set_config('app.applying_distributors', 'off', true);
  perform public.set_shop_distributor('lunar', null);
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- An error while the rule runs undoes the whole save
-- ---------------------------------------------------------------------------------------------------------------------
savepoint before_broken;
create function pg_temp.broken() returns trigger language plpgsql as $$ begin raise exception 'broken'; end $$;
create trigger broken before update of order_state on public.items for each row execute function pg_temp.broken();
do $$
declare
  v_n int := pg_temp.history();
begin
  assert pg_temp.error('select public.set_shop_distributor(''lunar'', ''hide'')') = 'P0001 broken', 'setup: the rule fails';
  assert not exists (select 1 from public.shop_distributors) and pg_temp.history() = v_n, 'neither the setting nor the history is kept';
end $$;
rollback to before_broken;

-- ---------------------------------------------------------------------------------------------------------------------
-- What the settings show is what the rule does
-- ---------------------------------------------------------------------------------------------------------------------
-- Reading only distributor_settings(): an owner's idea of who a title goes to. Compared with order_choices() for titles listed by one,
-- two, or all of four distributors, in both formats, with and without a publisher default, under many settings.
insert into public.distributors (key, name, status, default_rank) values ('closed', 'Closed', 'closed', 0), ('new', 'New', 'active', null), ('acme', 'Acme', 'active', null);
delete from public.item_listings;
create temp table cases as
  select row_number() over () as n, p.publisher, f.category, l.keys
  from (values ('DC Comics'), ('Image Comics'), (null)) p (publisher), (values ('comics'), ('trades')) f (category),
       (values ('{lunar}'::text[]), ('{closed}'), ('{soon}'), ('{lunar,prh}'), ('{closed,new}'), ('{new,acme}'), ('{lunar,prh,closed,new,acme}')) l (keys);
select pg_temp.title('Case ' || n, publisher, category, null) from cases;
insert into public.item_listings (item_id, distributor, stock_code) select pg_temp.id('Case ' || n), k, k || ' case ' || n from cases, unnest(keys) k;
create function pg_temp.expected(p_settings jsonb, p_publisher text, p_category text, p_keys text[]) returns text language sql as $$
  with d as (
    select d ->> 'key' as key, d ->> 'mode' as mode, n from jsonb_array_elements(p_settings -> 'distributors') with ordinality as t (d, n) where d ->> 'key' = any (p_keys)
  ), p as (select p from jsonb_array_elements(p_settings -> 'publishers') p where p ->> 'key' = public.publisher_key(p_publisher)),
  w as (select case when p_category = 'trades' and p #>> '{trades,choice}' <> 'issues' then p #>> '{trades,choice}' else p #>> '{issues,choice}' end as wanted from p)
  select coalesce((select key || ' order' from d where mode = 'order' order by key = (select wanted from w) desc nulls last, n limit 1),
                  (select '- ' || case when bool_and(mode = 'hide') then 'hide' else 'ask' end from d)) $$;
do $$
declare
  s          record;
  v_settings jsonb;
  v_bad      text;
  n          int := 0;
begin
  for s in
    select * from (values (null, null), ('ask_in_store', null), ('hide', 1), ('order', 1), (null, 1)) lunar (lunar_mode, lunar_rank),
                  (values (null, null), ('hide', null), (null, 3)) prh (prh_mode, prh_rank),
                  (values (null, null), ('order', 1), ('hide', null)) closed (closed_mode, closed_rank),
                  (values (null, null), ('prh', null), ('ranked', null), (null, 'prh'), ('ranked', 'lunar'), ('new', 'ranked')) c (issues, trades)
  loop
    n := n + 1;
    delete from public.shop_distributors;
    delete from public.shop_publisher_choices;
    insert into public.shop_distributors
    select * from (values ('lunar', s.lunar_mode, s.lunar_rank), ('prh', s.prh_mode, s.prh_rank), ('closed', s.closed_mode, s.closed_rank)) v (d, mode, rank)
    where mode is not null or rank is not null;
    insert into public.shop_publisher_choices
    select p, f, nullif(choice, 'ranked') from (values ('issues', s.issues), ('trades', s.trades)) v (f, choice), unnest(array['dc', 'image']) p where choice is not null;
    v_settings := public.distributor_settings();
    select string_agg(format('%s %s %s: settings say %s, rule says %s', c.publisher, c.category, c.keys, e.expected, e.got), E'\n') into v_bad
    from cases c
    cross join lateral (select pg_temp.expected(v_settings, c.publisher, c.category, c.keys) as expected,
                               (select concat_ws(' ', coalesce(o.distributor, '-'), o.order_state) from public.order_choices(array[pg_temp.id('Case ' || c.n)]) o) as got) e
    where e.expected is distinct from e.got;
    assert v_bad is null, format(E'with %s\n%s', s, v_bad);
  end loop;
  assert n = 270, 'every combination was tried: ' || n;
end $$;

rollback;
