-- tools/add-shop.mjs distributorsSql (Distributor settings, step 2c, task 9): a new shop says which distributors it orders from,
-- with the rule on from the start. The text is fetched from the tool (node prints it) and run here as add-shop sends it.
-- Run with tools/test-db.sh. One transaction, rolled back. Skips quietly where node isn't available.
\set ON_ERROR_STOP on
set client_min_messages = warning;
\set prh_q `node --input-type=module -e "import { distributorsSql } from '$PULLWISE_ROOT/tools/add-shop.mjs'; process.stdout.write(distributorsSql({ distributors: ['prh'] }))"`
\set prh_hide_q `node --input-type=module -e "import { distributorsSql } from '$PULLWISE_ROOT/tools/add-shop.mjs'; process.stdout.write(distributorsSql({ distributors: ['prh'], otherTitles: 'hide' }))"`
\set both_q `node --input-type=module -e "import { distributorsSql } from '$PULLWISE_ROOT/tools/add-shop.mjs'; process.stdout.write(distributorsSql({ distributors: ['lunar', 'prh'] }))"`
\set unknown_q `node --input-type=module -e "import { distributorsSql } from '$PULLWISE_ROOT/tools/add-shop.mjs'; process.stdout.write(distributorsSql({ distributors: ['prh', 'diamond'] }))"`
\set soon_q `node --input-type=module -e "import { distributorsSql } from '$PULLWISE_ROOT/tools/add-shop.mjs'; process.stdout.write(distributorsSql({ distributors: ['comet'] }))"`
\set node `command -v node >/dev/null 2>&1 && echo on || echo off`
\if :node
\else
\echo skipped: node is not available
\quit
\endif
-- With node there, the text must have come: a tool that fails to print it fails here.
select :'prh_q' = '' or :'both_q' = '' or :'unknown_q' = '' as missing \gset
\if :missing
select 1 / 0 as "distributorsSql printed nothing";
\endif
begin;

-- The texts, where plpgsql can run them.
select set_config('t.prh', :'prh_q', false), set_config('t.prh_hide', :'prh_hide_q', false), set_config('t.both', :'both_q', false),
       set_config('t.unknown', :'unknown_q', false), set_config('t.soon', :'soon_q', false);
create function pg_temp.run(p_name text) returns void language plpgsql as $$ begin execute current_setting('t.' || p_name); end $$;
create function pg_temp.error(p_name text) returns text language plpgsql as $$
begin
  execute current_setting('t.' || p_name);
  return null;
exception when others then
  return sqlerrm;
end $$;
-- What the shop holds: its overrides, then the switch.
create function pg_temp.state() returns text language sql as $$
  select coalesce((select string_agg(concat_ws(' ', distributor, coalesce(mode, '-'), coalesce(rank::text, '-')), ', ' order by distributor)
                   from public.shop_distributors), 'none')
         || ' / ' || (select case when enabled then 'on' else 'off' end || coalesce(' ' || changed_at::text, '') from public.distributor_rule) $$;

insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000000a1', 'owner@example.com');
insert into public.staff (user_id, name, is_owner) values ('00000000-0000-0000-0000-0000000000a1', 'Olive Owner', true);
insert into public.distributors (key, name, status) values ('comet', 'Comet', 'coming_soon');

do $$
declare
  v_before text;
begin
  -- A key the shop doesn't have, or one not open yet, is refused, and nothing is written.
  assert pg_temp.error('unknown') = 'Unknown distributor: diamond', pg_temp.error('unknown');
  assert pg_temp.error('soon') = 'Unknown distributor: comet', pg_temp.error('soon');
  assert pg_temp.state() = 'none / off', pg_temp.state();

  -- Once the shop has any title, setup changes nothing: a catalog title (the hourly copy has started), or a title of its own
  -- (as all of the master catalog's are, catalog_id null), as a by-hand run against the catalog would find.
  insert into public.items (title, status, catalog_id) values ('From The Catalog', 'pre_order', 9001);
  perform pg_temp.run('prh');
  assert pg_temp.state() = 'none / off', pg_temp.state();
  delete from public.items where catalog_id = 9001;
  insert into public.items (title, status, distributor, sku, retail_price) values ('Catalog''s Own Title', 'pre_order', 'prh', 'PRH-1', 3.99);
  perform pg_temp.run('prh');
  assert pg_temp.state() = 'none / off', pg_temp.state();
  delete from public.items where title = 'Catalog''s Own Title';

  -- Only PRH: Lunar is the one override (its titles are asked about in store), and the rule is on.
  perform pg_temp.run('prh');
  assert pg_temp.state() = 'lunar ask_in_store - / on ' || now()::text, pg_temp.state();
  assert (select count(*) from public.staff_audit) = 0, 'setup is not an owner''s change: no history';

  -- Run again: nothing changes.
  v_before := pg_temp.state();
  perform pg_temp.run('prh');
  assert pg_temp.state() = v_before, pg_temp.state();

  -- Run again with other answers before the owner has changed anything: the new answers, the switch untouched.
  perform pg_temp.run('prh_hide');
  assert pg_temp.state() = 'lunar hide - / on ' || now()::text, pg_temp.state();
  perform pg_temp.run('both');
  assert pg_temp.state() = 'none / on ' || now()::text, 'both: no override, rule on: ' || pg_temp.state();

  -- A shop's own title, added after setup (both ordered, rule on): a run with other answers now changes nothing, not the
  -- choices, the switch, nor the title's state.
  insert into public.items (title, status, distributor, sku, retail_price) values ('Own Lunar Title', 'pre_order', 'lunar', 'LUN-1', 3.99);
  v_before := pg_temp.state() || ' / ' || coalesce((select order_state::text from public.items where title = 'Own Lunar Title'), '-');
  perform pg_temp.run('prh');
  assert pg_temp.state() || ' / ' || coalesce((select order_state::text from public.items where title = 'Own Lunar Title'), '-') = v_before,
    pg_temp.state();
  assert v_before like 'none / on%', v_before;
  delete from public.items where title = 'Own Lunar Title';

  -- After the owner changes a setting, setup never undoes it, whatever it is asked.
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', true);
  perform public.set_shop_distributor('prh', 'ask_in_store');
  perform set_config('request.jwt.claim.sub', '', true);
  v_before := pg_temp.state();
  assert v_before like 'prh ask_in_store - / on%', v_before;
  perform pg_temp.run('both');
  perform pg_temp.run('prh_hide');
  assert pg_temp.state() = v_before, pg_temp.state();
end $$;

rollback;
