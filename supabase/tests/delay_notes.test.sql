-- Delayed titles remember the date customers were told (20270427000000_delay_notes.sql). Run with tools/test-db.sh.
-- One transaction, rolled back.
\set ON_ERROR_STOP on
set client_min_messages = warning;
begin;

do $$
declare
  v_today date := public.shop_today();
  v_item  bigint;
  v_order bigint;
  v_open  bigint;
  v_ord   bigint;
  v_ready bigint;
  v_rord  bigint;
  st      text;
  v_upd   timestamptz;
begin
  insert into public.items (title, issue_number, status, price, foc_date, release_date, distributor, sku, catalog_id)
  values ('Calexit', '3', 'pre_order', 4.99, v_today + 20, v_today + 1, 'lunar', 'CX3', 920001) returning id into v_item;
  insert into public.reservation_orders (name, phone, email) values ('Ann', '555-0001', 'ann@example.com') returning id into v_order;
  insert into public.reservations (order_id, item_id, quantity, status) values (v_order, v_item, 1, 'open') returning id into v_open;
  insert into public.reservation_orders (name, phone, email) values ('Ann2', '555-0002', 'ann2@example.com') returning id into v_order;
  insert into public.reservations (order_id, item_id, quantity, status) values (v_order, v_item, 1, 'ordered') returning id into v_ord;
  insert into public.reservation_orders (name, phone, email) values ('Ann3', '555-0003', 'ann3@example.com') returning id into v_order;
  insert into public.reservations (order_id, item_id, quantity, status, arrived_on) values (v_order, v_item, 1, 'arrived', v_today) returning id into v_ready;
  insert into public.reservation_orders (name, phone, email) values ('Ann4', '555-0004', 'ann4@example.com') returning id into v_order;
  insert into public.reservations (order_id, item_id, quantity, status, reorder) values (v_order, v_item, 1, 'reordered', true) returning id into v_rord;
  select updated_at into v_upd from public.reservations where id = v_open;

  -- Moved two weeks later: open and ordered lines remember the old date.
  update public.items set release_date = v_today + 15 where id = v_item;
  select string_agg(coalesce(delayed_from - v_today, -99)::text, ',' order by id) into st from public.reservations where item_id = v_item;
  assert st = '1,1,-99,-99', 'only open and ordered lines: ' || st;
  assert (select delayed_at is not null and delay_emailed_at is null from public.reservations where id = v_open), 'stamped, not told';
  assert (select updated_at from public.reservations where id = v_open) = v_upd, 'noting a delay is not an edit';

  -- Moved again before the email: still "delayed from" what they were told.
  update public.items set release_date = v_today + 22 where id = v_item;
  assert (select delayed_from from public.reservations where id = v_open) = v_today + 1, 'keeps the first date';

  -- Moved back to the date they were told: nothing to tell.
  update public.items set release_date = v_today + 1 where id = v_item;
  assert (select count(*) from public.reservations where item_id = v_item and (delayed_from is not null or delayed_at is not null)) = 0, 'put back clears it';

  -- Delayed, told, then delayed again: from the date in that email.
  update public.items set release_date = v_today + 8 where id = v_item;
  update public.reservations set delay_emailed_at = now() where id in (v_open, v_ord);
  update public.items set release_date = v_today + 15 where id = v_item;
  select delayed_from - v_today || '/' || (delay_emailed_at is null) into st from public.reservations where id = v_open;
  assert st = '8/true', 'a new delay after the email: ' || st;

  -- Earlier, after being told: the email already went, nothing is cleared that was sent.
  update public.reservations set delay_emailed_at = now() where id in (v_open, v_ord);
  update public.items set release_date = v_today + 3 where id = v_item;
  assert (select delayed_from from public.reservations where id = v_open) = v_today + 8, 'told notes stay as sent';

  -- Through the catalog sync, the same.
  update public.items set release_date = v_today + 1 where id = v_item;
  update public.reservations set delayed_from = null, delayed_at = null, delay_emailed_at = null where item_id = v_item;
  perform public.catalog_apply(jsonb_build_array(jsonb_build_object('id', 920001, 'title', 'Calexit', 'issue_number', '3',
    'foc_date', v_today + 20, 'release_date', v_today + 15, 'distributor', 'lunar', 'sku', 'CX3')));
  assert (select delayed_from from public.reservations where id = v_ord) = v_today + 1, 'from the catalog';

  -- Date to be announced: no "delayed from" with no new date.
  update public.items set release_date = null where id = v_item;
  assert (select count(*) from public.reservations where item_id = v_item and delayed_from is not null) = 0, 'no date clears it';
end;
$$;
rollback;
