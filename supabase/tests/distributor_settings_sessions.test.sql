-- Distributor settings, step 2c, task 2 (20270513000000_distributor_settings.sql): a setting saved while the rule runs after the
-- hourly copy, while an order is being marked, and while another setting is saved. One waits for the other, and the titles
-- match the last setting. Run with tools/test-db.sh.
--
-- Works as order_choices_sessions.test.sql does: in its own copy of the database, dropped at the end, with dblink holding the two
-- sessions. Failed checks are collected and raised together at the end.
\set ON_ERROR_STOP on
set client_min_messages = warning;
\c template1
set client_min_messages = warning;
drop database if exists distributor_settings_sessions;
create database distributor_settings_sessions template postgres;
\c distributor_settings_sessions
set client_min_messages = warning;
set statement_timeout = '30s';
create extension dblink;

insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000000a1', 'owner@example.com');
insert into public.staff (user_id, name, is_owner) values ('00000000-0000-0000-0000-0000000000a1', 'Olive Owner', true);

create temp table fails (n int generated always as identity, message text);
create function pg_temp.check(p_ok boolean, p_message text) returns void language sql as $$
  insert into fails (message) select p_message where p_ok is not true $$;
create function pg_temp.id(p_title text) returns bigint language sql as $$ select id from public.items where title = p_title $$;
-- What the title holds: "distributor code state".
create function pg_temp.holds(p_title text) returns text language sql as $$ select concat_ws(' ', distributor, sku, order_state) from public.items where title = p_title $$;
-- A Lunar title, cutoff in 10 days; p_prh gives it PRH's listing too.
create function pg_temp.title(p_title text, p_publisher text, p_prh boolean) returns void language plpgsql as $$
declare
  v_id bigint;
begin
  insert into public.items (title, issue_number, publisher, status, distributor, sku, retail_price, foc_date, release_date, catalog_id, home_distributor, home_sku)
  values (p_title, '1', p_publisher, 'pre_order', 'lunar', 'L-' || p_title, 4.99, public.shop_today() + 10, public.shop_today() + 90,
          9000 + (select count(*) from public.items), 'lunar', 'L-' || p_title)
  returning id into v_id;
  if p_prh then
    insert into public.item_listings (item_id, distributor, stock_code, price_usd, foc_date, on_sale_date)
    values (v_id, 'prh', 'P-' || p_title, 5.99, public.shop_today() + 10, public.shop_today() + 90);
  end if;
end $$;

-- The two sessions, signed in as the owner.
create function pg_temp.connect(p_name text) returns void language plpgsql as $$
begin
  perform public.dblink_connect(p_name, format('host=%s port=%s dbname=%s user=%s',
    split_part(current_setting('unix_socket_directories'), ',', 1), current_setting('port'), current_database(), current_user));
  perform public.dblink_exec(p_name, 'set statement_timeout = ''10s''; set lock_timeout = ''5s''; set client_min_messages = warning;
    set request.jwt.claim.sub = ''00000000-0000-0000-0000-0000000000a1''; set request.jwt.claim.role = ''authenticated''');
end $$;
create function pg_temp.run(p_name text, p_sql text) returns text language sql as $$ select r from public.dblink(p_name, p_sql) as t(r text) $$;
-- One runs p_first in an open transaction, two starts p_second, one commits once two is waiting (or has finished). Returns both
-- answers and whether two had to wait.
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
create function pg_temp.set_lunar(p_mode text) returns text language sql as $$
  select format('select public.set_shop_distributor(''lunar'', %L) ->> ''moved''', p_mode) $$;

select pg_temp.connect('one'), pg_temp.connect('two');
-- Image goes to PRH first, DC to Lunar.
select pg_temp.title('Lunar One', 'Image Comics', false), pg_temp.title('Lunar Two', 'Image Comics', false), pg_temp.title('Both', 'Image Comics', true),
       pg_temp.title('DC Marked', 'DC Comics', true), pg_temp.title('DC Open', 'DC Comics', true);
update public.distributor_rule set enabled = true, changed_at = now();

-- The run after the hourly copy is open, with Both moved to PRH, when the owner turns Lunar off.
do $$
declare
  o record;
begin
  o := pg_temp.overlap('select public.refresh_order_choices() ->> ''moved''', pg_temp.set_lunar('hide'));
  perform pg_temp.check(o.first = '1' and o.waited, 'a refresh, then Lunar off: the setting waits');
  perform pg_temp.check(pg_temp.holds('Lunar One') = 'lunar L-Lunar One hide' and pg_temp.holds('Lunar Two') = 'lunar L-Lunar Two hide',
    format('a refresh, then Lunar off: Lunar-only titles are hidden: %s, %s', pg_temp.holds('Lunar One'), pg_temp.holds('Lunar Two')));
  perform pg_temp.check(pg_temp.holds('Both') = 'prh P-Both order' and pg_temp.holds('DC Open') = 'prh P-DC Open order' and o.second = '2',
    format('a refresh, then Lunar off: the others are PRH''s: %s, %s, moved %s', pg_temp.holds('Both'), pg_temp.holds('DC Open'), o.second));

  -- The other way round: the refresh waits for the setting and finds nothing left to do.
  o := pg_temp.overlap(pg_temp.set_lunar(null), 'select public.refresh_order_choices() ->> ''moved''');
  perform pg_temp.check(o.first = '2' and o.waited and o.second = '0', format('Lunar on, then a refresh: the refresh waits and moves nothing: %s, %s', o.first, o.second));
  perform pg_temp.check(pg_temp.holds('Lunar One') = 'lunar L-Lunar One order' and pg_temp.holds('DC Open') = 'lunar L-DC Open order', 'Lunar on, then a refresh: titles are back with Lunar');
end $$;

-- An order is being marked when the owner turns Lunar off.
do $$
declare
  o record;
begin
  o := pg_temp.overlap(format('select public.staff_mark_ordered(public.shop_today() + 10, ''lunar'', null, %L::jsonb)::text',
                              jsonb_build_array(jsonb_build_object('item_id', pg_temp.id('DC Marked'), 'quantity', 2))),
                       pg_temp.set_lunar('hide'));
  perform pg_temp.check(o.waited, 'mark ordered, then Lunar off: the setting waits');
  perform pg_temp.check(pg_temp.holds('DC Marked') = 'lunar L-DC Marked hide', 'mark ordered, then Lunar off: the marked title keeps its distributor: ' || pg_temp.holds('DC Marked'));
  perform pg_temp.check(pg_temp.holds('DC Open') = 'prh P-DC Open order' and pg_temp.holds('Lunar One') = 'lunar L-Lunar One hide', 'mark ordered, then Lunar off: the others follow the setting');

  -- The other way round: marking waits, then leaves out the title that can't be ordered any more (20270514000000_cant_order.sql).
  perform pg_temp.run('one', pg_temp.set_lunar(null));
  o := pg_temp.overlap(pg_temp.set_lunar('hide'),
                       format('select (public.staff_mark_ordered(public.shop_today() + 10, ''lunar'', null, %L::jsonb) - ''submission_id'')::text',
                              jsonb_build_array(jsonb_build_object('item_id', pg_temp.id('DC Marked'), 'quantity', 2), jsonb_build_object('item_id', pg_temp.id('Lunar One'), 'quantity', 3))));
  perform pg_temp.check(o.waited and (o.second::jsonb ->> 'titles')::int = 1 and (o.second::jsonb ->> 'skipped')::int = 1, 'Lunar off, then mark ordered: only the title sent before is marked: ' || o.second);
  perform pg_temp.check(not exists (select 1 from public.order_submission_lines where item_id = pg_temp.id('Lunar One')), 'Lunar off, then mark ordered: nothing is sent for the other');
end $$;

-- Two settings at once: the second sees the first, in the titles and in the history.
do $$
declare
  o record;
begin
  o := pg_temp.overlap(pg_temp.set_lunar('order'), pg_temp.set_lunar('ask_in_store'));
  perform pg_temp.check(o.waited and pg_temp.holds('Lunar One') = 'lunar L-Lunar One ask' and (select mode from public.shop_distributors) = 'ask_in_store',
    'two settings: the last one counts: ' || pg_temp.holds('Lunar One'));
  perform pg_temp.check((select summary #>> '{0,changed,mode,from}' from public.staff_audit where table_name = 'distributor_settings' order by id desc limit 1) = 'order',
    'two settings: the history says what the first one set');
end $$;

do $$
begin
  if exists (select 1 from fails) then
    raise exception E'failed:\n%', (select string_agg('- ' || message, E'\n' order by n) from fails);
  end if;
end $$;

select dblink_disconnect('one'), dblink_disconnect('two');
\c template1
drop database distributor_settings_sessions;
