-- Distributor settings, step 2c, task 3 (20270514000000_cant_order.sql): titles the shop can't order leave the order screens and are
-- listed in Can't Order, and where each title's orders go. Run with tools/test-db.sh. One transaction, rolled back. A failed check
-- raises an exception.
\set ON_ERROR_STOP on
set client_min_messages = warning;

-- The functions as they were before, out of the migrations that last defined them, as pg_temp.old_*. Their rows are the order rows
-- without waits, which came with this migration.
\set old_rows `sed -n '/^create or replace function public._order_rows(/,/^\$\$;/p' "$PULLWISE_ROOT/supabase/migrations/20270423000000_canceled_titles.sql" | sed -e 's/public\._order_rows(/pg_temp.old_order_rows(/' -e 's/public\.order_row$/pg_temp.old_order_row/'`
\set old_cutoffs `sed -n '/^create or replace function public.staff_order_cutoffs(/,/^\$\$;/p' "$PULLWISE_ROOT/supabase/migrations/20270403000000_shop_ordering.sql" | sed -e 's/public\._order_rows(/pg_temp.old_order_rows(/' -e 's/public\.staff_order_cutoffs(/pg_temp.old_order_cutoffs(/'`
\set old_summary `sed -n '/^create or replace function public.staff_line_summary(/,/^\$\$;/p' "$PULLWISE_ROOT/supabase/migrations/20270329000000_staff_line_summary.sql" | sed 's/public\.staff_line_summary(/pg_temp.old_line_summary(/'`
begin;
do $$
begin
  execute (select format('create type pg_temp.old_order_row as (%s)', string_agg(format('%I %s', a.attname, format_type(a.atttypid, a.atttypmod)), ', ' order by a.attnum))
           from pg_attribute a where a.attrelid = 'public.order_row'::regclass and a.attnum > 0 and not a.attisdropped and a.attname <> 'waits');
end $$;
:old_rows
:old_cutoffs
:old_summary

insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'owner@example.com'),
  ('00000000-0000-0000-0000-0000000000a2', 'staff@example.com'),
  ('00000000-0000-0000-0000-0000000000c1', 'customer@example.com');
insert into public.staff (user_id, name, is_owner) values
  ('00000000-0000-0000-0000-0000000000a1', 'Olive Owner', true),
  ('00000000-0000-0000-0000-0000000000a2', 'Sam Staff', false);
update public.trust_settings set verification_enabled = false;
insert into public.locations (name) values ('Second');

-- As in distributor_settings.test.sql: a catalog title saved with one distributor's code, then given the other's listing.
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
create function pg_temp.become(p_user text) returns void language sql as $$
  select set_config('request.jwt.claim.sub', case p_user when 'owner' then '00000000-0000-0000-0000-0000000000a1'
    when 'staff' then '00000000-0000-0000-0000-0000000000a2' else '00000000-0000-0000-0000-0000000000c1' end, true) $$;
create function pg_temp.error(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return null;
exception when others then
  return sqlstate || ' ' || sqlerrm;
end $$;
-- Location 1 is the shop's first, 2 the second; null is all of them.
create function pg_temp.loc(p_n int) returns bigint language sql as $$
  select case p_n when 1 then public.default_location_id() when 2 then (select id from public.locations where name = 'Second') end $$;
-- A customer's line: Ann's and Hal's (waiting for approval, so not counted) on their pull lists, anyone else a guest with an order each.
create function pg_temp.line(p_who text, p_title text, p_quantity int, p_status text default 'open', p_reorder boolean default false, p_loc int default 1) returns void language plpgsql as $$
declare
  v_order bigint;
begin
  select o.id into v_order from public.reservation_orders o where o.name = p_who;
  if v_order is null then insert into public.reservation_orders (name, phone, kind) values (p_who, '555-0100', 'order') returning id into v_order; end if;
  insert into public.reservations (order_id, item_id, quantity, status, reorder, location_id)
  values (v_order, pg_temp.id(p_title), p_quantity, p_status::public.reservation_status, p_reorder, pg_temp.loc(p_loc));
end $$;
create function pg_temp.sent(p_title text, p_quantity int, p_loc int default 1) returns void language sql as $$
  with s as (insert into public.order_submissions (foc_date, distributor, location_id)
             select foc_date, distributor, pg_temp.loc(p_loc) from public.items where title = p_title returning id, foc_date)
  insert into public.order_submission_lines (submission_id, item_id, quantity, foc_date) select s.id, pg_temp.id(p_title), p_quantity, s.foc_date from s $$;
-- A title's row on the order screens, wherever its cutoff is; null when it has none.
create function pg_temp.orow(p_title text, p_loc int default null) returns public.order_row language sql as $$
  select r from public.items i cross join lateral public.staff_order_rows(i.foc_date, 'all', pg_temp.loc(p_loc)) r where i.title = p_title and r.item_id = i.id $$;
-- The numbers of that row: "customers (open) + store status = total, sent change".
create function pg_temp.row_text(p_title text, p_loc int default null) returns text language sql as $$
  select coalesce((select format('%s (%s open, %s orders) + %s %s = %s, sent %s change %s', r.customer_copies, r.customer_open, r.customers, r.shop_copies,
                                 coalesce(r.shop_status, 'none'), r.total, coalesce(r.submitted::text, '-'), coalesce(r.change::text, '-'))
                   from pg_temp.orow(p_title, p_loc) r where r.item_id is not null), 'none') $$;
-- What Place Order does with the title, from the rows it loads (p_ordering_only): none, or who asks for it. The conditions are those of
-- admin/order-export.js: lunarFile (wanted), prhExport (adds and lower) and orderState (to_order and changed, which Mark Ordered, the CSV
-- and the PDF take).
create function pg_temp.asked(p_title text, p_loc int default null) returns text language sql as $$
  select coalesce((
    select concat_ws(', ', 'listed',
                     case when r.total > 0 or r.submitted is not null then 'lunar ' || r.total end,
                     case when r.total - coalesce(r.submitted, 0) > 0 then 'prh ' || r.total - coalesce(r.submitted, 0) end,
                     case when r.submitted is not null and r.total < r.submitted then 'prh lower' end,
                     case when r.submitted is not null and r.total <> r.submitted then 'changed'
                          when r.total > 0 and (r.customer_open > 0 or r.shop_status = 'open' or (not r.shop_saved and r.shop_copies > 0)) then 'to order' end)
    from public.items i cross join lateral public.staff_order_rows(i.foc_date, 'all', pg_temp.loc(p_loc), true) r where i.title = p_title and r.item_id = i.id), 'none') $$;
-- A waiting title something was ordered for: its row is in the full view, and Place Order has nothing of it, at any location.
create function pg_temp.full_view_only(p_when text, p_title text, p_row text) returns void language plpgsql as $$
begin
  assert (select public._order_waits(i) from public.items i where i.title = p_title), p_when || ': setup: the title waits';
  assert (pg_temp.orow(p_title)).waits, p_when || ': its row says that it waits';
  assert pg_temp.row_text(p_title) = p_row, format('%s: the full view: %s', p_when, pg_temp.row_text(p_title));
  assert pg_temp.asked(p_title) = 'none' and pg_temp.asked(p_title, 1) = 'none' and pg_temp.asked(p_title, 2) = 'none', format('%s: Place Order: %s', p_when, pg_temp.asked(p_title));
  perform pg_temp.one_place(p_when);
end $$;
-- The same in Can't Order: "customers copies".
create function pg_temp.cant(p_title text, p_loc int default null) returns text language sql as $$
  select coalesce((select c.customers || ' ' || c.copies from public.staff_cant_order(pg_temp.loc(p_loc)) c where c.item_id = pg_temp.id(p_title)), 'none') $$;

-- Every open copy is in exactly one place: on the order screens, held back there (a paused or unapproved customer), or in Can't Order.
-- Compared title by title, for each location and for all. And a cutoff's figures are those of its rows to order (Place Order);
-- all_titles counts every row that doesn't wait (Store Order), so it goes with the copies beside it. A row says whether its title waits.
create function pg_temp.one_place(p_when text) returns void language plpgsql as $$
declare
  n     int;
  v_loc bigint;
  v_bad text;
begin
  foreach n in array array[0, 1, 2] loop
    v_loc := pg_temp.loc(n);
    select string_agg(format('%s: %s open, %s on the order screens, %s held, %s in Can''t Order', i.title, a.n, o.n, h.n, c.n), '; ') into v_bad
    from public.items i
    cross join lateral (select coalesce(sum(r.quantity), 0) as n from public.reservations r
                        where r.item_id = i.id and r.status = 'open' and not r.reorder and (v_loc is null or r.location_id = v_loc)) a
    cross join lateral (select coalesce(sum(r.customer_open), 0) as n from public.staff_order_rows(i.foc_date, 'all', v_loc) r where r.item_id = i.id) o
    cross join lateral (select coalesce(sum(r.quantity), 0) as n from public.reservations r
                        where r.item_id = i.id and r.status = 'open' and not r.reorder and (v_loc is null or r.location_id = v_loc)
                          and not public.counts_for_order(r) and (i.order_state = 'order' or public._title_sent(i.id))) h
    cross join lateral (select coalesce(sum(r.quantity), 0) as n from public.staff_cant_order(v_loc) x cross join unnest(x.line_ids) l
                        join public.reservations r on r.id = l and not r.reorder where x.item_id = i.id) c
    where a.n <> o.n + h.n + c.n or (c.n > 0 and o.n + h.n > 0);
    assert v_bad is null, format('%s, location %s: %s', p_when, n, v_bad);
    select string_agg(format('%s: %s, rows %s', c.foc_date, c, r), '; ') into v_bad
    from public.staff_order_cutoffs('all', v_loc) c
    cross join lateral (select count(*) filter (where r.total > 0) as titles, coalesce(sum(r.customer_copies), 0) as customers, coalesce(sum(r.shop_copies), 0) as store, coalesce(sum(r.total), 0) as total,
                               coalesce(sum(r.total * r.price), 0) as cost, max(r.submitted_at) as at, count(*) filter (where r.change <> 0) as changed from public.staff_order_rows(c.foc_date, 'all', v_loc, true) r) r
    where (c.titles, c.customer_copies, c.shop_copies, c.total, c.cost, c.submitted_at, c.changed) is distinct from (r.titles, r.customers, r.store, r.total, r.cost, r.at, r.changed)
       or c.all_titles <> (select count(*) from public.staff_order_rows(c.foc_date, 'all', v_loc) r where not r.waits);
    assert v_bad is null, format('%s, location %s: the cutoffs are not their rows: %s', p_when, n, v_bad);
    select string_agg(format('%s: %s', i.title, r.waits), '; ') into v_bad
    from (select distinct foc_date from public.items) f
    cross join lateral public.staff_order_rows(f.foc_date, 'all', v_loc) r
    join public.items i on i.id = r.item_id
    where r.waits is distinct from (i.order_state <> 'order' and public._order_waits(i));
    assert v_bad is null, format('%s, location %s: waits is wrong on %s', p_when, n, v_bad);
  end loop;
end $$;

set local request.jwt.claim.role = 'authenticated';
select pg_temp.become('owner');
-- Ann's pull list, and Hal's: he is waiting for approval. His lines go in first, as the pause guard drops new ones afterwards.
insert into public.customers (first_name, email, phone) values ('Ann', 'ann@example.com', '555-0001'), ('Hal', 'hal@example.com', '555-0002');
insert into public.reservation_orders (name, phone, email, customer_id, kind) select name, phone, email, id, 'pull_list' from public.customers;
update public.customer_standing set account_state = 'proven', unapproved_reason = null;
insert into public.reservation_orders (name, phone, customer_id, kind) select 'Ann Again', phone, id, 'order' from public.customers where first_name = 'Ann'; -- a second order of Ann's

select pg_temp.title(t, 'Image Comics', 'comics', 'lunar')
from unnest(array['Waits', 'Sent', 'Past', 'By Hand', 'Two Stores', 'No Cutoff', 'Alone', 'Late Open', 'Sent Zero', 'Saga One', 'Saga Two', 'Saga Three', 'Arrived', 'Canceled', 'Empty']) t;
select pg_temp.title('Prh Only', 'Image Comics', 'comics', 'prh');
update public.items set foc_date = public.shop_today() - 7, release_date = public.shop_today() - 1, status = 'available' where title in ('Past', 'Saga One', 'Arrived', 'Late Open');
update public.items set foc_date = public.shop_today() - 9 where title = 'Late Open';
update public.items set foc_date = null where title = 'No Cutoff';
update public.items set foc_date = public.shop_today() + 15 where title = 'Alone';
update public.items set series_key = 'saga' where title like 'Saga %';
update public.items set foc_date = foc_date + 7 where title = 'Saga Three';

select pg_temp.line('Ann', 'Waits', 2), pg_temp.line('Guest 1', 'Waits', 1);
select pg_temp.line('Ann', 'Sent', 4, 'ordered'), pg_temp.sent('Sent', 4), pg_temp.line('Guest 1', 'Sent', 1), pg_temp.line('Hal', 'Sent', 2), pg_temp.line('Guest 2', 'Sent', 3, 'open', true);
select pg_temp.line('Ann', 'Past', 2, 'picked_up'), pg_temp.sent('Past', 3);
select pg_temp.line('Guest 1', 'By Hand', 5, 'ordered'), pg_temp.line('Guest 2', 'By Hand', 6), pg_temp.line('Guest 3', 'By Hand', 7, 'open', true);
select pg_temp.line('Ann', 'Two Stores', 2, 'open', false, 1), pg_temp.line('Guest 4', 'Two Stores', 3, 'open', false, 2);
select pg_temp.line('Guest 1', 'No Cutoff', 2), pg_temp.line('Ann', 'Alone', 3), pg_temp.line('Ann Again', 'Alone', 1), pg_temp.line('Hal', 'Alone', 6), pg_temp.line('Guest 5', 'Late Open', 8);
select pg_temp.line('Guest 1', 'Sent Zero', 1), pg_temp.sent('Sent Zero', 5), pg_temp.sent('Sent Zero', 0);
update public.order_submissions s set submitted_at = now() - interval '1 day' from public.order_submission_lines l where l.submission_id = s.id and l.quantity = 5;
select pg_temp.line('Ann', 'Arrived', 2, 'arrived'), pg_temp.line('Guest 1', 'Arrived', 1, 'picked_up'), pg_temp.line('Guest 2', 'Arrived', 1, 'reordered'), pg_temp.line('Guest 3', 'Arrived', 9, 'cancelled');
select pg_temp.line('Guest 1', 'Canceled', 5), pg_temp.line('Ann', 'Prh Only', 2), pg_temp.line('Hal', 'Prh Only', 3), pg_temp.line('Guest 1', 'Saga Three', 1);
update public.customer_standing set account_state = 'unapproved', unapproved_reason = 'staff' where customer_id = (select id from public.customers where first_name = 'Hal');
update public.items set status = 'canceled' where title = 'Canceled';
insert into public.shop_order_lines (item_id, location_id, quantity, status) values
  (pg_temp.id('Waits'), pg_temp.loc(1), 2, 'open'), (pg_temp.id('Sent'), pg_temp.loc(2), 2, 'open'), (pg_temp.id('Past'), pg_temp.loc(1), 1, 'received'),
  (pg_temp.id('By Hand'), pg_temp.loc(1), 3, 'open'), (pg_temp.id('By Hand'), pg_temp.loc(2), 2, 'ordered'), (pg_temp.id('Saga One'), pg_temp.loc(1), 4, 'received'),
  (pg_temp.id('Prh Only'), pg_temp.loc(1), 3, 'open');
insert into public.series_shop_qty (series_key, location_id, quantity) values ('saga', pg_temp.loc(2), 6);
select public.set_order_rule(true);

-- ---------------------------------------------------------------------------------------------------------------------
-- With every title on order, nothing changes
-- ---------------------------------------------------------------------------------------------------------------------
create function pg_temp.as_before(p_when text) returns void language plpgsql as $$
declare
  n     int;
  d     text;
  v_loc bigint;
  v_n   int := 0;
  r     record;
begin
  assert not exists (select 1 from public.items where order_state <> 'order'), p_when || ': setup: every title is orderable';
  foreach n in array array[0, 1, 2] loop
    v_loc := pg_temp.loc(n);
    foreach d in array array['all', 'lunar', 'prh', 'none'] loop
      for r in select distinct foc_date from public.items loop
        assert (select jsonb_agg(to_jsonb(x) - 'waits') from public.staff_order_rows(r.foc_date, d, v_loc) x)
               is not distinct from (select jsonb_agg(to_jsonb(x)) from pg_temp.old_order_rows(r.foc_date, d, v_loc) x), format('%s: the same rows: cutoff %s, %s, location %s', p_when, r.foc_date, d, n);
        assert not exists (select 1 from public.staff_order_rows(r.foc_date, d, v_loc) x where x.waits is distinct from false), format('%s: no row waits: cutoff %s, %s, location %s', p_when, r.foc_date, d, n);
        assert (select jsonb_agg(to_jsonb(x) - 'waits') from public.staff_order_rows(r.foc_date, d, v_loc, true) x)
               is not distinct from (select jsonb_agg(to_jsonb(x)) from pg_temp.old_order_rows(r.foc_date, d, v_loc) x where x.total > 0 or x.submitted is not null),
          format('%s: the same rows to order: cutoff %s, %s, location %s', p_when, r.foc_date, d, n);
        v_n := v_n + (select count(*) from public.staff_order_rows(r.foc_date, d, v_loc));
      end loop;
      assert (select jsonb_agg(to_jsonb(x)) from public.staff_order_cutoffs(d, v_loc) x) is not distinct from (select jsonb_agg(to_jsonb(x)) from pg_temp.old_order_cutoffs(d, v_loc) x),
        format('%s: the same cutoffs: %s, location %s', p_when, d, n);
    end loop;
    assert public.staff_line_summary(v_loc, public.shop_today()) = pg_temp.old_line_summary(v_loc, public.shop_today()), format('%s: the same dashboard figures: location %s', p_when, n);
    assert not exists (select 1 from public.staff_cant_order(v_loc)), p_when || ': nothing in Can''t Order';
  end loop;
  assert v_n > 70, p_when || ': setup: rows were compared: ' || v_n;
  perform pg_temp.one_place(p_when);
end $$;
do $$
begin
  perform pg_temp.as_before('all on order');
  assert pg_temp.row_text('Waits') = '3 (3 open, 2 orders) + 2 open = 5, sent - change -', 'Waits before: ' || pg_temp.row_text('Waits');
  assert pg_temp.row_text('Saga Two') = '0 (0 open, 0 orders) + 6 none = 6, sent - change -', 'Saga Two before starts at the series'' number: ' || pg_temp.row_text('Saga Two');
  assert pg_temp.asked('Waits') = 'listed, lunar 5, prh 5, to order' and pg_temp.asked('Sent') = 'listed, lunar 7, prh 3, changed' and pg_temp.asked('Sent Zero') = 'listed, lunar 1, prh 1, changed',
    format('setup: Place Order asks for them: %s; %s; %s', pg_temp.asked('Waits'), pg_temp.asked('Sent'), pg_temp.asked('Sent Zero'));
end $$;

-- Who may call them
do $$
declare
  v text;
begin
  perform pg_temp.become('customer');
  foreach v in array array['select * from public.staff_cant_order()', 'select * from public.staff_title_listings(1)'] loop
    assert pg_temp.error(v) = '42501 Staff only.', format('a customer is refused: %s gave %s', v, pg_temp.error(v));
  end loop;
  perform pg_temp.become('staff');
  foreach v in array array['select * from public.staff_cant_order()', 'select * from public.staff_title_listings(1)'] loop
    assert pg_temp.error(v) is null, format('staff who are not an owner may: %s gave %s', v, pg_temp.error(v));
  end loop;
  assert pg_temp.error('select * from public.staff_cant_order(-1)') = 'P0001 That location no longer exists.', 'an unknown location is refused';
  assert has_function_privilege('authenticated', 'public.staff_cant_order(bigint)', 'execute') and has_function_privilege('authenticated', 'public.staff_title_listings(bigint)', 'execute')
     and not has_function_privilege('anon', 'public.staff_cant_order(bigint)', 'execute') and not has_function_privilege('anon', 'public.staff_title_listings(bigint)', 'execute'), 'signed in only';
  assert not has_function_privilege('authenticated', 'public._order_waits(public.items)', 'execute') and not has_function_privilege('authenticated', 'public._order_rows(date, text, bigint)', 'execute')
     and not has_function_privilege('authenticated', 'public._publisher_choices()', 'execute'), 'the helpers are internal';
  perform pg_temp.become('owner');
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Lunar off
-- ---------------------------------------------------------------------------------------------------------------------
create temp table was as select pg_temp.row_text('Past') as past, public.staff_line_summary() as summary;
select public.set_shop_distributor('lunar', 'ask_in_store');
savepoint lunar_off;
do $$
declare
  c record;
  v jsonb;
begin
  assert (select string_agg(title, ', ' order by title) from public.items where order_state = 'order') = 'Prh Only', 'setup: only PRH''s title can be ordered';
  perform pg_temp.one_place('Lunar off');

  assert pg_temp.row_text('Waits') = 'none' and pg_temp.cant('Waits') = '2 3', format('Waits is in Can''t Order only: %s, %s', pg_temp.row_text('Waits'), pg_temp.cant('Waits'));
  select * into c from public.staff_cant_order() x where x.item_id = pg_temp.id('Waits');
  assert (c.title, c.issue_number, c.variant, c.publisher, c.release_date, c.foc_date, c.distributor) is not distinct from
         ('Waits', '1', null::text, 'Image Comics', public.shop_today() + 40, public.shop_today() + 14, 'lunar'), 'what the list shows of it: ' || c::text;
  assert c.line_ids = (select array_agg(id order by id) from public.reservations where item_id = pg_temp.id('Waits')), 'and its lines';

  -- Sent: the 4 ordered, the 1 open since and the store's 2. Hal's 2 are held back, and the re-order can't be ordered.
  assert pg_temp.row_text('Sent') = '5 (1 open, 2 orders) + 2 open = 7, sent 4 change 3' and pg_temp.cant('Sent') = '1 3',
    format('Sent stays, its re-order doesn''t: %s, %s', pg_temp.row_text('Sent'), pg_temp.cant('Sent'));
  assert (pg_temp.orow('Sent', 1)).total = 5, 'Sent at the first location: 5';
  assert pg_temp.row_text('Past') = (select past from was) and pg_temp.row_text('Past') like '2 (0 open%= 3, sent 3 change 0' and pg_temp.cant('Past') = 'none', 'Past keeps its row: ' || pg_temp.row_text('Past');
  assert pg_temp.row_text('Past', 2) = 'none', 'but not at a location that ordered nothing: ' || pg_temp.row_text('Past', 2);
  assert (select (x.titles, x.total) from public.staff_past_cutoffs() x where x.foc_date = public.shop_today() - 7) = (3, 10), 'Past Orders still has Past, Saga One and Arrived';

  -- Ordered by hand: what is on order stays, what isn't is in Can't Order. The store's open 3 count nowhere.
  assert pg_temp.row_text('By Hand') = '5 (0 open, 1 orders) + 2 ordered = 7, sent - change -' and pg_temp.cant('By Hand') = '2 13',
    format('By Hand: %s, %s', pg_temp.row_text('By Hand'), pg_temp.cant('By Hand'));
  assert pg_temp.row_text('By Hand', 1) = '5 (0 open, 1 orders) + 0 none = 5, sent - change -' and not (pg_temp.orow('By Hand', 1)).shop_saved, 'By Hand at the first location: ' || pg_temp.row_text('By Hand', 1);
  assert pg_temp.row_text('Sent Zero') = '0 (0 open, 0 orders) + 0 none = 0, sent 0 change 0' and pg_temp.cant('Sent Zero') = '1 1', 'sent, then set to 0: nothing to order: ' || pg_temp.row_text('Sent Zero');
  assert pg_temp.row_text('Saga Two') = 'none' and pg_temp.row_text('Empty') = 'none' and pg_temp.cant('Empty') = 'none', 'no store copies are suggested, and a title nobody wants is nowhere';
  assert pg_temp.cant('Alone') = '2 10' and pg_temp.cant('No Cutoff') = '1 2' and pg_temp.cant('Late Open') = '1 8' and pg_temp.cant('Canceled') = 'none', 'held copies, no cutoff and a passed cutoff are listed, a canceled title isn''t, and Ann counts once with two orders';
  assert pg_temp.row_text('Prh Only') = '2 (2 open, 1 orders) + 3 open = 5, sent - change -' and pg_temp.cant('Prh Only') = 'none', 'PRH''s title is as it was';

  -- Place Order: Sent as before, nothing of the waiting titles that have a row. What was ordered for By Hand isn't asked for again.
  assert pg_temp.asked('Sent') = 'listed, lunar 7, prh 3, changed' and pg_temp.asked('Waits') = 'none' and pg_temp.asked('By Hand') = 'none' and pg_temp.asked('Sent Zero') = 'none' and pg_temp.asked('Past') = 'none',
    format('Place Order: %s; %s; %s; %s', pg_temp.asked('Sent'), pg_temp.asked('By Hand'), pg_temp.asked('Sent Zero'), pg_temp.asked('Past'));
  assert (select (x.titles, x.all_titles, x.changed) from public.staff_order_cutoffs('all') x where x.foc_date = public.shop_today() + 14) = (1, 1, 1), 'its cutoff: Sent to order and changed; By Hand and Sent Zero have a row and are counted nowhere';
  assert (select string_agg((x.foc_date - public.shop_today())::text || ' ' || x.all_titles, ', ' order by x.foc_date) filter (where x.all_titles > 0) from public.staff_order_cutoffs('lunar') x) = '14 1',
    'Lunar has one title still being ordered, so Store Order goes on offering it';
  assert (select string_agg(x.title || ' ' || x.waits, ', ') from public.staff_order_rows(public.shop_today() + 14, 'all') x) = 'By Hand true, Sent false, Sent Zero true', 'the rows say which wait';

  -- Each location has its own lines.
  assert pg_temp.cant('Two Stores') = '2 5' and pg_temp.cant('Two Stores', 1) = '1 2' and pg_temp.cant('Two Stores', 2) = '1 3' and pg_temp.cant('Waits', 2) = 'none', 'a location counts its own';

  -- Soonest release first, whatever the title.
  assert (select array_agg(x.release_date) from public.staff_cant_order() x) = (select array_agg(x.release_date order by x.release_date nulls last) from public.staff_cant_order() x)
     and (select x.title from public.staff_cant_order() x limit 1) = 'Late Open', 'soonest release first';

  -- Cutoffs: gone when only waiting titles are left, also a passed one and the titles without a cutoff.
  assert (select string_agg((x.foc_date - public.shop_today())::text || ' ' || x.total, ', ' order by x.foc_date) from public.staff_order_cutoffs('all') x) = '14 7, 21 5',
    'the cutoffs left: ' || (select string_agg(x::text, ', ') from public.staff_order_cutoffs('all') x);

  -- The dashboard: Waits 3, By Hand 13, Two Stores 5, No Cutoff 2, Ann's Alone 4, Late Open 8, Sent Zero 1 and Saga Three 1 are no longer copies to order.
  v := public.staff_line_summary();
  assert (v ->> 'open_copies')::int = (select (summary ->> 'open_copies')::int - 37 from was), format('copies to order: %s, before %s', v ->> 'open_copies', (select summary ->> 'open_copies' from was));
  assert v -> 'by_foc' = jsonb_build_array(jsonb_build_object('foc_date', public.shop_today() + 14, 'copies', 4, 'orders', 2), jsonb_build_object('foc_date', public.shop_today() + 21, 'copies', 2, 'orders', 1)),
    'by cutoff: ' || (v ->> 'by_foc');
  assert v - 'open_copies' - 'by_foc' = (select summary - 'open_copies' - 'by_foc' from was), 'money, top titles and arrived copies stay';
end $$;

-- Copies still open after a title is out, a customer's and the store's, beside copies that came in: the past cutoff stays out of Place Order.
do $$
begin
  perform pg_temp.line('Guest 6', 'Past', 1);
  insert into public.shop_order_lines (item_id, location_id, quantity) values (pg_temp.id('Past'), pg_temp.loc(2), 3);
  assert pg_temp.row_text('Past') = (select past from was) and pg_temp.cant('Past') = '1 1', format('Past with one more: %s, %s', pg_temp.row_text('Past'), pg_temp.cant('Past'));
  assert not exists (select 1 from public.staff_order_cutoffs('all') x where x.foc_date < public.shop_today()), 'nothing waits to be ordered under a passed cutoff';
  perform pg_temp.one_place('one more on Past');
end $$;
rollback to lunar_off;

-- Titles on Can't Order marked ordered there, as they were got another way: what is ordered shows in the full view and is never asked
-- for from the distributor.
do $$
declare
  v_lines bigint[] := (select x.line_ids from public.staff_cant_order() x where x.item_id = pg_temp.id('Waits'));
begin
  perform pg_temp.become('staff');
  assert public.staff_set_line_status(v_lines[1:1], 'ordered', array['open']::public.reservation_status[]) = 1, 'setup: one line marked';
  assert pg_temp.cant('Waits') = '1 1', 'the other is still in Can''t Order: ' || pg_temp.cant('Waits');
  perform pg_temp.full_view_only('one line by hand', 'Waits', '2 (0 open, 1 orders) + 0 none = 2, sent - change -');
  perform public.staff_set_line_status(v_lines, 'ordered');
  perform pg_temp.full_view_only('both lines by hand', 'Waits', '3 (0 open, 2 orders) + 0 none = 3, sent - change -');
  -- Sent Zero: 5 sent, then set to 0.
  perform public.staff_set_line_status((select x.line_ids from public.staff_cant_order() x where x.item_id = pg_temp.id('Sent Zero')), 'ordered');
  perform pg_temp.full_view_only('sent set to 0, then its line by hand', 'Sent Zero', '1 (0 open, 1 orders) + 0 none = 1, sent 0 change 1');
  -- Saga Three would start at the series' 6 store copies.
  assert public.staff_set_line_status((select x.line_ids from public.staff_cant_order() x where x.item_id = pg_temp.id('Saga Three')), 'ordered') = 1
     and pg_temp.row_text('Saga Three') = '1 (0 open, 1 orders) + 0 none = 1, sent - change -', 'no store copies are suggested beside it: ' || pg_temp.row_text('Saga Three');
  perform pg_temp.full_view_only('no store copies suggested', 'Saga Three', '1 (0 open, 1 orders) + 0 none = 1, sent - change -');
  assert (select string_agg((x.foc_date - public.shop_today())::text || ' ' || x.total || ' ' || x.changed, ', ' order by x.foc_date) from public.staff_order_cutoffs('all') x) = '14 7 1, 21 5 0',
    'only Sent and PRH''s title are to order: ' || (select string_agg(x::text, ', ') from public.staff_order_cutoffs('all') x);
  perform pg_temp.become('owner');
end $$;
rollback to lunar_off;

-- Staff correct what the distributor has.
do $$
begin
  perform pg_temp.become('staff');
  -- Sent to 0 while its 4 copies are still marked ordered: it waits from here on.
  assert (select count(*) from public.staff_set_submitted(pg_temp.id('Sent'), 0, pg_temp.loc(1))) = 1, 'the answer to a number sent is still its row';
  perform pg_temp.full_view_only('set to 0 with copies ordered', 'Sent', '4 (0 open, 1 orders) + 0 none = 4, sent 0 change 4');
  assert pg_temp.cant('Sent') = '3 6', 'what is open goes to Can''t Order: ' || pg_temp.cant('Sent');

  -- Waits phoned in as 5 and nothing marked ordered: on Place Order until it is out.
  perform public.staff_set_submitted(pg_temp.id('Waits'), 5, pg_temp.loc(1));
  assert pg_temp.asked('Waits') = 'listed, lunar 5, to order', 'sent and not out: as before: ' || pg_temp.asked('Waits');
  update public.items set status = 'available' where title = 'Waits';
  perform pg_temp.full_view_only('sent 5, nothing marked, and out', 'Waits', '0 (0 open, 0 orders) + 0 none = 0, sent 5 change -5');
  assert (select (x.titles, x.total, x.changed, x.submitted_at) is not distinct from (0, 0, 0, null::timestamptz) from public.staff_order_cutoffs('all') x where x.foc_date = public.shop_today() + 14), 'nothing is left to order under that cutoff';
  -- And once its cutoff has passed.
  update public.items set foc_date = public.shop_today() - 7 where title = 'Waits';
  perform pg_temp.full_view_only('and its cutoff passed', 'Waits', '0 (0 open, 0 orders) + 0 none = 0, sent 5 change -5');
  assert not exists (select 1 from public.staff_order_cutoffs('all') x where x.foc_date < public.shop_today()), 'it brings no passed cutoff back';
  assert (select x.titles from public.staff_past_cutoffs() x where x.foc_date = public.shop_today() - 7) = 4, 'but Past Orders has it';
  perform pg_temp.become('owner');
end $$;
rollback to lunar_off;

-- The rule off, with copies marked by hand: every title is orderable again, and all is as it was before this migration.
do $$
begin
  perform public.staff_set_line_status((select x.line_ids from public.staff_cant_order() x where x.item_id = pg_temp.id('Waits')), 'ordered');
  perform public.set_order_rule(false);
  perform pg_temp.as_before('the rule off');
end $$;
rollback to lunar_off;

-- ---------------------------------------------------------------------------------------------------------------------
-- Pages left open from before
-- ---------------------------------------------------------------------------------------------------------------------
create function pg_temp.mark(p_titles text[]) returns jsonb language sql as $$
  select public.staff_mark_ordered(public.shop_today() + 14, 'lunar', pg_temp.loc(1), (select jsonb_agg(jsonb_build_object('item_id', pg_temp.id(t), 'quantity', 5)) from unnest(p_titles) t)) $$;
create function pg_temp.lines(p_title text) returns text language sql as $$
  select concat_ws(' / ', (select string_agg(quantity || ' ' || status, ', ' order by id) from public.reservations where item_id = pg_temp.id(p_title)),
                   (select string_agg(quantity || ' ' || status, ', ' order by id) from public.shop_order_lines where item_id = pg_temp.id(p_title)),
                   (select count(*) || ' sent' from public.order_submission_lines where item_id = pg_temp.id(p_title))) $$;
do $$
declare
  v        jsonb;
  v_waits  text := pg_temp.lines('Waits');
  v_hand   text := pg_temp.lines('By Hand');
  v_zero   text := pg_temp.lines('Sent Zero');
begin
  perform pg_temp.become('staff');
  -- Waits has no row any more; By Hand and Sent Zero still have one, with nothing to order on it.
  v := pg_temp.mark(array['Waits', 'By Hand', 'Sent Zero', 'Sent']);
  assert v - 'submission_id' = '{"titles": 1, "copies": 5, "skipped": 3, "changed": 0}', 'only Sent is marked: ' || v::text;
  assert pg_temp.lines('Waits') = v_waits and pg_temp.lines('By Hand') = v_hand and pg_temp.lines('Sent Zero') = v_zero, format('the waiting titles are as they were: %s; %s; %s', pg_temp.lines('Waits'), pg_temp.lines('By Hand'), pg_temp.lines('Sent Zero'));
  assert pg_temp.row_text('Sent', 1) = '5 (0 open, 2 orders) + 0 none = 5, sent 5 change 0', 'Sent is sent again with its 5: ' || pg_temp.row_text('Sent', 1);
  assert pg_temp.error('select pg_temp.mark(array[''Waits'', ''By Hand''])') = 'P0001 None of those titles are in this cutoff any more. Refresh and export again.', 'only waiting titles: refused';
  perform pg_temp.one_place('marked from an old page');

  -- The store's number is kept for when the title can be ordered again, but there is no row to show.
  assert not exists (select 1 from public.staff_set_shop_qty(pg_temp.id('Waits'), 9, pg_temp.loc(1))), 'a store number on a waiting title: no row';
  assert pg_temp.lines('Waits') like '%/ 9 open /%', 'but it is kept: ' || pg_temp.lines('Waits');
  assert (select (r.shop_copies, r.total, r.waits) from public.staff_set_shop_qty(pg_temp.id('By Hand'), 8, pg_temp.loc(1)) r) = (0, 5, true), 'nor does it count on one that has a row, and the answer says that it waits';
  assert (select r.waits from public.staff_set_shop_qty(pg_temp.id('Sent'), 2, pg_temp.loc(2)) r) = false, 'one that was sent doesn''t wait';
  assert not exists (select 1 from public.staff_set_series_qty(pg_temp.id('Saga Two'), 5, pg_temp.loc(1))), 'an every-issue number: no row';
  assert not exists (select 1 from public.staff_clear_shop_qty(pg_temp.id('Waits'), pg_temp.loc(1))), 'back to the starting number: no row';

  -- Staff say the distributor has 5 of Waits (phoned in): it was sent, so it is back on Place Order and no longer waits.
  assert (select (r.submitted, r.total, r.customer_open) from public.staff_set_submitted(pg_temp.id('Waits'), 5, pg_temp.loc(1)) r) = (5, 3, 3), 'a number sent brings the title back: ' || pg_temp.row_text('Waits');
  assert pg_temp.cant('Waits') = 'none', 'and out of Can''t Order';
  perform pg_temp.one_place('a number sent by hand');
  perform public.staff_set_submitted(pg_temp.id('Waits'), 0, pg_temp.loc(1));
  assert pg_temp.row_text('Waits') = '0 (0 open, 0 orders) + 0 none = 0, sent 0 change 0' and pg_temp.cant('Waits') = '2 3', 'set to 0, it waits again: ' || pg_temp.row_text('Waits');
  perform pg_temp.one_place('and set to 0');
  -- Then got another way: 3 ordered, 0 sent. Not a change to send, as Mark Ordered would skip it every time.
  perform public.staff_set_line_status((select x.line_ids from public.staff_cant_order() x where x.item_id = pg_temp.id('Waits')), 'ordered');
  perform pg_temp.full_view_only('set to 0, then its lines by hand', 'Waits', '3 (0 open, 2 orders) + 0 none = 3, sent 0 change 3');
  assert (select x.changed from public.staff_order_cutoffs('all', pg_temp.loc(1)) x where x.foc_date = public.shop_today() + 14) = 0, 'and no title under its cutoff is changed';
  perform pg_temp.become('owner');
end $$;
rollback to lunar_off;

-- Lunar back on: everything is where it was.
do $$
begin
  perform public.set_shop_distributor('lunar', null);
  assert public.staff_line_summary() = (select summary from was) and not exists (select 1 from public.staff_cant_order()) and pg_temp.row_text('Waits') like '3 (3 open%= 5,%', 'Lunar on again';
  perform pg_temp.one_place('Lunar on again');
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Can't Order lists what turning the distributor off said it would
-- ---------------------------------------------------------------------------------------------------------------------
-- The titles of distributor_settings.test.sql, one for each way a title can stop being orderable, or not.
select pg_temp.title(t, 'DC Comics', 'comics', 'lunar')
from unnest(array['Hidden', 'Sent Reorder', 'Hand Both', 'Sent Both', 'Moves', 'Withdrawn', 'All Withdrawn', 'Gone Before', 'Other Held', 'Out', 'Taken']) t;
select pg_temp.listing(t, 'prh') from unnest(array['Hand Both', 'Sent Both', 'Moves', 'Withdrawn', 'Other Held', 'Taken']) t;
do $$
declare
  v record;
begin
  for v in select * from (values ('Hidden', 1, 'open', false), ('Hidden', 2, 'open', true), ('Sent Reorder', 3, 'open', false), ('Sent Reorder', 4, 'open', true),
             ('Hand Both', 5, 'ordered', false), ('Hand Both', 6, 'open', false), ('Hand Both', 7, 'open', true),
             ('Sent Both', 8, 'open', false), ('Sent Both', 9, 'open', true), ('Moves', 10, 'open', false), ('Moves', 11, 'open', true),
             ('Withdrawn', 12, 'ordered', false), ('Withdrawn', 13, 'open', false), ('All Withdrawn', 14, 'ordered', false), ('All Withdrawn', 15, 'open', false),
             ('Gone Before', 16, 'open', false), ('Other Held', 17, 'ordered', false), ('Other Held', 18, 'open', false), ('Out', 19, 'open', true),
             ('Taken', 21, 'open', false)) v (title, n, status, reorder) loop
    perform pg_temp.line('Person ' || v.n, v.title, v.n, v.status, v.reorder);
  end loop;
end $$;
select pg_temp.sent(t, 5) from unnest(array['Sent Reorder', 'Sent Both', 'Out']) t;
update public.items set hidden = true where title = 'Hidden';
update public.items set status = 'available' where title = 'Out';
update public.items set distributor = 'prh', sku = 'prh Other Held' where title = 'Other Held'; -- on order from PRH, which then withdraws it
update public.item_listings set withdrawn_on = public.shop_today() where stock_code in ('lunar Withdrawn', 'lunar All Withdrawn', 'lunar Gone Before', 'prh Other Held');
select pg_temp.title('Holder', 'DC Comics', 'comics', null);
update public.items set distributor = 'prh', sku = 'prh Taken' where title = 'Holder'; -- the listing stays with Taken
do $$
declare
  v           jsonb;
  v_prh       text;
  v_orderable bigint[];
  c           record;
begin
  foreach v_prh in array array['order', 'ask_in_store'] loop
    perform public.set_shop_distributor('prh', v_prh);
    v_orderable := (select array_agg(id) from public.items where order_state = 'order');
    v := public.distributor_off_preview('lunar');
    perform public.set_shop_distributor('lunar', 'ask_in_store');
    select coalesce(sum(x.copies), 0) as copies, coalesce(sum(x.copies) filter (where x.title = 'Taken'), 0) as taken,
           (select count(distinct coalesce(-o.customer_id, o.id)) from public.staff_cant_order() y cross join unnest(y.line_ids) l
            join public.reservations r on r.id = l join public.reservation_orders o on o.id = r.order_id where y.item_id = any (v_orderable)) as customers,
           bool_and(x.copies = (select sum(r.quantity) from public.reservations r where r.id = any (x.line_ids))) as lines_agree
    into c from public.staff_cant_order() x where x.item_id = any (v_orderable);
    -- With PRH on, Taken is the one case the preview leaves out: it stays with Lunar, as another title has PRH's code.
    assert c.taken = 21 and c.lines_agree, format('setup: Taken is listed: %s', c);
    assert (v ->> 'copies')::bigint = c.copies - case v_prh when 'order' then 21 else 0 end
       and (v ->> 'customers')::bigint = c.customers - case v_prh when 'order' then 1 else 0 end, format('PRH on %s: Can''t Order has %s, the preview said %s', v_prh, c, v);
    if v_prh = 'order' then
      assert pg_temp.cant('Hidden') = '2 3' and pg_temp.cant('Sent Reorder') = '1 4' and pg_temp.cant('Hand Both') = '2 13' and pg_temp.cant('Sent Both') = '1 9' and pg_temp.cant('Moves') = 'none'
         and pg_temp.cant('Withdrawn') = '1 13' and pg_temp.cant('All Withdrawn') = '1 15' and pg_temp.cant('Other Held') = 'none' and pg_temp.cant('Out') = '1 19',
        'title by title: ' || (select string_agg(x.title || ' ' || x.copies, ', ') from public.staff_cant_order() x);
    end if;
    perform pg_temp.one_place('every case, PRH on ' || v_prh);
    perform public.set_shop_distributor('lunar', null);
  end loop;
  perform public.set_shop_distributor('prh', null);
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Where a title's orders go
-- ---------------------------------------------------------------------------------------------------------------------
-- Every listing in order: "distributor reason", the one orders go to marked with *.
create function pg_temp.listed(p_title text) returns text language sql as $$
  select string_agg(concat_ws(' ', l.distributor, l.reason) || case when l.orders_here then ' *' else '' end, ', ' order by l.n)
  from public.staff_title_listings(pg_temp.id(p_title)) with ordinality l (distributor, name, stock_code, orders_here, reason, n) $$;
select pg_temp.title('DC Trade', 'DC Black Label', 'trades', 'lunar'), pg_temp.title('DC Issue', 'DC Comics', 'comics', 'prh'), pg_temp.title('Image Both', 'Image Comics', 'comics', 'lunar'),
       pg_temp.title('Image Trade', 'Image Comics', 'trades', 'lunar'), pg_temp.title('Late', 'Image Comics', 'comics', 'lunar'), pg_temp.title('From Other', 'Zine Press', 'comics', 'other');
select pg_temp.listing('DC Trade', 'prh'), pg_temp.listing('DC Issue', 'lunar'), pg_temp.listing('Image Both', 'prh'), pg_temp.listing('Image Trade', 'prh'), pg_temp.listing('Late', 'prh'), pg_temp.listing('Image Both', 'other');
update public.item_listings set foc_date = public.shop_today() - 1 where stock_code = 'prh Late';
insert into public.items (title, status) values ('Unlisted', 'pre_order');
select public.refresh_order_choices();

-- For each title with nothing on order and nothing held, orders go where order_choices() says. publisher means that the order of
-- preference doesn't matter, and ranked that it decides.
create function pg_temp.as_the_rule(p_when text) returns int language plpgsql as $$
declare
  t     record;
  v     record;
  v_n   int := 0;
  v_key text;
begin
  for t in select m.item_id, i.title from public._order_moves(null) m join public.items i on i.id = m.item_id where not m.held and not public._title_locked(m.item_id) loop
    select (select (l.distributor, l.stock_code)::text from public.staff_title_listings(t.item_id) l where l.orders_here) as here,
           (select (c.distributor, c.stock_code)::text from public.order_choices(array[t.item_id]) c where c.distributor is not null) as rule,
           (select l.reason from public.staff_title_listings(t.item_id) l where l.orders_here) as reason,
           (select l.distributor from public.staff_title_listings(t.item_id) l where l.orders_here) as distributor into v;
    assert v.here is not distinct from v.rule, format('%s: %s goes to %s, the rule says %s', p_when, t.title, v.here, v.rule);
    assert (v.here is null) = (v.reason is null) and coalesce(v.reason, 'only') in ('only', 'publisher', 'ranked'), format('%s: %s has the reason %s', p_when, t.title, v.reason);
    if v.reason is not null then
      create temp table if not exists kept (like public.shop_distributors);
      delete from kept;
      insert into kept select * from public.shop_distributors;
      foreach v_key in array array['prh', 'lunar'] loop -- each of them first
        insert into public.shop_distributors (distributor, rank) select k, case when k = v_key then 1 else 2 end from unnest(array['prh', 'lunar']) k on conflict (distributor) do update set rank = excluded.rank;
        assert (select c.distributor from public.order_choices(array[t.item_id]) c) = case v.reason when 'ranked' then v_key else v.distributor end,
          format('%s: %s has the reason %s, but with %s first it goes to %s', p_when, t.title, v.reason, v_key, (select c.distributor from public.order_choices(array[t.item_id]) c));
      end loop;
      delete from public.shop_distributors;
      insert into public.shop_distributors select * from kept;
    end if;
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;

do $$
declare
  v_titles int;
begin
  assert (select string_agg(concat_ws('|', l.distributor, l.name, l.stock_code, l.orders_here, l.reason), ', ') from public.staff_title_listings(pg_temp.id('DC Trade')) l)
         = 'lunar|Lunar|lunar DC Trade|t|publisher, prh|PRH|prh DC Trade|f|next', 'DC trades go to Lunar';
  assert pg_temp.listed('DC Issue') = 'lunar publisher *, prh next', 'and its issues: ' || pg_temp.listed('DC Issue');
  assert pg_temp.listed('Image Both') = 'prh ranked *, lunar next, other', 'PRH is first, and Other is never picked: ' || pg_temp.listed('Image Both');
  assert pg_temp.listed('Waits') = 'lunar only *' and pg_temp.listed('From Other') = 'other only *', 'one distributor: ' || pg_temp.listed('Waits');
  assert pg_temp.listed('Hand Both') = 'lunar publisher *, prh next', 'on order where the rule puts it: the rule''s reason: ' || pg_temp.listed('Hand Both');
  assert pg_temp.listed('Other Held') = 'prh on_order *, lunar next', 'on order from PRH, though it withdrew the title: ' || pg_temp.listed('Other Held');
  assert pg_temp.listed('Late') = 'lunar stays *, prh next', 'PRH comes first, but its cutoff has passed: ' || pg_temp.listed('Late');
  assert pg_temp.listed('Withdrawn') = 'lunar on_order *, prh next', 'on order from Lunar, which withdrew it: ' || pg_temp.listed('Withdrawn');
  assert pg_temp.listed('Gone Before') = 'lunar unlisted', 'withdrawn, and nobody else: ' || pg_temp.listed('Gone Before');
  assert pg_temp.listed('Unlisted') is null and not exists (select 1 from public.staff_title_listings(-1)), 'a title without a listing has no rows, nor does one that isn''t there';
  v_titles := pg_temp.as_the_rule('defaults');
  assert v_titles >= 15, 'setup: titles were compared: ' || v_titles;

  -- The shop's own choices: for trades alone, for both, and the order of preference whatever the default says.
  perform public.set_shop_publisher_choice('dc', 'trades', 'prh');
  assert pg_temp.listed('DC Trade') = 'prh publisher *, lunar next' and pg_temp.listed('DC Issue') like 'lunar publisher *%', 'DC trades to PRH: ' || pg_temp.listed('DC Trade');
  perform pg_temp.as_the_rule('DC trades to PRH');
  perform public.set_shop_publisher_choice('dc', 'trades', 'ranked');
  assert pg_temp.listed('DC Trade') = 'prh ranked *, lunar next', 'DC trades ranked: ' || pg_temp.listed('DC Trade');
  perform pg_temp.as_the_rule('DC trades ranked');
  perform public.set_shop_publisher_choice('image', 'issues', 'lunar');
  assert pg_temp.listed('Image Both') = 'lunar publisher *, prh next, other' and pg_temp.listed('Image Trade') = 'lunar publisher *, prh next', 'trades without a choice follow the issues: ' || pg_temp.listed('Image Trade');
  perform pg_temp.as_the_rule('Image to Lunar');
  perform public.set_shop_publisher_choice('image', 'issues', 'default');
  perform public.set_shop_publisher_choice('dc', 'trades', 'default');

  -- Two codes from one distributor: orders go to the code the title has.
  insert into public.item_listings (item_id, distributor, stock_code) values (pg_temp.id('Waits'), 'lunar', 'a newer code');
  assert (select string_agg(l.stock_code, ', ') filter (where l.orders_here) from public.staff_title_listings(pg_temp.id('Waits')) l) = 'lunar Waits' and pg_temp.listed('Waits') = 'lunar only *, lunar next', 'two codes: ' || pg_temp.listed('Waits');
  delete from public.item_listings where stock_code = 'a newer code';

  -- Lunar off: nobody to order Waits from; Hand Both is on order there; Taken has nowhere to go, as another title has PRH's code.
  perform public.set_shop_distributor('lunar', 'ask_in_store');
  assert pg_temp.listed('Waits') = 'lunar off' and pg_temp.listed('Sent') = 'lunar on_order *' and pg_temp.listed('Hand Both') = 'lunar on_order *, prh next' and pg_temp.listed('DC Trade') = 'prh only *, lunar off',
    format('Lunar off: %s; %s; %s; %s', pg_temp.listed('Waits'), pg_temp.listed('Sent'), pg_temp.listed('Hand Both'), pg_temp.listed('DC Trade'));
  assert pg_temp.listed('Taken') = 'prh, lunar off', 'Lunar off, Taken: ' || pg_temp.listed('Taken');
  assert pg_temp.listed('Gone Before') = 'lunar unlisted', 'withdrawn says more than off';
  perform pg_temp.as_the_rule('Lunar off');
  perform public.set_shop_distributor('lunar', null);

  -- Taken wants PRH once DC issues go there, and stays with Lunar.
  perform public.set_shop_publisher_choice('dc', 'issues', 'prh');
  assert pg_temp.listed('Taken') = 'lunar stays *, prh next', 'another title has PRH''s code: ' || pg_temp.listed('Taken');
  perform public.set_shop_publisher_choice('dc', 'issues', 'default');

  -- The rule off: the code the title has, and no reasons for the rest.
  perform public.set_order_rule(false);
  assert pg_temp.listed('DC Trade') = 'lunar rule_off *, prh' and pg_temp.listed('DC Issue') = 'prh rule_off *, lunar' and pg_temp.listed('From Other') = 'other rule_off *', 'the rule is off: ' || pg_temp.listed('DC Trade');
end $$;
rollback;
