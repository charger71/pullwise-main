-- Distributor rule, step 2b, task 1 (20270508000000_hide_unorderable_titles.sql): titles with order_state 'hide' leave
-- the public reads, except for a customer who has them on their own list and for staff.
-- Run with tools/test-db.sh. One transaction, rolled back. A failed check raises an exception.
\set ON_ERROR_STOP on
set client_min_messages = warning;
begin;

insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'staff@example.com'),
  ('00000000-0000-0000-0000-0000000000a2', 'ann@example.com'),
  ('00000000-0000-0000-0000-0000000000a3', 'bo@example.com');
insert into public.staff (user_id, name) values ('00000000-0000-0000-0000-0000000000a1', 'Sam Staff');
update public.trust_settings set verification_enabled = false;
-- hosted Supabase grants these by default; the local stand-in doesn't
grant select on public.items, public.item_creators, public.item_listings to anon, authenticated;

do $$
declare
  v_shown bigint; v_ask bigint; v_gone bigint; v_mine bigint; v_off bigint; v_ann bigint; v_bo bigint; v_order bigint;
  v_foc date := public.shop_today() + 14;
begin
  insert into public.items (title, issue_number, status, publisher, foc_date, distributor, sku, variant)
  values ('Shown', '1', 'pre_order', 'Pub Shown', v_foc, 'lunar', 'T1', 'Zorbo Quill') returning id into v_shown;
  insert into public.items (title, issue_number, status, publisher, foc_date, distributor, sku, order_state)
  values ('Ask', '1', 'pre_order', 'Pub Shown', v_foc, 'lunar', 'T2', 'ask') returning id into v_ask;
  insert into public.items (title, issue_number, status, publisher, foc_date, distributor, sku, order_state, variant)
  values ('Gone', '1', 'pre_order', 'Pub Gone', v_foc + 1, 'lunar', 'T3', 'hide', 'Zorbo Quill') returning id into v_gone;
  insert into public.items (title, issue_number, status, publisher, foc_date, distributor, sku, order_state)
  values ('Mine', '1', 'pre_order', 'Pub Mine', v_foc + 2, 'lunar', 'T4', 'hide') returning id into v_mine;
  insert into public.items (title, issue_number, status, publisher, foc_date, distributor, sku, variant)
  values ('Other', '1', 'pre_order', 'Pub Shown', v_foc, 'lunar', 'T6', 'Zorbo Quill');
  insert into public.items (title, issue_number, status, publisher, foc_date, distributor, sku, hidden)
  values ('Off', '1', 'pre_order', 'Pub Off', v_foc + 3, 'lunar', 'T5', true) returning id into v_off;

  insert into public.item_creators (item_id, key, name, role) values
    (v_shown, 'shown writer', 'Shown Writer', 'creator'),
    (v_gone, 'zorbo quill', 'Zorbo Quill', 'cover'),
    (v_shown, 'zorbo quill', 'Zorbo Quill', 'cover'),
    (v_gone, 'fenwick lost', 'Fenwick Lost', 'cover'),
    (v_mine, 'mine writer', 'Mine Writer', 'creator');

  insert into public.customers (user_id, first_name, email) values ('00000000-0000-0000-0000-0000000000a2', 'Ann', 'ann@example.com') returning id into v_ann;
  insert into public.customers (user_id, first_name, email) values ('00000000-0000-0000-0000-0000000000a3', 'Bo', 'bo@example.com') returning id into v_bo;
  insert into public.reservation_orders (name, phone, email, customer_id) values ('Ann', '555-0001', 'ann@example.com', v_ann) returning id into v_order;
  insert into public.reservations (order_id, item_id, quantity, status) values (v_order, v_mine, 5, 'open'), (v_order, v_shown, 1, 'open');
  insert into public.reservation_orders (name, phone, email, customer_id) values ('Bo', '555-0002', 'bo@example.com', v_bo) returning id into v_order;
  insert into public.reservations (order_id, item_id, quantity, status) values (v_order, v_shown, 1, 'open');
end $$;

-- Without a signed-in person.
set local role anon;
do $$
begin
  assert (select string_agg(title, ',' order by title) from public.items) = 'Ask,Other,Shown',
    'anon reads the shown and ask titles, not Gone: ' || coalesce((select string_agg(title, ',' order by title) from public.items), 'none');
  assert (select count(*) from public.item_creators where key in ('mine writer', 'fenwick lost')) = 0,
    'anon reads no creators of Gone or Mine';
  assert (select count(*) from public.item_creators where key = 'zorbo quill') = 1, 'the shared creator counts once';
  assert (select count(*) from public.item_listings where stock_code in ('T3', 'T4', 'T5')) = 0, 'anon reads no listings of Gone, Mine or Off';
  assert (select count(*) from public.item_listings where stock_code in ('T1', 'T2')) = 2, 'anon reads the listings of Shown and Ask';
end $$;
reset role;

-- A customer who reserved a hidden title still reads it.
set local role authenticated;
set local request.jwt.claim.role = 'authenticated';
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000a2';
do $$
begin
  assert (select string_agg(title, ',' order by title) from public.items) = 'Ask,Mine,Other,Shown',
    'Ann reads Mine, not Gone: ' || (select string_agg(title, ',' order by title) from public.items);
  assert (select count(*) from public.item_creators where key = 'mine writer') = 1, 'Ann reads the creators of Mine';
  assert (select count(*) from public.item_listings where stock_code = 'T4') = 1, 'Ann reads the listing of Mine';
  assert not exists (select 1 from public.catalog_publishers(array['pre_order']::public.item_status[]) p where p.publisher in ('Pub Mine', 'Pub Gone')),
    'the publisher list leaves out a publisher only Mine has';
  assert not exists (select 1 from public.catalog_foc_dates(array['pre_order']::public.item_status[], public.shop_today()) d
                     where d.foc_date in (public.shop_today() + 15, public.shop_today() + 16)),
    'the date list leaves out a date only Mine or Gone has';
  assert exists (select 1 from public.catalog_publishers(array['pre_order']::public.item_status[]) p where p.publisher = 'Pub Shown'),
    'the publisher list still has Pub Shown';
end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000a3';
do $$
begin
  assert (select string_agg(title, ',' order by title) from public.items) = 'Ask,Other,Shown', 'Bo does not read Mine';
end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000a1';
do $$
begin
  assert (select count(*) from public.items) = 6, 'staff read every title';
end $$;
reset role;

-- Lists that run with the maker's rights.
do $$
declare v_mine bigint := (select id from public.items where title = 'Mine'); v_shown bigint := (select id from public.items where title = 'Shown');
  v_gone bigint := (select id from public.items where title = 'Gone');
begin
  assert not exists (select 1 from public.top_reserved_items(10) t where t.item_id = v_mine), 'top reserved leaves out Mine';
  assert exists (select 1 from public.top_reserved_items(10) t where t.item_id = v_shown), 'top reserved keeps Shown';
  assert not exists (select 1 from public.rank_by_pulls(array[v_mine, v_gone, v_shown]) t where t.item_id in (v_mine, v_gone)), 'rank_by_pulls drops hidden ids';
  assert exists (select 1 from public.rank_by_pulls(array[v_mine, v_gone, v_shown]) t where t.item_id = v_shown), 'rank_by_pulls keeps Shown';
  -- Zorbo Quill's cover is on Shown, Other and Gone: Gone is not counted.
  assert (select covers from public.item_cover_artists((select id from public.items where title = 'Other')) where name = 'Zorbo Quill') = 2,
    'item_cover_artists counts covers on Shown and Other only';
  assert (select max(covers) from public.search_artists('zorbo quill')) = 2, 'search_artists counts covers on Shown and Other only';
  assert (select max(issues) from public.search_artists('zorbo quill')) = 1, 'search_artists counts the one visible credited issue';
  assert not exists (select 1 from public.search_artists('fenwick lost')), 'search_artists does not name an artist found only on Gone';
end $$;

rollback;
