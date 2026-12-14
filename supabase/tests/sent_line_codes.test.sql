-- Sent order lines keep the code they were sent under (20270429000000_sent_line_codes.sql). Run with tools/test-db.sh.
-- One transaction, rolled back.
\set ON_ERROR_STOP on
set client_min_messages = warning;
begin;
insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000000a1', 'owner@example.com');
insert into public.staff (user_id, name, is_owner) values ('00000000-0000-0000-0000-0000000000a1', 'Olive Owner', true);
update public.trust_settings set verification_enabled = false;

do $$
declare
  v_item bigint; v_nosku bigint; v_order bigint;
begin
  insert into public.items (title, issue_number, status, price, foc_date, release_date, distributor, sku, catalog_id)
  values ('Coded', '1', 'pre_order', 4, public.shop_today() + 14, public.shop_today() + 40, 'lunar', 'S1', 910001) returning id into v_item;
  insert into public.items (title, issue_number, status, price, foc_date, release_date, distributor, catalog_id)
  values ('Codeless', '1', 'pre_order', 4, public.shop_today() + 14, public.shop_today() + 40, 'other', 910002) returning id into v_nosku;
  insert into public.reservation_orders (name, phone, email) values ('Ann', '555-0001', 'ann@example.com') returning id into v_order;
  insert into public.reservations (order_id, item_id, quantity, status) values (v_order, v_item, 2, 'open');
  perform set_config('t.item', v_item::text, true);
  perform set_config('t.nosku', v_nosku::text, true);
end;
$$;

-- Staff mark it sent.
set local role authenticated;
set local request.jwt.claim.role = 'authenticated';
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000a1';
select 1 from public.staff_set_submitted(current_setting('t.item')::bigint, 3, null, null);
-- A title with no code still saves, with a null code (no error).
select 1 from public.staff_set_submitted(current_setting('t.nosku')::bigint, 1, null, null);
reset role;

do $$
declare v_item bigint := current_setting('t.item')::bigint; v_nosku bigint := current_setting('t.nosku')::bigint;
begin
  assert (select stock_code from public.order_submission_lines where item_id = v_item) = 'S1', 'line carries the sku it was sent under';
  assert (select count(*) from public.order_submission_lines where item_id = v_nosku and stock_code is null) = 1, 'no sku: line saved, null code';

  update public.items set sku = 'S2' where id = v_item;
  assert (select stock_code from public.order_submission_lines where item_id = v_item) = 'S1', 'a later sku change leaves the line alone';

  -- An explicit code is kept.
  insert into public.order_submission_lines (submission_id, item_id, quantity, customer_copies, shop_copies, foc_date, stock_code)
  select submission_id, v_nosku, 1, 0, 0, foc_date, 'EXPLICIT' from public.order_submission_lines where item_id = v_item;
  assert exists (select 1 from public.order_submission_lines where item_id = v_nosku and stock_code = 'EXPLICIT'), 'explicit code kept';
end;
$$;

-- Sent again after the code changed: the new line has the new code, the first still has the old.
set local role authenticated;
set local request.jwt.claim.role = 'authenticated';
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000a1';
select 1 from public.staff_set_submitted(current_setting('t.item')::bigint, 4, null, null);
reset role;
do $$
begin
  assert (select string_agg(stock_code, ',' order by submission_id) from public.order_submission_lines where item_id = current_setting('t.item')::bigint) = 'S1,S2',
    'new line, new code';

  -- The backfill statement (as in the migration) fills a line sent before the column existed, and only that line.
  update public.order_submission_lines set stock_code = null where item_id = current_setting('t.item')::bigint;
  update public.order_submission_lines set stock_code = 'KEEP' where item_id = current_setting('t.nosku')::bigint;
  update public.order_submission_lines l set stock_code = i.sku from public.items i where i.id = l.item_id and l.stock_code is null;
  assert (select string_agg(stock_code, ',' order by submission_id) from public.order_submission_lines where item_id = current_setting('t.item')::bigint) = 'S2,S2',
    'backfill fills the old lines from the title';
  assert (select count(*) from public.order_submission_lines where item_id = current_setting('t.nosku')::bigint and stock_code = 'KEEP') = 2,
    'backfill leaves a stored code alone';
end;
$$;
rollback;
