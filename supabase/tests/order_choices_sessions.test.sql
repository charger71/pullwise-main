-- Distributor rule, step 2a, task 2 (20270505000000_order_choices.sql): two sessions at once. A title never moves while its
-- order is being marked, and runs of the rule take turns. Run with tools/test-db.sh.
--
-- Two sessions only see each other's committed rows, so this file can't be one transaction rolled back like the others: it
-- works in its own copy of the database and drops it. dblink (part of the Postgres server packages) holds the two sessions.
-- Every one has a lock and a statement timeout, so a wait that never ends fails the test. Failed checks are collected and
-- raised together at the end.
\set ON_ERROR_STOP on
set client_min_messages = warning;
\c template1
set client_min_messages = warning;
drop database if exists order_choices_sessions;
create database order_choices_sessions template postgres;
\c order_choices_sessions
set client_min_messages = warning;
set statement_timeout = '30s';
create extension dblink;

insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000000a1', 'owner@example.com');
insert into public.staff (user_id, name, is_owner) values ('00000000-0000-0000-0000-0000000000a1', 'Olive Owner', true);
update public.trust_settings set verification_enabled = false;
insert into public.reservation_orders (name, phone, email) values ('Ann', '555-0001', 'ann@example.com');

create temp table fails (n int generated always as identity, message text);
create function pg_temp.check(p_ok boolean, p_message text) returns void language sql as $$
  insert into fails (message) select p_message where p_ok is not true $$;
create function pg_temp.id(p_title text) returns bigint language sql as $$ select id from public.items where title = p_title $$;
create function pg_temp.pair(p_title text) returns text language sql as $$ select distributor || ' ' || sku from public.items where title = p_title $$;
-- An Image title with Lunar, whose choice is its PRH listing. Its cutoff is p_days from today, so each case has its own.
create function pg_temp.title(p_title text, p_days int, p_prh boolean default true) returns void language plpgsql as $$
declare
  v_id bigint;
begin
  insert into public.items (title, issue_number, publisher, status, distributor, sku, retail_price, foc_date, release_date, catalog_id, home_distributor, home_sku)
  values (p_title, '1', 'Image Comics', 'pre_order', 'lunar', 'L-' || p_title, 4.99, public.shop_today() + p_days, public.shop_today() + 90,
          9000 + (select count(*) from public.items), 'lunar', 'L-' || p_title)
  returning id into v_id;
  if p_prh then
    insert into public.item_listings (item_id, distributor, stock_code, price_usd, foc_date, on_sale_date)
    values (v_id, 'prh', 'P-' || p_title, 5.99, public.shop_today() + p_days, public.shop_today() + 90);
  end if;
end $$;

-- The two sessions, signed in as staff.
create function pg_temp.connect(p_name text) returns void language plpgsql as $$
begin
  perform public.dblink_connect(p_name, format('host=%s port=%s dbname=%s user=%s',
    split_part(current_setting('unix_socket_directories'), ',', 1), current_setting('port'), current_database(), current_user));
  perform public.dblink_exec(p_name, 'set statement_timeout = ''10s''; set lock_timeout = ''5s''; set client_min_messages = warning;
    set request.jwt.claim.sub = ''00000000-0000-0000-0000-0000000000a1''; set request.jwt.claim.role = ''authenticated''');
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
-- Mark ordered for one cutoff, with 2 copies of each title named.
create function pg_temp.mark(p_days int, p_distributor text, variadic p_titles text[]) returns text language sql as $$
  select format('select public.staff_mark_ordered(public.shop_today() + %s, %L, null, %L::jsonb)::text', p_days, p_distributor,
                jsonb_agg(jsonb_build_object('item_id', pg_temp.id(t), 'quantity', 2)))
  from unnest(p_titles) t $$;
-- Who the title's order was sent to, "-" for nobody.
create function pg_temp.sent_to(p_title text) returns text language sql as $$
  select coalesce((select string_agg(o.distributor || ' ' || l.stock_code, ', ' order by o.id)
                   from public.order_submission_lines l join public.order_submissions o on o.id = l.submission_id
                   where l.item_id = pg_temp.id(p_title)), '-') $$;
create function pg_temp.apply(p_title text) returns text language sql as $$
  select format('select public.apply_order_choices(array[%s]::bigint[])::text', pg_temp.id(p_title)) $$;

select pg_temp.connect('one'), pg_temp.connect('two');
select pg_temp.title('MarkFirst', 10), pg_temp.title('ApplyFirst', 11), pg_temp.title('LunarOnly', 11, false), pg_temp.title('MarkPrh', 12),
       pg_temp.title('TwoRuns', 13), pg_temp.title('OffAfter', 14), pg_temp.title('OffFirst', 15), pg_temp.title('Submitted', 16),
       pg_temp.title('Line', 17), pg_temp.title('OnAfter', 18);
insert into public.reservations (order_id, item_id, quantity) select o.id, pg_temp.id('Line'), 1 from public.reservation_orders o;

-- Switch off, Mark ordered open, the switch goes on.
do $$
declare
  o record;
begin
  o := pg_temp.overlap(pg_temp.mark(18, 'lunar', 'OnAfter'), 'select public.set_order_rule(true)::text');
  perform pg_temp.check(o.waited, 'mark ordered, then switch on: the switch waits');
  perform pg_temp.check(pg_temp.pair('OnAfter') = 'lunar L-OnAfter' and pg_temp.sent_to('OnAfter') = 'lunar L-OnAfter',
    format('mark ordered, then switch on: the title stays where it was sent: %s, sent to %s', pg_temp.pair('OnAfter'), pg_temp.sent_to('OnAfter')));
end $$;
-- Everything else back to Lunar with the switch on, waiting to move.
create function pg_temp.reset() returns void language sql as $$
  update public.items set distributor = home_distributor, sku = home_sku where distributor <> home_distributor;
  update public.distributor_rule set enabled = true $$;
select pg_temp.reset();

do $$
declare
  o record;
begin
  o := pg_temp.overlap(pg_temp.mark(10, 'lunar', 'MarkFirst'), pg_temp.apply('MarkFirst'));
  perform pg_temp.check(o.second = '0', 'mark ordered, then a run: the run moves nothing, got ' || o.second);
  perform pg_temp.check(pg_temp.pair('MarkFirst') = 'lunar L-MarkFirst' and pg_temp.sent_to('MarkFirst') = 'lunar L-MarkFirst',
    format('mark ordered, then a run: the title stays where it was sent: %s, sent to %s', pg_temp.pair('MarkFirst'), pg_temp.sent_to('MarkFirst')));

  o := pg_temp.overlap(pg_temp.apply('ApplyFirst'), pg_temp.mark(11, 'lunar', 'ApplyFirst', 'LunarOnly'));
  perform pg_temp.check(o.first = '1' and pg_temp.pair('ApplyFirst') = 'prh P-ApplyFirst', 'a run, then mark ordered: the title moved');
  perform pg_temp.check(pg_temp.sent_to('ApplyFirst') = '-', 'a run, then mark ordered: it is not recorded as sent, got ' || pg_temp.sent_to('ApplyFirst'));
  perform pg_temp.check((o.second::jsonb ->> 'skipped') = '1' and pg_temp.sent_to('LunarOnly') = 'lunar L-LunarOnly',
    'a run, then mark ordered: one title skipped, the other sent: ' || o.second);

  o := pg_temp.overlap(format('select count(*)::text from public.staff_set_submitted(%s, 3)', pg_temp.id('Submitted')), pg_temp.apply('Submitted'));
  perform pg_temp.check(o.second = '0' and pg_temp.pair('Submitted') = 'lunar L-Submitted' and pg_temp.sent_to('Submitted') = 'lunar L-Submitted',
    format('copies sent typed in, then a run: the title stays: %s, sent to %s', pg_temp.pair('Submitted'), pg_temp.sent_to('Submitted')));

  o := pg_temp.overlap(format('select public.staff_set_line_status(array(select id from public.reservations where item_id = %s), ''ordered'')::text', pg_temp.id('Line')),
                       pg_temp.apply('Line'));
  perform pg_temp.check(o.first = '1' and o.second = '0' and pg_temp.pair('Line') = 'lunar L-Line', 'a line marked ordered, then a run: the title stays: ' || pg_temp.pair('Line'));
end $$;

-- Two runs at once: the second finds nothing left to do.
do $$
declare
  o record;
begin
  o := pg_temp.overlap(format('with r as materialized (select public.apply_order_choices(array[%s]::bigint[]) as n) select n || '' '' || now() from r', pg_temp.id('TwoRuns')),
                       pg_temp.apply('TwoRuns'));
  perform pg_temp.check(o.first like '1 %' and o.waited, 'two runs: the first moves the title, the second waits');
  perform pg_temp.check(o.second = '0', 'two runs: the second moves nothing, got ' || o.second);
  perform pg_temp.check((select updated_at from public.items where title = 'TwoRuns') = substr(o.first, 3)::timestamptz,
    'two runs: the second does not touch updated_at');
end $$;

-- Switch off after Mark ordered to PRH, after a refresh, and before one.
select pg_temp.run('one', pg_temp.apply('MarkPrh'));
do $$
declare
  o record;
begin
  perform pg_temp.check(pg_temp.pair('MarkPrh') = 'prh P-MarkPrh', 'setup: the title is with PRH');
  o := pg_temp.overlap(pg_temp.mark(12, 'prh', 'MarkPrh'), 'select public.set_order_rule(false)::text');
  perform pg_temp.check(pg_temp.pair('MarkPrh') = 'prh P-MarkPrh' and pg_temp.sent_to('MarkPrh') = 'prh P-MarkPrh',
    format('mark ordered to PRH, then switch off: the title stays where it was sent: %s, sent to %s', pg_temp.pair('MarkPrh'), pg_temp.sent_to('MarkPrh')));
end $$;
update public.distributor_rule set enabled = true;
do $$
declare
  o record;
begin
  o := pg_temp.overlap('select public.refresh_order_choices()::text', 'select public.set_order_rule(false)::text');
  perform pg_temp.check((o.first::jsonb ->> 'moved')::int > 0 and o.waited, 'a refresh, then switch off: the switch waits');
  perform pg_temp.check(pg_temp.pair('OffAfter') = 'lunar L-OffAfter', 'a refresh, then switch off: what the refresh moved is put back: ' || pg_temp.pair('OffAfter'));
  perform pg_temp.check(not (select enabled from public.distributor_rule), 'a refresh, then switch off: it is off');
end $$;
update public.distributor_rule set enabled = true;
select pg_temp.run('one', pg_temp.apply('OffFirst'));
do $$
declare
  o record;
begin
  o := pg_temp.overlap('select public.set_order_rule(false)::text', 'select public.refresh_order_choices()::text');
  perform pg_temp.check(o.first::int > 0 and o.waited and o.second = '{"moved": 0}', 'switch off, then a refresh: the refresh does nothing, got ' || o.second);
  perform pg_temp.check(pg_temp.pair('OffFirst') = 'lunar L-OffFirst', 'switch off, then a refresh: the title is back and stays: ' || pg_temp.pair('OffFirst'));
end $$;

-- A restore takes its turn too: it can write titles and then the switch, the other way round from a run.
update public.distributor_rule set enabled = true;
select pg_temp.run('one', $q$select public.restore_stage_put('items', 0, '[{"id": 9901, "title": "Restored", "issue_number": "1", "status": "pre_order"}]')::text$q$),
       pg_temp.run('one', $q$select public.restore_stage_put('distributor_rule', 0, '[{"id": 1, "enabled": true}]')::text$q$);
do $$
declare
  o record;
begin
  o := pg_temp.overlap('select public.restore_apply_all(array[''items'', ''distributor_rule''], false)::text', 'select public.refresh_order_choices()::text');
  perform pg_temp.check(o.waited, 'a restore, then a run: the run waits');
  perform pg_temp.check((o.second::jsonb ->> 'moved')::int > 0 and pg_temp.pair('OffFirst') = 'prh P-OffFirst', 'a restore, then a run: the run then does its work, got ' || o.second);
  perform pg_temp.check(pg_temp.id('Restored') = 9901, 'a restore, then a run: the restore did its work');
end $$;
-- No switch row to hold: the restore still works, and brings the row back.
delete from public.distributor_rule;
select pg_temp.run('one', $q$select public.restore_stage_put('distributor_rule', 0, '[{"id": 1, "enabled": true}]')::text$q$);
select pg_temp.run('one', $q$select public.restore_apply_all(array['distributor_rule'], false)::text$q$);
select pg_temp.check((select enabled from public.distributor_rule), 'a restore with no switch row brings it back');

do $$
begin
  if exists (select 1 from fails) then
    raise exception E'failed:\n%', (select string_agg('- ' || message, E'\n' order by n) from fails);
  end if;
end $$;

select dblink_disconnect('one'), dblink_disconnect('two');
\c template1
drop database order_choices_sessions;
