-- Distributor rule, step 2b, task 2 (20270509000000_refuse_unorderable_titles.sql): a title the shop can't order
-- (order_state 'ask' or 'hide') is refused on every customer path, while staff can still add it and a customer who
-- already holds copies can lower or remove them. Run with tools/test-db.sh.
-- One transaction, rolled back. A failed check raises an exception.
\set ON_ERROR_STOP on
set client_min_messages = warning;
begin;

insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'staff@example.com'),
  ('00000000-0000-0000-0000-0000000000a2', 'ann@example.com');
insert into public.staff (user_id, name) values ('00000000-0000-0000-0000-0000000000a1', 'Sam Staff');
update public.trust_settings set verification_enabled = false;

-- The message a statement raises, or null when it runs.
create function pg_temp.refused(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return null;
exception when others then
  return sqlerrm;
end $$;

do $$
declare
  v_foc date := public.shop_today() + 14;
begin
  insert into public.items (title, issue_number, status, publisher, foc_date, distributor, sku, order_state, variant) values
    ('OK',   '1', 'pre_order', 'Pub', v_foc, 'lunar', 'S1', 'order', null),
    ('ASK',  '1', 'pre_order', 'Pub', v_foc, 'lunar', 'S2', 'ask',   null),
    ('HIDE', '1', 'pre_order', 'Pub', v_foc, 'lunar', 'S3', 'hide',  null),
    ('HELD', '1', 'pre_order', 'Pub', v_foc, 'lunar', 'S4', 'order', null),
    ('COVERS', '1', 'pre_order', 'Pub', v_foc, 'lunar', 'S5', 'order', null),
    ('COVERS', '1', 'pre_order', 'Pub', v_foc, 'lunar', 'S6', 'ask',   'CVR B'),
    ('COVERS', '1', 'pre_order', 'Pub', v_foc, 'lunar', 'S7', 'hide',  'CVR C'),
    ('TRADE', null, 'available', 'Pub', null, 'lunar', 'S8', 'ask', null),
    ('HELDTRADE', null, 'available', 'Pub', null, 'lunar', 'S9', 'order', null);
  update public.items set category_id = (select id from public.categories where slug = 'trades') where title in ('TRADE', 'HELDTRADE');
  insert into public.customers (user_id, first_name, last_name, email, phone)
  values ('00000000-0000-0000-0000-0000000000a2', 'Ann', 'Reader', 'ann@example.com', '(555) 300-1000');
  update public.customer_standing set account_state = 'proven', unapproved_reason = null;
end $$;

-- The helper.
do $$
declare
  ok public.items := (select i from public.items i where title = 'OK');
  ask public.items := (select i from public.items i where title = 'ASK');
  hid public.items := (select i from public.items i where title = 'HIDE');
begin
  assert public._order_state_problem(ok) is null, 'an order title has no problem';
  assert public._order_state_problem(ask) = 'We don''t order ASK #1 online. Ask in store.', 'ask: ' || public._order_state_problem(ask);
  assert public._order_state_problem(hid) = 'HIDE #1 is no longer open for pre-order.', 'hide: ' || public._order_state_problem(hid);
end $$;

-- A customer adds titles.
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000a2';
do $$
declare
  v_ok bigint := (select id from public.items where title = 'OK');
  v_ask bigint := (select id from public.items where title = 'ASK');
  v_hide bigint := (select id from public.items where title = 'HIDE');
  v_msg text;
begin
  v_msg := pg_temp.refused(format('select public.pull_list_add(%s, 1)', v_ask));
  assert v_msg = 'We don''t order ASK #1 online. Ask in store.', 'add ask: ' || coalesce(v_msg, 'no error');
  v_msg := pg_temp.refused(format('select public.pull_list_add(%s, 1)', v_hide));
  assert v_msg = 'HIDE #1 is no longer open for pre-order.', 'add hide: ' || coalesce(v_msg, 'no error');
  assert not exists (select 1 from public.reservations where item_id in (v_ask, v_hide)), 'nothing was added';
  assert pg_temp.refused(format('select public.pull_list_add(%s, 1)', v_ok)) is null, 'an order title still adds';
end $$;

-- Copies already held: lower, keep, remove, but not raise. A normal line, then a re-order line.
do $$
declare
  c public.customers := (select c from public.customers c where email = 'ann@example.com');
  v_held bigint := (select id from public.items where title = 'HELD');
  v_trade bigint := (select id from public.items where title = 'HELDTRADE');
  v_order bigint; v_rorder bigint; v_line bigint; v_rline bigint; v_msg text; v_state text;
begin
  insert into public.reservation_orders (name, phone, email, customer_id) values ('Ann', '555-0001', 'ann@example.com', c.id) returning id into v_order;
  insert into public.reservations (order_id, item_id, quantity, status) values (v_order, v_held, 3, 'open') returning id into v_line;
  insert into public.reservation_orders (name, phone, email, customer_id, kind) values ('Ann', '555-0001', 'ann@example.com', c.id, 'reorder') returning id into v_rorder;
  insert into public.reservations (order_id, item_id, quantity, status, reorder) values (v_rorder, v_trade, 3, 'open', true) returning id into v_rline;

  foreach v_state in array array['ask', 'hide'] loop
    update public.items set order_state = v_state where id in (v_held, v_trade);
    update public.reservations set quantity = 3 where id in (v_line, v_rline);
    assert pg_temp.refused(format('select public.pull_list_set_quantity(%s, 2)', v_line)) is null, v_state || ': lower works';
    assert pg_temp.refused(format('select public.pull_list_set_quantity(%s, 2)', v_line)) is null, v_state || ': the same works';
    v_msg := pg_temp.refused(format('select public.pull_list_set_quantity(%s, 3)', v_line));
    assert v_msg is not null, v_state || ': raising is refused';
    assert (select quantity from public.reservations where id = v_line) = 2, v_state || ': quantity stays 2';
    assert pg_temp.refused(format('select public.pull_list_set_quantity(%s, 2)', v_rline)) is null, v_state || ': re-order lower works';
    assert pg_temp.refused(format('select public.pull_list_set_quantity(%s, 2)', v_rline)) is null, v_state || ': re-order the same works';
    v_msg := pg_temp.refused(format('select public.pull_list_set_quantity(%s, 3)', v_rline));
    assert v_msg is not null, v_state || ': re-order raising is refused';
    assert (select quantity from public.reservations where id = v_rline) = 2, v_state || ': re-order quantity stays 2';
  end loop;

  assert pg_temp.refused(format('select public.pull_list_remove(%s)', v_line)) is null, 'remove works';
  assert pg_temp.refused(format('select public.pull_list_remove(%s)', v_rline)) is null, 're-order remove works';
  assert (select count(*) from public.reservations where id in (v_line, v_rline) and status = 'cancelled') = 2, 'both removed';
end $$;

-- Covers of one issue: one order, one ask, one hide.
do $$
declare
  v_main bigint := (select id from public.items where title = 'COVERS' and variant is null);
  v_ask  bigint := (select id from public.items where title = 'COVERS' and variant = 'CVR B');
  v_hide bigint := (select id from public.items where title = 'COVERS' and variant = 'CVR C');
  v_res jsonb; v_msg text;
begin
  v_res := public.pull_list_add_variants(v_main, 1);
  assert v_res = '{"added": 1, "skipped": 1}'::jsonb, 'one added, the ask cover skipped, the hide cover left out: ' || v_res;
  assert not exists (select 1 from public.reservations where item_id in (v_ask, v_hide)), 'no ask or hide cover was added';
  v_msg := pg_temp.refused(format('select public.pull_list_add_variants(%s, 1)', v_ask));
  assert v_msg = 'We don''t order COVERS #1 (CVR B) online. Ask in store.', 'starting at the ask cover: ' || coalesce(v_msg, 'no error');
  v_msg := pg_temp.refused(format('select public.pull_list_add_variants(%s, 1)', v_hide));
  assert v_msg like '%is no longer open for pre-order.', 'starting at the hide cover: ' || coalesce(v_msg, 'no error');
end $$;

-- A re-order of a trade the shop can't order.
do $$
declare v_trade bigint := (select id from public.items where title = 'TRADE'); v_msg text;
begin
  v_msg := pg_temp.refused(format('select public.pull_list_reorder(%s, 1)', v_trade));
  assert v_msg = 'That title can''t be ordered online. Please call the shop.', 'reorder: ' || coalesce(v_msg, 'no error');
  update public.items set order_state = 'order' where id = v_trade;
  assert pg_temp.refused(format('select public.pull_list_reorder(%s, 1)', v_trade)) is null, 'an order trade can be re-ordered';
  update public.items set order_state = 'ask' where id = v_trade;
  delete from public.reservations where item_id = v_trade;
end $$;

-- A guest's reservation.
set local request.jwt.claim.sub = '';
do $$
declare
  v_ok bigint := (select id from public.items where title = 'OK');
  v_ask bigint := (select id from public.items where title = 'ASK');
  v_hide bigint := (select id from public.items where title = 'HIDE');
  v_msg text; v_before bigint := (select count(*) from public.reservation_orders);
begin
  v_msg := pg_temp.refused(format($f$select public.create_reservation_order('Guest', '555-0100', 'guest@example.com',
    '[{"item_id": %s, "quantity": 1}, {"item_id": %s, "quantity": 1}]'::jsonb)$f$, v_ok, v_ask));
  assert v_msg = 'We don''t order ASK #1 online. Please remove it from your list and ask in store.', 'guest ask: ' || coalesce(v_msg, 'no error');
  v_msg := pg_temp.refused(format($f$select public.create_reservation_order('Guest', '555-0100', 'guest@example.com',
    '[{"item_id": %s, "quantity": 1}]'::jsonb)$f$, v_hide));
  assert v_msg = 'HIDE #1 is no longer open for pre-order — please remove it from your list.', 'guest hide: ' || coalesce(v_msg, 'no error');
  assert (select count(*) from public.reservation_orders) = v_before, 'no order was saved';
  assert pg_temp.refused(format($f$select public.create_reservation_order('Guest', '555-0100', 'guest@example.com',
    '[{"item_id": %s, "quantity": 1}]'::jsonb)$f$, v_ok)) is null, 'an order title still saves';
end $$;

-- Staff.
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000a1';
do $$
declare
  c public.customers := (select c from public.customers c where email = 'ann@example.com');
  v_ok bigint := (select id from public.items where title = 'OK');
  v_ask bigint := (select id from public.items where title = 'ASK');
  v_hide bigint := (select id from public.items where title = 'HIDE');
  v_trade bigint := (select id from public.items where title = 'TRADE');
  v_line bigint;
begin
  delete from public.reservations where item_id in (v_ok, v_ask, v_hide);
  assert public.staff_pull_list_add(c.id, v_ask, 1) = '{"added": 1, "skipped": 0, "closed": 0, "unorderable": 1}'::jsonb, 'staff adds an ask title';
  assert public.staff_pull_list_add(c.id, v_hide, 1) = '{"added": 1, "skipped": 0, "closed": 0, "unorderable": 1}'::jsonb, 'staff adds a hide title';
  assert public.staff_pull_list_add(c.id, v_ok, 1) = '{"added": 1, "skipped": 0, "closed": 0, "unorderable": 0}'::jsonb, 'staff adds an order title';
  assert public.staff_reorder(v_trade, 1, c.id) is not null, 'staff re-orders an ask trade for a customer';

  select r.id into v_line from public.reservations r where r.item_id = v_ask;
  update public.reservations set status = 'cancelled' where id = v_line;
  assert public.staff_set_line_status(array[v_line], 'open') = 1, 'a line goes back to open on an ask title';
  assert (select status from public.reservations where id = v_line) = 'open', 'and is open';
end $$;

-- All Covers: from a cover the shop can order, the ones it can't are left out and counted; from one it can't (staff said
-- yes to the question), every cover is added.
do $$
declare
  c public.customers := (select c from public.customers c where email = 'ann@example.com');
  v_main bigint;
  v_ask bigint;
  v_hide bigint;
  v_all jsonb;
  n int;
begin
  insert into public.items (title, issue_number, publisher, status, foc_date, sku, distributor, order_state)
  values ('ALLCOV', '1', 'Pub', 'pre_order', current_date + 40, 'COV-A', 'lunar', 'order') returning id into v_main;
  insert into public.items (title, issue_number, publisher, variant, status, foc_date, sku, distributor, order_state)
  values ('ALLCOV', '1', 'Pub', 'CVR B', 'pre_order', current_date + 40, 'COV-B', 'lunar', 'ask') returning id into v_ask;
  insert into public.items (title, issue_number, publisher, variant, status, foc_date, sku, distributor, order_state)
  values ('ALLCOV', '1', 'Pub', 'CVR C', 'pre_order', current_date + 40, 'COV-C', 'lunar', 'hide') returning id into v_hide;

  v_all := public.staff_pull_list_add(c.id, v_main, 1, true);
  assert v_all = '{"added": 1, "skipped": 0, "closed": 0, "unorderable": 2}'::jsonb, 'all covers from an order cover leaves the others out: ' || v_all::text;
  select count(*) into n from public.reservations where item_id in (v_main, v_ask, v_hide);
  assert n = 1 and exists (select 1 from public.reservations where item_id = v_main), 'only the order cover is on the list: ' || n;

  delete from public.reservations where item_id = v_main;
  v_all := public.staff_pull_list_add(c.id, v_ask, 1, true);
  assert v_all = '{"added": 3, "skipped": 0, "closed": 0, "unorderable": 2}'::jsonb, 'all covers from an ask cover adds every cover: ' || v_all::text;
  select count(*) into n from public.reservations where item_id in (v_main, v_ask, v_hide);
  assert n = 3, 'all three are on the list: ' || n;
end $$;

rollback;
