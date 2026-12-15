-- Catalog distributor defaults, step 2d, task 2 (20270517000000_default_change_notes.sql): two sessions at once. A reach preview
-- while the hourly copy is writing the defaults waits at most 5 s, then gives up, writing nothing; the copy goes on.
-- Run with tools/test-db.sh.
--
-- As in order_choices_sessions.test.sql: two sessions only see each other's committed rows, so this file works in its own copy
-- of the database and drops it. dblink holds the two sessions. Failed checks are collected and raised together at the end.
\set ON_ERROR_STOP on
set client_min_messages = warning;
\c template1
set client_min_messages = warning;
drop database if exists default_change_notes_sessions;
create database default_change_notes_sessions template postgres;
\c default_change_notes_sessions
set client_min_messages = warning;
set statement_timeout = '60s';
create extension dblink;

delete from public.distributor_publisher_defaults;
insert into public.distributor_publisher_defaults (publisher_key, format, distributor) values ('dc', 'issues', 'lunar');
-- A DC trade with Lunar and PRH, so the preview has a title to look at.
insert into public.items (title, issue_number, publisher, category_id, status, distributor, sku, retail_price, foc_date, release_date, catalog_id, catalog_category)
values ('DC Trade', '1', 'DC Black Label', (select id from public.categories where slug = 'trades'), 'pre_order', 'lunar', 'L-DCT', 4.99,
        public.shop_today() + 14, public.shop_today() + 40, 9000, 'trades');
insert into public.item_listings (item_id, distributor, stock_code, price_usd, foc_date, on_sale_date)
select id, 'prh', 'P-DCT', 5.99, public.shop_today() + 21, public.shop_today() + 47 from public.items where title = 'DC Trade';
update public.distributor_rule set enabled = true;

create temp table fails (n int generated always as identity, message text);
create function pg_temp.check(p_ok boolean, p_message text) returns void language sql as $$
  insert into fails (message) select p_message where p_ok is not true $$;
-- The defaults and the titles, to show the preview left them alone.
create function pg_temp.state() returns text language sql as $$
  select concat_ws('|',
    (select string_agg(concat_ws(' ', key, default_rank, updated_at), ',' order by key) from public.distributors),
    (select string_agg(concat_ws(' ', publisher_key, format, distributor, updated_at), ',' order by id) from public.distributor_publisher_defaults),
    (select string_agg(concat_ws(' ', id, distributor, sku, updated_at), ',' order by id) from public.items)) $$;

-- The two sessions, as the service role. Their own lock timeout is long: the preview has to set its own.
create function pg_temp.connect(p_name text) returns void language plpgsql as $$
begin
  perform public.dblink_connect(p_name, format('host=%s port=%s dbname=%s user=%s',
    split_part(current_setting('unix_socket_directories'), ',', 1), current_setting('port'), current_database(), current_user));
  perform public.dblink_exec(p_name, 'set statement_timeout = ''30s''; set lock_timeout = ''20s''; set client_min_messages = warning;
    set request.jwt.claim.role = ''service_role''');
end $$;
create function pg_temp.run(p_name text, p_sql text) returns text language sql as $$ select r from public.dblink(p_name, p_sql) as t(r text) $$;
-- One runs p_copy in an open transaction and holds it; two runs p_preview. Once two has finished (or after 15 s), one commits.
-- Returns how long two took, the error it ended with (null if none) and what one's commit said.
create function pg_temp.overlap(p_copy text, p_preview text, out seconds numeric, out error text, out committed text) language plpgsql as $$
declare
  v_start timestamptz;
begin
  perform public.dblink_exec('one', 'begin');
  perform pg_temp.run('one', p_copy);
  v_start := clock_timestamp();
  perform public.dblink_send_query('two', p_preview);
  for i in 1..750 loop
    exit when public.dblink_is_busy('two') = 0;
    perform pg_sleep(0.02);
  end loop;
  seconds := extract(epoch from clock_timestamp() - v_start);
  perform * from public.dblink_get_result('two', false) as t(r text);
  error := nullif(public.dblink_error_message('two'), 'OK');
  perform * from public.dblink_get_result('two', false) as t(r text); -- the empty answer that ends the query
  committed := public.dblink_exec('one', 'commit');
end $$;

select pg_temp.connect('one'), pg_temp.connect('two');

-- The copy writes the order; the preview tries an order change.
do $$
declare
  v_before text := pg_temp.state();
  o record;
begin
  o := pg_temp.overlap(
    $q$select public.catalog_apply_distributors('[{"key":"prh","name":"PRH","status":"active","closed_on":null,"default_rank":3}]')::text$q$,
    $q$select public.default_change_preview('[{"what":"order","from":["prh","lunar"],"to":["lunar","prh"]}]')::text$q$);
  perform pg_temp.check(o.error like '%lock timeout%', 'the order: the preview gives up on a lock timeout, got ' || coalesce(o.error, 'no error'));
  perform pg_temp.check(o.seconds between 4.5 and 6, 'the order: within 5 s or so, took ' || o.seconds);
  perform pg_temp.check(o.committed = 'COMMIT', 'the order: the copy commits: ' || o.committed);
  perform pg_temp.check((select default_rank from public.distributors where key = 'prh') = 3, 'the order: the copy''s write stands');
  perform pg_temp.check(split_part(pg_temp.state(), '|', 2) = split_part(v_before, '|', 2) and split_part(pg_temp.state(), '|', 3) = split_part(v_before, '|', 3)
                        and split_part(pg_temp.state(), ',', 1) = split_part(v_before, ',', 1), -- lunar, first by key
    'the order: nothing else changed');
end $$;

-- The copy writes a publisher default; the preview tries a change to it.
do $$
declare
  v_before text := pg_temp.state();
  o record;
begin
  o := pg_temp.overlap(
    $q$select public.catalog_apply_publisher_defaults('[{"publisher_key":"dc","format":"issues","distributor":"prh"}]')::text$q$,
    $q$select public.default_change_preview('[{"what":"issues","publisher":"dc","from":"lunar","to":null}]')::text$q$);
  perform pg_temp.check(o.error like '%lock timeout%', 'a publisher: the preview gives up on a lock timeout, got ' || coalesce(o.error, 'no error'));
  perform pg_temp.check(o.seconds between 4.5 and 6, 'a publisher: within 5 s or so, took ' || o.seconds);
  perform pg_temp.check(o.committed = 'COMMIT' and (select distributor from public.distributor_publisher_defaults where publisher_key = 'dc') = 'prh',
    'a publisher: the copy commits and its write stands');
  perform pg_temp.check((select string_agg(concat_ws(' ', id, distributor, sku, updated_at), ',' order by id) from public.items) = split_part(v_before, '|', 3),
    'a publisher: no title changed');
end $$;

-- Nothing holding the defaults: the preview answers, and its session's lock timeout is its own again.
select pg_temp.check(pg_temp.run('two', $q$select public.default_change_preview('[{"what":"issues","publisher":"dc","from":"prh","to":"lunar"}]')::text$q$)::jsonb ->> 'rule_on' = 'true',
                     'nothing in the way: the preview answers');
select pg_temp.check(pg_temp.run('two', 'show lock_timeout') = '20s', 'the session''s lock timeout is back');

do $$
begin
  if exists (select 1 from fails) then
    raise exception E'failed:\n%', (select string_agg('- ' || message, E'\n' order by n) from fails);
  end if;
end $$;

select dblink_disconnect('one'), dblink_disconnect('two');
\c template1
drop database default_change_notes_sessions;
