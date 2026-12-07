-- Canceled titles (20270423000000_canceled_titles.sql). Run with tools/test-db.sh. One transaction, rolled back.
\set ON_ERROR_STOP on
set client_min_messages = warning;
begin;
insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000000a1', 'owner@example.com');
insert into public.staff (user_id, name, is_owner) values ('00000000-0000-0000-0000-0000000000a1', 'Olive Owner', true);
update public.trust_settings set verification_enabled = false;

do $$
declare
  v_item bigint; v_order bigint; v_cust bigint; n int; st text; res jsonb;
  row_ jsonb;
begin
  insert into public.items (title, issue_number, status, price, foc_date, release_date, distributor, sku, catalog_id)
  values ('Doomed', '1', 'pre_order', 4, public.shop_today() + 14, public.shop_today() + 40, 'lunar', 'D1', 900001) returning id into v_item;
  insert into public.customers (first_name, last_name, email) values ('Ann', 'A', 'ann@example.com') returning id into v_cust;
  insert into public.reservation_orders (name, phone, email, customer_id) values ('Ann', '555-0001', 'ann@example.com', v_cust) returning id into v_order;
  insert into public.reservations (order_id, item_id, quantity, status) values (v_order, v_item, 2, 'open');
  insert into public.reservation_orders (name, phone, email) values ('Bo', '555-0002', 'bo@example.com') returning id into v_order;
  insert into public.reservations (order_id, item_id, quantity, status) values (v_order, v_item, 1, 'ordered');
  insert into public.reservation_orders (name, phone, email) values ('Cy', '555-0003', 'cy@example.com') returning id into v_order;
  insert into public.reservations (order_id, item_id, quantity, status) values (v_order, v_item, 1, 'arrived');

  select count(*) into n from public._order_rows(public.shop_today() + 14, 'lunar', null) r where r.item_id = v_item;
  assert n = 1, 'in its cutoff before';
  update public.items set status = 'canceled' where id = v_item;
  select string_agg(status::text, ',' order by id) into st from public.reservations where item_id = v_item;
  assert st = 'title_canceled,title_canceled,arrived', st;
  select count(*) into n from public._order_rows(public.shop_today() + 14, 'lunar', null) r where r.item_id = v_item;
  assert n = 0, 'out of its cutoff';
  assert exists (select 1 from public.pull_list_log where customer_id = v_cust and detail like '%Open → Title canceled'), 'logged';

  -- When it was canceled, for the notices; marking one sent isn't an edit, and coming back clears them (below).
  select count(*) into n from public.reservations where item_id = v_item and canceled_at is not null and cancel_emailed_at is null;
  assert n = 2, 'canceled_at on the canceled lines only';
  update public.reservations set cancel_emailed_at = now(), cancel_pushed_at = now() where item_id = v_item and status = 'title_canceled';

  -- Past its release date: never Ready.
  update public.items set release_date = public.shop_today() - 1 where id = v_item;
  perform public.flip_item_statuses();
  select count(*) into n from public.reservations where item_id = v_item and status = 'title_canceled';
  assert n = 2, 'the hourly job leaves them alone';
  assert (select status from public.items where id = v_item) = 'canceled', 'still canceled';

  -- Back again, even for a customer whose list is paused.
  update public.items set release_date = public.shop_today() + 40 where id = v_item;
  insert into public.customer_standing (customer_id, paused_at, paused_reason) values (v_cust, now(), 'manual')
  on conflict (customer_id) do update set paused_at = now(), paused_reason = 'manual';
  update public.items set status = 'pre_order' where id = v_item;
  select string_agg(status::text, ',' order by id) into st from public.reservations where item_id = v_item;
  assert st = 'open,ordered,arrived', st;

  select count(*) into n from public.reservations where item_id = v_item and coalesce(canceled_at, cancel_emailed_at, cancel_pushed_at) is not null;
  assert n = 0, 'cleared when it comes back';

  -- From the catalog.
  row_ := jsonb_build_object('id', 900001, 'title', 'Doomed', 'issue_number', '1', 'foc_date', public.shop_today() + 14,
    'release_date', public.shop_today() + 40, 'distributor', 'lunar', 'sku', 'D1');
  res := public.catalog_apply(jsonb_build_array(row_ || '{"status":"available"}'));
  assert (select status from public.items where id = v_item) = 'pre_order', 'other statuses do not carry over: ' || res;
  res := public.catalog_apply(jsonb_build_array(row_ || '{"status":"canceled"}'));
  assert (res ->> 'updated')::int = 1 and (select status from public.items where id = v_item) = 'canceled', 'canceled carries over: ' || res;
  perform public.catalog_apply(jsonb_build_array(row_));
  assert (select status from public.items where id = v_item) = 'canceled', 'no status says nothing';
  update public.items set status = 'pre_order' where id = v_item;
  perform public.catalog_apply(jsonb_build_array(row_ || '{"status":"canceled"}'));
  assert (select status from public.items where id = v_item) = 'pre_order', 'the shop''s own change back stands';
  perform public.catalog_apply(jsonb_build_array(row_ || '{"status":"pre_order"}'));
  perform public.catalog_apply(jsonb_build_array(row_ || '{"status":"canceled"}'));
  perform public.catalog_apply(jsonb_build_array(row_ || '{"status":"pre_order"}'));
  assert (select status from public.items where id = v_item) = 'pre_order', 'restored from the catalog';
  select string_agg(status::text, ',' order by id) into st from public.reservations where item_id = v_item;
  assert st = 'open,ordered,arrived', st;
  -- A shop's own cancellation isn't undone by the catalog.
  update public.items set status = 'canceled' where id = v_item;
  perform public.catalog_apply(jsonb_build_array(row_ || '{"status":"pre_order"}'));
  assert (select status from public.items where id = v_item) = 'canceled', 'the shop''s own cancellation stands';
  -- New to the shop.
  perform public.catalog_apply(jsonb_build_array(jsonb_build_object('id', 900002, 'title', 'Never', 'release_date', public.shop_today() + 40, 'status', 'canceled')));
  assert (select status from public.items where catalog_id = 900002) = 'canceled', 'arrives canceled';
end;
$$;
select public.push_notify_tick();
rollback;
