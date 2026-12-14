-- Distributor rule, step 2b, task 6 (20270511000000_stock_alerts_wait.sql): a "Notify Me When It's In" request on a title
-- the shop can't order waits (the tick queues no call, the request stays); once the title is orderable it is announced.
-- The "last day to change it" reminder leaves out lines on titles the shop can't order too.
-- Run with tools/test-db.sh. One transaction, rolled back. A failed check raises an exception.
\set ON_ERROR_STOP on
set client_min_messages = warning;
begin;

create temp table calls (url text);
grant all on calls to public;
create or replace function net.http_post(url text, body jsonb default '{}', params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds int default 5000)
returns bigint language sql as $$ insert into pg_temp.calls values (url) returning 0::bigint $$;

do $$
declare
  v_item bigint; v_cust bigint; n int;
begin
  insert into public.customers (first_name, last_name, email) values ('Ann', 'A', 'ann@example.com') returning id into v_cust;
  insert into public.push_subscriptions (customer_id, endpoint, p256dh, auth) values (v_cust, 'https://push.example/1', 'k', 'a');
  insert into vault.secrets (name, secret) values ('weekly_email_url', 'https://x.example/functions/v1/weekly-pull-list'), ('weekly_email_secret', 's');
  update public.settings set arrival_email_after_hour = 0, arrival_email_before_hour = 24 where id = 1;
  insert into public.items (title, issue_number, status, order_state, sku, distributor)
  values ('Waiting', '1', 'available', 'ask', 'T6A', 'lunar') returning id into v_item;
  insert into public.stock_alerts (customer_id, item_id) values (v_cust, v_item);

  perform public.push_notify_tick();
  select count(*) into n from pg_temp.calls;
  assert n = 0, 'an alert on an Ask in store title queues no call: ' || n;

  update public.items set order_state = 'hide' where id = v_item;
  perform public.push_notify_tick();
  select count(*) into n from pg_temp.calls;
  assert n = 0, 'nor on a Don''t show title: ' || n;
  assert exists (select 1 from public.stock_alerts where item_id = v_item), 'the request waits, it is not deleted';

  update public.items set order_state = 'order' where id = v_item;
  perform public.push_notify_tick();
  select count(*) into n from pg_temp.calls;
  assert n = 1, 'once the title can be ordered it queues one call: ' || n;
end;
$$;

-- "Last day to change it": an open line the shop doesn't order has nothing to hurry for, so it queues no call.
do $$
declare
  v_item bigint; v_order bigint; n int;
  v_cust bigint := (select id from public.customers where email = 'ann@example.com');
  v_foc date := public.shop_today() + 4;
begin
  -- Changes close on tomorrow's weekday, so tomorrow is the last day to change this title.
  update public.settings set reservations_close_day = extract(dow from public.shop_today() + 1)::int where id = 1;
  assert public.last_change_day(v_foc) = public.shop_today() + 1, 'tomorrow is the last day to change it';
  delete from public.stock_alerts;
  delete from pg_temp.calls;
  insert into public.items (title, issue_number, status, foc_date, order_state, sku, distributor)
  values ('Closing', '1', 'pre_order', v_foc, 'ask', 'T6B', 'lunar') returning id into v_item;
  insert into public.reservation_orders (name, phone, email, customer_id)
  values ('Ann', '555-0001', 'ann@example.com', v_cust) returning id into v_order;
  insert into public.reservations (order_id, item_id, quantity) values (v_order, v_item, 1);

  perform public.push_notify_tick();
  select count(*) into n from pg_temp.calls;
  assert n = 0, 'an Ask in store line near its cutoff queues no reminder: ' || n;

  update public.items set order_state = 'hide' where id = v_item;
  perform public.push_notify_tick();
  select count(*) into n from pg_temp.calls;
  assert n = 0, 'nor a Don''t show one: ' || n;

  update public.items set order_state = 'order' where id = v_item;
  perform public.push_notify_tick();
  select count(*) into n from pg_temp.calls;
  assert n = 1, 'once the title can be ordered the reminder queues one call: ' || n;
end;
$$;
rollback;
