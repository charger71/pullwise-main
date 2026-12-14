-- Distributor rule, step 2a, task 3 (20270506000000_catalog_apply_rule.sql): two sessions at once. The hourly copy decides from
-- the title as it is once a save in progress is done, and doesn't hold up customers while it runs. Run with tools/test-db.sh.
--
-- Works in its own copy of the database and drops it, like order_choices_sessions.test.sql (which says why).
\set ON_ERROR_STOP on
set client_min_messages = warning;
\c template1
set client_min_messages = warning;
drop database if exists catalog_apply_sessions;
create database catalog_apply_sessions template postgres;
\c catalog_apply_sessions
set client_min_messages = warning;
set statement_timeout = '30s';
create extension dblink;

create temp table fails (n int generated always as identity, message text);
create function pg_temp.check(p_ok boolean, p_message text) returns void language sql as $$
  insert into fails (message) select p_message where p_ok is not true $$;
create function pg_temp.id(p_title text) returns bigint language sql as $$ select id from public.items where title = p_title $$;
create function pg_temp.connect(p_name text) returns void language plpgsql as $$
begin
  perform public.dblink_connect(p_name, format('host=%s port=%s dbname=%s user=%s',
    split_part(current_setting('unix_socket_directories'), ',', 1), current_setting('port'), current_database(), current_user));
  perform public.dblink_exec(p_name, 'set statement_timeout = ''10s''; set lock_timeout = ''5s''; set client_min_messages = warning');
end $$;
-- Runs one query and gives its one value.
create function pg_temp.run(p_name text, p_sql text) returns text language sql as $$ select r from public.dblink(p_name, p_sql) as t(r text) $$;
-- The two overlap: one runs p_first in an open transaction, two starts p_second, one commits once two is waiting (or has
-- finished), and two commits. Returns both answers and whether two had to wait.
create function pg_temp.overlap(p_first text, p_second text, out first text, out second text, out waited boolean) language plpgsql as $$
declare
  v_pid int := pg_temp.run('two', 'select pg_backend_pid()::text')::int;
begin
  perform public.dblink_exec('one', 'begin');
  first := pg_temp.run('one', p_first);
  perform public.dblink_send_query('two', p_second);
  waited := false;
  for i in 1..150 loop
    waited := cardinality(pg_blocking_pids(v_pid)) > 0;
    exit when waited or public.dblink_is_busy('two') = 0;
    perform pg_sleep(0.02);
  end loop;
  perform public.dblink_exec('one', 'commit');
  select r into second from public.dblink_get_result('two') as t(r text);
  perform * from public.dblink_get_result('two') as t(r text); -- the empty answer that ends the query
end $$;

insert into public.reservation_orders (name, phone, email) values ('Ann', '555-0001', 'ann@example.com');
insert into public.items (title, issue_number, status, distributor, sku, catalog_id, home_distributor, home_sku, catalog_category, release_date) values
  ('Edited', '1', 'pre_order', null, null, 1, null, null, null, public.shop_today() + 40),
  ('Same', '1', 'pre_order', 'lunar', 'L2', 2, 'lunar', 'L2', null, public.shop_today() + 40);
update public.distributor_rule set enabled = true;
create function pg_temp.copy(p_id bigint, p_title text, p_days int) returns text language sql as $$
  select format('select public.catalog_apply(%L::jsonb)::text', jsonb_build_array(jsonb_build_object('id', p_id, 'title', p_title, 'issue_number', '1',
    'distributor', 'lunar', 'sku', 'L' || p_id, 'release_date', public.shop_today() + p_days))) $$;
select pg_temp.connect('one'), pg_temp.connect('two');

do $$
declare
  o record;
begin
  -- Staff are saving the title under PRH, with PRH's date, when the catalog's Lunar row arrives.
  o := pg_temp.overlap('with u as (update public.items set distributor = ''prh'', sku = ''P1'', release_date = public.shop_today() + 47 where catalog_id = 1 returning 1) select count(*)::text from u',
                       pg_temp.copy(1, 'Edited', 60));
  perform pg_temp.check(o.waited and (o.second::jsonb ->> 'failed') = '0', 'a save, then the copy: the copy waits: ' || o.second);
  perform pg_temp.check((select distributor = 'prh' and sku = 'P1' and release_date = public.shop_today() + 47 from public.items where catalog_id = 1),
    'a save, then the copy: the title keeps PRH''s code and date, got ' || (select concat_ws(' ', distributor, sku, release_date - public.shop_today()) from public.items where catalog_id = 1));

  -- A customer reserves a title the copy is holding.
  o := pg_temp.overlap(pg_temp.copy(2, 'Same', 40),
                       format('insert into public.reservations (order_id, item_id, quantity) select id, %s, 1 from public.reservation_orders returning quantity::text', pg_temp.id('Same')));
  perform pg_temp.check((o.first::jsonb ->> 'unchanged') = '1', 'setup: the row changes nothing: ' || o.first);
  perform pg_temp.check(o.second = '1' and not o.waited, 'the copy, then a reservation: the customer does not wait');
end $$;

do $$
begin
  if exists (select 1 from fails) then
    raise exception E'failed:\n%', (select string_agg('- ' || message, E'\n' order by n) from fails);
  end if;
end $$;

select dblink_disconnect('one'), dblink_disconnect('two');
\c template1
drop database catalog_apply_sessions;
