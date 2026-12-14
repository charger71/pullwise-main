-- tools/order-rule.mjs (Distributor rule, step 2a, task 6): the queries it sends, run here as exported (node prints them),
-- on a normal, a locked, a hidden and a leftover-code title. Run with tools/test-db.sh. One transaction, rolled back.
-- Skips quietly where node isn't available (the text can't be fetched).
\set ON_ERROR_STOP on
set client_min_messages = warning;
\set preview_q `node "$PULLWISE_ROOT/tools/order-rule.mjs" --sql preview`
\set ready_q `node "$PULLWISE_ROOT/tools/order-rule.mjs" --sql ready`
\set enabled_q `node "$PULLWISE_ROOT/tools/order-rule.mjs" --sql enabled`
\if :{?preview_q}
\else
  \set preview_q ''
\endif
select :'preview_q' = '' as skip \gset
\if :skip
\echo skipped: node is not available
\quit
\endif
begin;

set client_min_messages = warning;
begin;

insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'owner@example.com'),
  ('00000000-0000-0000-0000-0000000000c1', 'customer@example.com');
insert into public.staff (user_id, name, is_owner) values ('00000000-0000-0000-0000-0000000000a1', 'Olive Owner', true);
update public.trust_settings set verification_enabled = false;

-- Every title here is saved with one distributor's code (its listing comes from the mirror trigger), then given the other
-- distributor's listing. Lunar: $4.99, cutoff in 14 days, out in 40. PRH: $5.99, cutoff in 21 days, out in 47.
create function pg_temp.title(p_title text, p_publisher text, p_category text, p_distributor text, p_sku text, p_linked boolean default true)
returns bigint language plpgsql as $$
declare
  v_id bigint;
begin
  insert into public.items (title, issue_number, publisher, category_id, status, distributor, sku, retail_price, foc_date, release_date,
                            catalog_id, home_distributor, home_sku, catalog_category)
  values (p_title, '1', p_publisher, (select id from public.categories where slug = p_category), 'pre_order', p_distributor, p_sku,
          case when p_distributor = 'prh' then 5.99 else 4.99 end,
          public.shop_today() + case when p_distributor = 'prh' then 21 else 14 end,
          public.shop_today() + case when p_distributor = 'prh' then 47 else 40 end,
          case when p_linked then 9000 + (select count(*) from public.items) end,
          case when p_linked then p_distributor end, case when p_linked then p_sku end, case when p_linked then p_category end)
  returning id into v_id;
  return v_id;
end $$;
create function pg_temp.listing(p_title text, p_distributor text, p_code text) returns void language sql as $$
  insert into public.item_listings (item_id, distributor, stock_code, price_usd, foc_date, on_sale_date)
  select id, p_distributor, p_code, case when p_distributor = 'prh' then 5.99 else 4.99 end,
         public.shop_today() + case when p_distributor = 'prh' then 21 else 14 end,
         public.shop_today() + case when p_distributor = 'prh' then 47 else 40 end
  from public.items where title = p_title $$;
create function pg_temp.item(p_title text) returns public.items language sql as $$ select i from public.items i where title = p_title $$;
-- What the rule answers for one title, as "distributor code state" ("-" for null); null when it has no row.
create function pg_temp.choice(p_title text) returns text language sql as $$
  select concat_ws(' ', coalesce(c.distributor, '-'), coalesce(c.stock_code, '-'), c.order_state)
  from public.items i, public.order_choices(array[i.id]) c where i.title = p_title $$;
-- What the title holds: "distributor code price cutoff release", the dates as days from today.
create function pg_temp.holds(p_title text) returns text language sql as $$
  select concat_ws(' ', coalesce(distributor, '-'), coalesce(sku, '-'), retail_price, coalesce((foc_date - public.shop_today())::text, '-'),
                   coalesce((release_date - public.shop_today())::text, '-'))
  from public.items where title = p_title $$;
-- now() stands still inside this transaction, so a write shows as updated_at leaving this old time.
create function pg_temp.age() returns void language plpgsql as $$
begin
  alter table public.items disable trigger items_touch;
  alter table public.items disable trigger items_mirror_listing;
  update public.items set updated_at = '2020-01-01 00:00:00+00';
  alter table public.items enable trigger items_touch;
  alter table public.items enable trigger items_mirror_listing;
end $$;
create function pg_temp.written() returns text language sql as $$
  select string_agg(title, ', ' order by title) from public.items where updated_at > '2020-01-01 00:00:00+00' $$;


select pg_temp.title('Normal Image', 'Image Comics', 'comics', 'lunar', 'L-N');
select pg_temp.listing('Normal Image', 'prh', 'P-N');
select pg_temp.title('Locked Image', 'Image Comics', 'comics', 'lunar', 'L-LK');
select pg_temp.listing('Locked Image', 'prh', 'P-LK');
select pg_temp.title('Hidden Image', 'Image Comics', 'comics', 'lunar', 'L-H');
select pg_temp.listing('Hidden Image', 'prh', 'P-H');
update public.items set hidden = true where title = 'Hidden Image';
-- The shop's own title (no catalog_id) whose old code left a listing behind: nothing was ever seen of it in a file.
select pg_temp.title('Leftover Image', 'Image Comics', 'comics', 'lunar', 'L-LEFT', false);
select pg_temp.listing('Leftover Image', 'prh', 'P-LEFT');
select pg_temp.title('Stays Lunar', 'Image Comics', 'comics', 'lunar', 'L-S');
do $$ declare v_sub bigint; begin
  insert into public.order_submissions (distributor, location_id, submitted_at) values ('lunar', public.default_location_id(), now()) returning id into v_sub;
  insert into public.order_submission_lines (submission_id, item_id, quantity) select v_sub, id, 3 from public.items where title = 'Locked Image';
end $$;

create temp table preview as :preview_q;
do $$
begin
  assert (select count(*) from preview) = 4, 'one row per title the rule would move, locked ones too';
  assert (select count(*) from preview where title = 'Normal Image #1' and from_name = 'Lunar' and to_name = 'PRH' and from_code = 'L-N' and to_code = 'P-N'
          and not locked and not hidden and not leftover) = 1, 'a normal title: plain';
  assert (select locked and not hidden and not leftover from preview where title = 'Locked Image #1'), 'a title with copies on order is locked';
  assert (select hidden and not locked and not leftover from preview where title = 'Hidden Image #1'), 'a hidden title is flagged';
  assert (select leftover and not hidden and not locked from preview where title = 'Leftover Image #1'), 'a leftover code is flagged';
  assert (select count(*) from preview where leftover) = 1, 'and only that one';
end $$;

-- The copy measure: listings the mirror trigger made are not the catalog's until marked.
create temp table ready1 as :ready_q;
update public.item_listings set from_catalog = true where stock_code in ('L-N', 'L-LK', 'L-H', 'L-S');
create temp table ready2 as :ready_q;
create temp table enabled1 as :enabled_q;
do $$
begin
  assert (select total = 4 and unmarked = 4 from ready1), 'four catalog titles, none marked yet';
  assert (select total = 4 and unmarked = 0 from ready2), 'all marked';
  assert (select enabled = false from enabled1), 'the switch reads off';
end $$;

rollback;
