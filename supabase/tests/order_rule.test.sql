-- tools/order-rule.mjs (Distributor rule, step 2a, task 6): the queries it sends, run here as exported (node prints them),
-- on a normal, a locked, a hidden and a leftover-code title. Run with tools/test-db.sh. One transaction, rolled back.
-- Skips quietly where node isn't available (the text can't be fetched).
\set ON_ERROR_STOP on
set client_min_messages = warning;
\set preview_q `node "$PULLWISE_ROOT/tools/order-rule.mjs" --sql preview`
\set ready_q `node "$PULLWISE_ROOT/tools/order-rule.mjs" --sql ready`
\set enabled_q `node "$PULLWISE_ROOT/tools/order-rule.mjs" --sql enabled`
\set late_q `node "$PULLWISE_ROOT/tools/order-rule.mjs" --sql late`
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

-- A title's own cutoff, price and release date: flagged only where they differ from its present listing and the move changes them.
select pg_temp.title(t, 'Image Comics', 'comics', 'lunar', 'L-' || t), pg_temp.listing(t, 'prh', 'P-' || t)
from unnest(array['Typed Two', 'Typed Release', 'Typed Same', 'Typed Kept', 'Typed Out', 'Typed Hidden', 'Newer Listing', 'No Dist']) t;
update public.items set foc_date = public.shop_today() + 10, retail_price = 3.5 where title = 'Typed Two';
update public.items set release_date = public.shop_today() + 41 where title = 'Typed Release';
update public.items set foc_date = public.shop_today() + 21, retail_price = 5.99 where title = 'Typed Same'; -- what PRH has anyway
update public.items set retail_price = 3.5, release_date = public.shop_today() + 41 where title = 'Typed Kept';
update public.item_listings set price_usd = null, on_sale_date = null where stock_code = 'P-Typed Kept';
update public.items set foc_date = public.shop_today() + 10, status = 'available' where title = 'Typed Out';
update public.items set retail_price = 3.5, hidden = true where title = 'Typed Hidden';
update public.item_listings set foc_date = public.shop_today() + 16 where stock_code = 'L-Newer Listing';
update public.items set distributor = null, home_distributor = null, home_sku = null where title = 'No Dist';
create temp table preview2 as :preview_q;
do $$
declare
  v_flags text := (select string_agg(title || concat(case when own_cutoff then ' cutoff' end, case when own_price then ' price' end, case when own_release then ' release' end), ', ' order by title)
                   from preview2 where own_cutoff or own_price or own_release);
begin
  assert (select count(*) from preview2) = 12, 'setup: all eight more would move: ' || (select count(*) from preview2);
  assert v_flags = 'Newer Listing #1 cutoff, Typed Hidden #1 price, Typed Release #1 release, Typed Two #1 cutoff price', 'what the move replaces: ' || v_flags;
  assert (select from_name is null and from_code = 'L-No Dist' and to_code = 'P-No Dist' from preview2 where title = 'No Dist #1'), 'a title without a distributor still has its code';
end $$;

-- Off: the titles that go back to a cutoff that has passed.
create temp table late0 as :late_q;
select pg_temp.title(t, 'Image Comics', 'comics', 'lunar', 'L-' || t), pg_temp.listing(t, 'prh', 'P-' || t)
from unnest(array['Back Late', 'Back Open', 'Back Hidden', 'Back Sent', 'Back Out', 'Back Taken', 'Back Earlier', 'Back Twin']) t;
select pg_temp.title('Back Own', 'Image Comics', 'comics', 'lunar', 'L-Back Own', false), pg_temp.listing('Back Own', 'prh', 'P-Back Own');
select public.set_order_rule(true);
create temp table late1 as :late_q;
update public.item_listings set foc_date = public.shop_today() - 2 where stock_code like 'L-Back%';
update public.items set foc_date = null where title = 'Back Open';
update public.items set hidden = true where title = 'Back Hidden';
update public.items set status = 'available' where title = 'Back Out';
update public.items set foc_date = public.shop_today() - 4 where title = 'Back Earlier';
do $$ declare v_sub bigint; begin
  insert into public.order_submissions (distributor, location_id, submitted_at) values ('prh', public.default_location_id(), now()) returning id into v_sub;
  insert into public.order_submission_lines (submission_id, item_id, quantity) select v_sub, id, 3 from public.items where title = 'Back Sent';
end $$;
insert into public.items (title, status, distributor, sku) values ('Holder', 'pre_order', 'other', 'H'); -- then given the code below, past the listings
update public.items set distributor = 'lunar', sku = 'L-Back Taken' where title = 'Holder';
-- Two titles remember one pair: the first takes it, though the listing is on the other.
update public.items set home_sku = 'L-Back Twin' where title = 'Typed Two';
create temp table late2 as :late_q;
create temp table held as select id, distributor, foc_date from public.items;
select public.set_order_rule(false);
create temp table late3 as :late_q;
do $$
declare
  v_late text := (select string_agg(title, ', ' order by title) from late2);
begin
  assert not exists (select 1 from late0), 'the switch is off: nothing goes back';
  assert not exists (select 1 from late1), 'no cutoff has passed: none';
  assert v_late = 'Back Hidden #1, Back Late #1, Back Open #1, Back Own #1', 'the titles that go back to a passed cutoff: ' || v_late;
  assert (select hidden from late2 where title = 'Back Hidden #1') and (select count(*) from late2 where hidden) = 1, 'a hidden one is flagged';
  assert (select (home_name, home_code, cutoff) from late2 where title = 'Back Late #1') = ('Lunar'::text, 'L-Back Late'::text, (public.shop_today() - 2)::text), 'where it goes back to';
  assert (select array_agg(id order by id) from late2) =
         (select array_agg(i.id order by i.id) from public.items i join held h using (id)
          where i.distributor is distinct from h.distributor and i.status in ('pre_order', 'coming_soon', 'new_this_wednesday')
            and i.foc_date <= public.reservations_close_through() and (h.foc_date is null or h.foc_date > i.foc_date)),
    'exactly the titles off took back to one';
  assert not exists (select 1 from late3), 'off again: none';
end $$;

rollback;
