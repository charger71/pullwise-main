-- Distributor rule, step 2a, task 3 (20270506000000_catalog_apply_rule.sql): the hourly copy with the rule's switch off and
-- on, the listing mirror for titles from the catalog, and the copies of the catalog's distributors and publisher defaults.
-- Run with tools/test-db.sh. One transaction, rolled back. A failed check raises an exception.
\set ON_ERROR_STOP on
set client_min_messages = warning;
begin;

-- A catalog title row and a catalog listing row. Lunar: $4.99, cutoff in 14 days, out in 40. PRH: $5.99, 21 and 47.
create function pg_temp.day(p_days int) returns text language sql as $$ select (public.shop_today() + p_days)::text $$;
create function pg_temp.terms(p_distributor text) returns jsonb language sql as $$
  select case when p_distributor = 'prh' then jsonb_build_object('price', 5.99, 'foc', pg_temp.day(21), 'out', pg_temp.day(47))
              else jsonb_build_object('price', 4.99, 'foc', pg_temp.day(14), 'out', pg_temp.day(40)) end $$;
create function pg_temp.trow(p_id bigint, p_distributor text, p_sku text, p_more jsonb default '{}') returns jsonb language sql as $$
  select jsonb_build_object('id', p_id, 'title', 'T' || p_id, 'issue_number', '1', 'publisher', 'Image Comics', 'category_slug', 'comics',
                            'distributor', p_distributor, 'sku', p_sku, 'retail_price', t -> 'price', 'foc_date', t -> 'foc',
                            'release_date', t -> 'out', 'status', 'pre_order') || p_more
  from pg_temp.terms(p_distributor) t $$;
create function pg_temp.lrow(p_id bigint, p_distributor text, p_code text, p_more jsonb default '{}') returns jsonb language sql as $$
  select jsonb_build_object('item_id', p_id, 'distributor', p_distributor, 'stock_code', p_code, 'price_usd', t -> 'price',
                            'foc_date', t -> 'foc', 'on_sale_date', t -> 'out') || p_more
  from pg_temp.terms(p_distributor) t $$;
create function pg_temp.titles(variadic p_rows jsonb[]) returns jsonb language sql as $$ select public.catalog_apply(to_jsonb(p_rows)) $$;
create function pg_temp.listings(variadic p_rows jsonb[]) returns jsonb language sql as $$ select public.catalog_apply_listings(to_jsonb(p_rows)) $$;
create function pg_temp.item(p_id bigint) returns public.items language sql as $$ select i from public.items i where catalog_id = p_id $$;
-- What a title holds and what a listing says: code, price, then the cutoff and release date as days from today.
create function pg_temp.holds(p_id bigint) returns text language sql as $$
  select concat_ws(' ', coalesce(distributor, '-'), coalesce(sku, '-'), retail_price, coalesce((foc_date - public.shop_today())::text, '-'),
                   coalesce((release_date - public.shop_today())::text, '-'))
  from public.items where catalog_id = p_id $$;
create function pg_temp.lists(p_code text) returns text language sql as $$
  select concat_ws(' ', i.catalog_id, l.distributor, l.price_usd, coalesce((l.foc_date - public.shop_today())::text, '-'),
                   coalesce((l.on_sale_date - public.shop_today())::text, '-'))
  from public.item_listings l join public.items i on i.id = l.item_id where l.stock_code = p_code $$;
create function pg_temp.marked(p_code text) returns boolean language sql as $$ select from_catalog from public.item_listings where stock_code = p_code $$;
-- now() stands still inside this transaction, so a write shows as updated_at leaving this old time.
create function pg_temp.age() returns void language plpgsql as $$
begin
  alter table public.items disable trigger items_touch;
  alter table public.item_listings disable trigger item_listings_touch;
  update public.items set updated_at = '2020-01-01 00:00:00+00';
  update public.item_listings set updated_at = '2020-01-01 00:00:00+00';
  alter table public.items enable trigger items_touch;
  alter table public.item_listings enable trigger item_listings_touch;
end $$;
create function pg_temp.written() returns text language sql as $$
  select string_agg(x, ', ' order by x) from (
    select title from public.items where updated_at > '2020-01-01 00:00:00+00'
    union all select stock_code from public.item_listings where updated_at > '2020-01-01 00:00:00+00') w(x) $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- The catalog's distributors and publisher defaults
-- ---------------------------------------------------------------------------------------------------------------------
do $$
declare
  old_ts timestamptz := '2020-01-01 00:00:00+00';
  r jsonb; d jsonb; p jsonb;
begin
  d := '[{"key": "sns", "name": "Simon & Schuster", "status": "coming_soon", "closed_on": null, "default_rank": 3}]';
  r := public.catalog_apply_distributors(d);
  assert r = '{"inserted": 1, "updated": 0, "unchanged": 0, "failed": 0, "error": null}', 'distributors, new: ' || r::text;
  assert (select (name, status, default_rank) from public.distributors where key = 'sns') = ('Simon & Schuster'::text, 'coming_soon'::text, 3), 'distributors: stored';
  alter table public.distributors disable trigger distributors_touch;
  update public.distributors set updated_at = old_ts;
  alter table public.distributors enable trigger distributors_touch;
  r := public.catalog_apply_distributors(d);
  assert r = '{"inserted": 0, "updated": 0, "unchanged": 1, "failed": 0, "error": null}', 'distributors, the same rows again: ' || r::text;
  assert not exists (select 1 from public.distributors where updated_at <> old_ts), 'distributors, the same rows again: nothing written';
  r := public.catalog_apply_distributors(jsonb_set(d, '{0,default_rank}', '1'));
  assert (r->>'updated')::int = 1, 'distributors, a changed rank: ' || r::text;
  assert (select default_rank from public.distributors where key = 'sns') = 1, 'distributors, the changed rank is stored';
  r := public.catalog_apply_distributors('[{"key": "sns", "name": "Simon & Schuster", "status": "closed", "closed_on": "2027-01-31", "default_rank": 1}]');
  assert (select (status, closed_on) from public.distributors where key = 'sns') = ('closed'::text, date '2027-01-31'), 'distributors: a closing is copied';
  r := public.catalog_apply_distributors('[{"key": "all", "name": "Bad", "status": "active"}, {"key": "ok", "name": "Fine", "status": "active"}]');
  assert (r->>'failed')::int = 1 and (r->>'inserted')::int = 1 and r->>'error' like '%all%', 'distributors: a bad row is counted and the rest go on: ' || r::text;
  assert (select count(*) from public.distributors where key in ('lunar', 'prh', 'other')) = 3, 'distributors: the ones not sent stay';

  p := '[{"publisher_key": "boom", "format": "trades", "distributor": "prh"}]';
  r := public.catalog_apply_publisher_defaults(p);
  assert r = '{"inserted": 1, "updated": 0, "unchanged": 0, "failed": 0, "error": null}', 'publisher defaults, new: ' || r::text;
  assert (select distributor from public.distributor_publisher_defaults where publisher_key = 'boom' and format = 'trades') = 'prh', 'publisher defaults: stored';
  alter table public.distributor_publisher_defaults disable trigger distributor_publisher_defaults_touch;
  update public.distributor_publisher_defaults set updated_at = old_ts;
  alter table public.distributor_publisher_defaults enable trigger distributor_publisher_defaults_touch;
  r := public.catalog_apply_publisher_defaults(p);
  assert r = '{"inserted": 0, "updated": 0, "unchanged": 1, "failed": 0, "error": null}', 'publisher defaults, the same rows again: ' || r::text;
  assert not exists (select 1 from public.distributor_publisher_defaults where updated_at <> old_ts), 'publisher defaults, the same rows again: nothing written';
  r := public.catalog_apply_publisher_defaults(jsonb_set(p, '{0,distributor}', 'null'));
  assert (r->>'updated')::int = 1, 'publisher defaults, a null distributor: ' || r::text;
  assert (select distributor is null from public.distributor_publisher_defaults where publisher_key = 'boom' and format = 'trades'), 'publisher defaults: a removed default keeps its row';
  r := public.catalog_apply_publisher_defaults('[{"publisher_key": "x", "format": "nope"}, {"publisher_key": "x", "format": "issues", "distributor": "lunar"}]');
  assert (r->>'failed')::int = 1 and (r->>'inserted')::int = 1, 'publisher defaults: a bad row is counted and the rest go on: ' || r::text;
  assert (select count(*) from public.distributor_publisher_defaults where publisher_key in ('dc', 'titan')) = 4, 'publisher defaults: the ones not sent stay';

  assert not has_function_privilege('authenticated', 'public.catalog_apply_distributors(jsonb)', 'execute')
     and not has_function_privilege('anon', 'public.catalog_apply_distributors(jsonb)', 'execute')
     and has_function_privilege('service_role', 'public.catalog_apply_distributors(jsonb)', 'execute'), 'distributors: the service role only';
  assert not has_function_privilege('authenticated', 'public.catalog_apply_publisher_defaults(jsonb)', 'execute')
     and not has_function_privilege('anon', 'public.catalog_apply_publisher_defaults(jsonb)', 'execute')
     and has_function_privilege('service_role', 'public.catalog_apply_publisher_defaults(jsonb)', 'execute'), 'publisher defaults: the service role only';
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- The switch off: titles as today
-- ---------------------------------------------------------------------------------------------------------------------
do $$
declare
  r jsonb;
  v_own bigint;
begin
  assert not (select enabled from public.distributor_rule), 'setup: the switch is off';
  perform pg_temp.titles(pg_temp.trow(1, 'prh', 'P1'), pg_temp.trow(2, 'lunar', 'L2'));
  assert (pg_temp.item(1)).home_distributor = 'prh' and (pg_temp.item(1)).home_sku = 'P1' and (pg_temp.item(1)).catalog_category = 'comics', 'off: a new title knows its home and category';

  r := pg_temp.titles(pg_temp.trow(1, 'lunar', 'L1'));
  assert (r->>'updated')::int = 1 and pg_temp.holds(1) = 'lunar L1 4.99 14 40', 'off: the catalog moves a title to Lunar and the shop follows: ' || pg_temp.holds(1);
  assert (pg_temp.item(1)).home_distributor = 'lunar' and (pg_temp.item(1)).home_sku = 'L1', 'off: and its home with it';
  r := pg_temp.titles(pg_temp.trow(1, null, null));
  assert (pg_temp.item(1)).home_distributor = 'lunar' and (pg_temp.item(1)).home_sku = 'L1', 'a row with no distributor or code leaves the home alone';
  r := pg_temp.titles(pg_temp.trow(1, 'lunar', 'L1', '{"category_slug": "trades"}'));
  assert (r->>'updated')::int = 1 and (pg_temp.item(1)).catalog_category = 'trades', 'a changed category alone is a change: ' || r::text;

  -- A hand-typed cutoff stays on the title; its listing is the catalog's.
  perform pg_temp.age();
  update public.items set foc_date = public.shop_today() + 10 where catalog_id = 2;
  assert pg_temp.lists('L2') = '2 lunar 4.99 14 40', 'off: a hand-typed cutoff leaves the listing unchanged: ' || pg_temp.lists('L2');
  assert (select updated_at from public.item_listings where stock_code = 'L2') = '2020-01-01 00:00:00+00', 'off: and does not write it';
  perform pg_temp.listings(pg_temp.lrow(2, 'lunar', 'L2')); -- marks it as the catalog's
  r := pg_temp.listings(pg_temp.lrow(2, 'lunar', 'L2'));
  assert (r->>'unchanged')::int = 1, 'off: the listing already matches the catalog''s: ' || r::text;
  perform pg_temp.age();
  r := pg_temp.listings(pg_temp.lrow(2, 'lunar', 'L2', jsonb_build_object('price_usd', 6.99, 'foc_date', pg_temp.day(12), 'on_sale_date', pg_temp.day(60))));
  assert (r->>'updated')::int = 1 and pg_temp.lists('L2') = '2 lunar 6.99 12 60', 'off: a listing row changes the listing: ' || pg_temp.lists('L2');
  assert pg_temp.holds(2) = 'lunar L2 4.99 10 40' and (pg_temp.item(2)).updated_at = '2020-01-01 00:00:00+00', 'off: and never the title: ' || pg_temp.holds(2);

  -- A title saved by hand with a code it has no listing for gets one.
  update public.items set sku = 'L2-TYPED' where catalog_id = 2;
  assert pg_temp.lists('L2-TYPED') = '2 lunar 4.99 10 40', 'a missing listing is still added: ' || pg_temp.lists('L2-TYPED');

  -- The shop's own title mirrors as before, and isn't matched by a code staff corrected: that code can be another book's.
  insert into public.items (title, issue_number, status, distributor, sku, retail_price, foc_date, release_date)
  values ('Own', '1', 'pre_order', 'lunar', 'L3', 4.99, public.shop_today() + 14, public.shop_today() + 40) returning id into v_own;
  update public.items set foc_date = public.shop_today() + 9 where id = v_own;
  assert (select foc_date from public.item_listings where stock_code = 'L3') = public.shop_today() + 9, 'the shop''s own title still mirrors its dates';
  update public.items set sku = 'L3-TYPED' where id = v_own;
  r := pg_temp.titles(pg_temp.trow(3, 'lunar', 'L3'));
  assert (r->>'inserted')::int = 1 and (pg_temp.item(3)).id <> v_own, 'off: a corrected code is not a match, a new title is added: ' || r::text;
  assert pg_temp.holds(3) = 'lunar L3 4.99 14 40', 'off: the new title has the code: ' || pg_temp.holds(3);
  assert (select title = 'Own' and catalog_id is null and distributor = 'lunar' and sku = 'L3-TYPED' and foc_date = public.shop_today() + 9
          from public.items where id = v_own), 'off: the shop''s title is untouched';
end $$;

-- Listings the catalog has are marked (from_catalog) by the copy, once, whatever the switch says, and nothing else is written.
do $$
declare
  r jsonb; row_60 jsonb; v_on boolean;
begin
  foreach v_on in array array[false, true] loop
    update public.distributor_rule set enabled = false;
    perform pg_temp.titles(pg_temp.trow(case when v_on then 61 else 60 end, 'lunar', case when v_on then 'L61' else 'L60' end));
    update public.distributor_rule set enabled = v_on;
    row_60 := case when v_on then pg_temp.lrow(61, 'lunar', 'L61') else pg_temp.lrow(60, 'lunar', 'L60') end;
    assert not pg_temp.marked(row_60 ->> 'stock_code'), format('switch %s: a mirrored listing starts unmarked', v_on);
    update public.items set foc_date = public.shop_today() + 10 where catalog_id = (row_60 ->> 'item_id')::bigint;
    assert not pg_temp.marked(row_60 ->> 'stock_code'), format('switch %s: saving the title does not mark it', v_on);
    perform pg_temp.age();
    r := pg_temp.listings(row_60);
    assert (r->>'updated')::int = 1 and pg_temp.marked(row_60 ->> 'stock_code'), format('switch %s: the copy marks it: %s', v_on, r);
    assert pg_temp.written() = row_60 ->> 'stock_code', format('switch %s: marking writes only the listing: %s', v_on, pg_temp.written());
    assert (pg_temp.item((row_60 ->> 'item_id')::bigint)).foc_date = public.shop_today() + 10, format('switch %s: marking leaves a hand-typed cutoff alone', v_on);
    perform pg_temp.age();
    r := pg_temp.listings(row_60);
    assert (r->>'unchanged')::int = 1 and pg_temp.written() is null, format('switch %s: the same row again keeps updated_at: %s', v_on, r);
    update public.items set price = 8 where catalog_id = (row_60 ->> 'item_id')::bigint;
    assert pg_temp.marked(row_60 ->> 'stock_code'), format('switch %s: a title save keeps the mark', v_on);
  end loop;
  update public.distributor_rule set enabled = false;

  -- A shop's import writes a listing with its own columns only (js/import/apply.js).
  insert into public.item_listings (item_id, distributor, stock_code, price_usd, full_title, last_seen_on)
  values ((pg_temp.item(60)).id, 'lunar', 'L60', 4.5, 'T60', public.shop_today())
  on conflict (distributor, stock_code) do update set item_id = excluded.item_id, price_usd = excluded.price_usd, full_title = excluded.full_title, last_seen_on = excluded.last_seen_on;
  assert pg_temp.marked('L60'), 'a shop import keeps the mark';
  r := pg_temp.listings(pg_temp.lrow(60, 'prh', 'P60'));
  assert (r->>'inserted')::int = 1 and pg_temp.marked('P60'), 'a listing the copy adds is marked';
  delete from public.item_listings where stock_code = 'L60';
  perform public.fill_item_listings();
  assert not pg_temp.marked('L60'), 'fill_item_listings does not mark';

  -- Before this release a typed cutoff was mirrored onto the listing: the re-read puts the listing right, not the title.
  update public.item_listings set foc_date = public.shop_today() + 10 where stock_code = 'L60';
  r := pg_temp.listings(pg_temp.lrow(60, 'lunar', 'L60'));
  assert pg_temp.lists('L60') = '60 lunar 4.99 14 40' and pg_temp.marked('L60') and (pg_temp.item(60)).foc_date = public.shop_today() + 10,
    'off: a listing holding the typed cutoff is put right and marked, the title keeps it: ' || pg_temp.lists('L60');
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- The switch on
-- ---------------------------------------------------------------------------------------------------------------------
-- Made while it is off. 10: PRH's. 11: Lunar's, with a hand-typed cutoff. 12: Lunar's. 13: PRH's. 14: no code in the catalog.
-- 15, 16: Lunar's, 16 on order. 17: PRH's, on order.
select pg_temp.titles(pg_temp.trow(10, 'prh', 'P10'), pg_temp.trow(11, 'lunar', 'L11'), pg_temp.trow(12, 'lunar', 'L12'), pg_temp.trow(13, 'prh', 'P13'),
                      pg_temp.trow(14, 'other', null), pg_temp.trow(15, 'lunar', 'S1'), pg_temp.trow(16, 'lunar', 'S1B'), pg_temp.trow(17, 'prh', 'P17'));
update public.items set foc_date = public.shop_today() + 10 where catalog_id = 11;
insert into public.reservation_orders (name, phone, email) values ('Ann', '555-0001', 'ann@example.com');
insert into public.reservations (order_id, item_id, quantity, status)
select o.id, i.id, 1, (case when i.catalog_id = 11 then 'open' else 'ordered' end)::public.reservation_status
from public.reservation_orders o, public.items i where i.catalog_id in (11, 16, 17);
update public.distributor_rule set enabled = true;

do $$
declare
  r jsonb; row_10 jsonb; row_11 jsonb; lst_11 jsonb;
begin
  -- Lunar takes over a title in the catalog that the shop orders from PRH.
  assert not pg_temp.marked('P10'), 'setup: the catalog has not confirmed P10';
  row_10 := pg_temp.trow(10, 'lunar', 'L10');
  r := pg_temp.titles(row_10);
  assert (r->>'updated')::int = 1 and (r->>'failed')::int = 0, 'takeover: ' || r::text;
  assert pg_temp.holds(10) = 'prh P10 5.99 21 47', 'takeover: the title keeps PRH''s code, price and dates: ' || pg_temp.holds(10);
  assert pg_temp.lists('L10') = '10 lunar 4.99 14 40', 'takeover: the Lunar listing is added with Lunar''s price and dates: ' || coalesce(pg_temp.lists('L10'), 'none');
  assert (pg_temp.item(10)).home_distributor = 'lunar' and (pg_temp.item(10)).home_sku = 'L10', 'takeover: home is Lunar';
  assert pg_temp.marked('L10'), 'takeover: the added listing is marked as the catalog''s';
  perform pg_temp.age();
  r := pg_temp.titles(row_10);
  assert (r->>'unchanged')::int = 1 and pg_temp.written() is null, 'takeover: the same row again writes nothing: ' || r::text || coalesce(pg_temp.written(), '');
  -- Only Lunar's dates moved: nothing for a title ordered from PRH.
  r := pg_temp.titles(row_10 || jsonb_build_object('release_date', pg_temp.day(70), 'retail_price', 9.99, 'foc_date', pg_temp.day(30)));
  assert (r->>'unchanged')::int = 1 and pg_temp.written() is null, 'takeover: Lunar''s new dates write nothing on a PRH title: ' || r::text;
  -- The listing is deleted: it comes back, and that is a change.
  delete from public.item_listings where stock_code = 'L10';
  r := pg_temp.titles(row_10);
  assert (r->>'updated')::int = 1 and pg_temp.lists('L10') = '10 lunar 4.99 14 40', 'a missing listing alone is added: ' || r::text;
  -- Canceled and back: the status comes from the date of the distributor it is ordered from.
  perform pg_temp.titles(row_10 || '{"status": "canceled"}');
  assert (pg_temp.item(10)).status = 'canceled', 'takeover: canceled in the catalog, canceled here';
  perform pg_temp.titles(row_10 || jsonb_build_object('status', 'available', 'release_date', pg_temp.day(-60)));
  assert (pg_temp.item(10)).status = 'pre_order' and (pg_temp.item(10)).arrived_on is null and pg_temp.holds(10) = 'prh P10 5.99 21 47',
    'takeover: back from canceled it is not out before PRH''s date: ' || (pg_temp.item(10)).status;

  -- A new description reaches the title and leaves a hand-typed cutoff alone.
  row_11 := pg_temp.trow(11, 'lunar', 'L11', '{"description": "New words"}');
  r := pg_temp.titles(row_11);
  assert (r->>'updated')::int = 1 and (pg_temp.item(11)).description = 'New words', 'a new description reaches the title: ' || r::text;
  assert pg_temp.holds(11) = 'lunar L11 4.99 10 40', 'and leaves the hand-typed cutoff alone: ' || pg_temp.holds(11);
  perform pg_temp.age();
  r := pg_temp.titles(row_11);
  assert (r->>'unchanged')::int = 1 and pg_temp.written() is null, 'the same row again writes nothing, whatever the typed cutoff: ' || r::text;

  -- The same listing row again, with the hand-typed cutoff on the title.
  lst_11 := pg_temp.lrow(11, 'lunar', 'L11');
  perform pg_temp.listings(lst_11); -- marks it as the catalog's
  perform pg_temp.age();
  r := pg_temp.listings(lst_11);
  assert (r->>'unchanged')::int = 1, 'the same listing row: unchanged: ' || r::text;
  assert pg_temp.holds(11) = 'lunar L11 4.99 10 40', 'the same listing row: the typed cutoff is kept: ' || pg_temp.holds(11);
  assert pg_temp.written() is null, 'the same listing row writes nothing: ' || pg_temp.written();

  -- A new release date on the listing reaches the title, alone.
  r := pg_temp.listings(lst_11 || jsonb_build_object('on_sale_date', pg_temp.day(54)));
  assert (r->>'updated')::int = 1 and (pg_temp.item(11)).release_date = public.shop_today() + 54, 'a listing''s new release date reaches its title: ' || pg_temp.holds(11);
  assert (pg_temp.item(11)).foc_date = public.shop_today() + 10, 'and the hand-typed cutoff stays: ' || pg_temp.holds(11);
  assert (select delayed_from from public.reservations where item_id = (pg_temp.item(11)).id) = public.shop_today() + 40, 'and the open reservation notes the delay';
  -- Price and cutoff the same way.
  r := pg_temp.listings(lst_11 || jsonb_build_object('on_sale_date', pg_temp.day(54), 'price_usd', 6.99));
  assert pg_temp.holds(11) = 'lunar L11 6.99 10 54' and (pg_temp.item(11)).price = 6.99, 'a new price reaches the title and what the shop charges: ' || pg_temp.holds(11);
  r := pg_temp.listings(lst_11 || jsonb_build_object('on_sale_date', pg_temp.day(54), 'price_usd', 6.99, 'foc_date', pg_temp.day(16)));
  assert pg_temp.holds(11) = 'lunar L11 6.99 16 54', 'the cutoff changed in the catalog: it replaces the typed one: ' || pg_temp.holds(11);
  -- A change that isn't price or dates leaves the title alone.
  perform pg_temp.age();
  r := pg_temp.listings(lst_11 || jsonb_build_object('on_sale_date', pg_temp.day(54), 'price_usd', 6.99, 'foc_date', pg_temp.day(16), 'full_title', 'T11 #1'));
  assert (r->>'updated')::int = 1 and pg_temp.written() = 'L11', 'a new wording changes only the listing: ' || pg_temp.written();

  -- A listing row for a title ordered from the other distributor.
  perform pg_temp.age();
  r := pg_temp.listings(pg_temp.lrow(10, 'lunar', 'L10', jsonb_build_object('on_sale_date', pg_temp.day(61), 'foc_date', pg_temp.day(30), 'price_usd', 9)));
  assert (r->>'updated')::int = 1 and pg_temp.lists('L10') = '10 lunar 9 30 61', 'the other distributor''s listing changes: ' || pg_temp.lists('L10');
  assert pg_temp.holds(10) = 'prh P10 5.99 21 47' and pg_temp.written() = 'L10', 'and only the listing: ' || pg_temp.written();

  -- A locked title.
  assert public._title_locked((pg_temp.item(17)).id), 'setup: 17 is on order';
  r := pg_temp.listings(pg_temp.lrow(17, 'prh', 'P17', jsonb_build_object('on_sale_date', pg_temp.day(63))));
  assert pg_temp.holds(17) = 'prh P17 5.99 21 63', 'a locked title gets its own distributor''s new release date: ' || pg_temp.holds(17);

  -- Under Other with no code: the row's dates, as today.
  r := pg_temp.titles(pg_temp.trow(14, 'other', null, jsonb_build_object('release_date', pg_temp.day(80), 'foc_date', pg_temp.day(50), 'retail_price', 7)));
  assert (r->>'updated')::int = 1 and pg_temp.holds(14) = 'other - 7.00 50 80', 'under Other with no code it takes the row''s dates: ' || pg_temp.holds(14);

  -- The catalog corrects a Lunar code and the release date in one row.
  assert public._title_locked((pg_temp.item(16)).id) and not public._title_locked((pg_temp.item(15)).id), 'setup: 16 is on order, 15 is not';
  r := pg_temp.titles(pg_temp.trow(15, 'lunar', 'S2', jsonb_build_object('release_date', pg_temp.day(55))),
                      pg_temp.trow(16, 'lunar', 'S2B', jsonb_build_object('release_date', pg_temp.day(55))));
  assert pg_temp.holds(15) = 'lunar S1 4.99 14 55', 'a corrected code: the title keeps its own and gets the new release date: ' || pg_temp.holds(15);
  assert pg_temp.holds(16) = 'lunar S1B 4.99 14 55', 'a corrected code: also when it is locked: ' || pg_temp.holds(16);
  assert pg_temp.lists('S2') = '15 lunar 4.99 14 55' and (pg_temp.item(15)).home_sku = 'S2', 'a corrected code: its listing and home follow the catalog: ' || pg_temp.lists('S2');

  -- A new title.
  r := pg_temp.titles(pg_temp.trow(18, 'lunar', 'L18'));
  assert (r->>'inserted')::int = 1 and pg_temp.holds(18) = 'lunar L18 4.99 14 40' and pg_temp.lists('L18') = '18 lunar 4.99 14 40', 'a new title comes in as the catalog has it: ' || r::text;
  assert (pg_temp.item(18)).home_sku = 'L18', 'with its home';
  -- A title with no code yet takes the catalog's.
  r := pg_temp.titles(pg_temp.trow(14, 'lunar', 'L14'));
  assert pg_temp.holds(14) = 'lunar L14 4.99 14 40', 'a title with no code takes the row''s code and dates: ' || pg_temp.holds(14);
end $$;

-- The catalog moves a listing to another title.
do $$
declare
  r jsonb;
begin
  -- Both are ordered from Lunar, and 20 has a PRH code that is really 21's.
  perform pg_temp.titles(pg_temp.trow(20, 'lunar', 'L20'), pg_temp.trow(21, 'lunar', 'L21'));
  perform pg_temp.listings(pg_temp.lrow(20, 'prh', 'P21'));
  assert pg_temp.lists('P21') = '20 prh 5.99 21 47', 'setup: 20 has the code';
  r := pg_temp.listings(pg_temp.lrow(21, 'prh', 'P21'));
  assert (r->>'updated')::int = 1 and pg_temp.lists('P21') = '21 prh 5.99 21 47', 'the listing moves to the title the catalog names: ' || pg_temp.lists('P21');
  assert public.apply_order_choices(array[(pg_temp.item(20)).id, (pg_temp.item(21)).id]) = 1, 'one title moves';
  assert pg_temp.holds(20) = 'lunar L20 4.99 14 40' and pg_temp.holds(21) = 'prh P21 5.99 21 47', 'each title has its own code: ' || pg_temp.holds(20) || ', ' || pg_temp.holds(21);

  -- The title it moves from was already ordered under it: that one lets go of the code first, the other takes it on the next run.
  perform pg_temp.titles(pg_temp.trow(22, 'lunar', 'L22'), pg_temp.trow(23, 'lunar', 'L23'));
  perform pg_temp.listings(pg_temp.lrow(22, 'prh', 'P23'));
  perform public.apply_order_choices(array[(pg_temp.item(22)).id, (pg_temp.item(23)).id]);
  assert pg_temp.holds(22) = 'prh P23 5.99 21 47', 'setup: 22 is ordered under the code';
  perform pg_temp.listings(pg_temp.lrow(23, 'prh', 'P23'));
  assert pg_temp.lists('P23') = '23 prh 5.99 21 47', 'a listing in use by an unlocked title moves too: ' || pg_temp.lists('P23');
  perform public.apply_order_choices(array[(pg_temp.item(22)).id, (pg_temp.item(23)).id]);
  perform public.apply_order_choices(array[(pg_temp.item(22)).id, (pg_temp.item(23)).id]);
  assert pg_temp.holds(22) = 'lunar L22 4.99 14 40' and pg_temp.holds(23) = 'prh P23 5.99 21 47', 'in use: each title has its own code: ' || pg_temp.holds(22) || ', ' || pg_temp.holds(23);

  -- A locked holder keeps it.
  perform pg_temp.age();
  r := pg_temp.listings(pg_temp.lrow(12, 'prh', 'P17', jsonb_build_object('on_sale_date', pg_temp.day(90))));
  assert (r->>'unchanged')::int = 1 and pg_temp.lists('P17') = '17 prh 5.99 21 63' and pg_temp.written() is null, 'a locked holder keeps the listing as it is: ' || pg_temp.lists('P17');
  perform public.apply_order_choices(array[(pg_temp.item(12)).id, (pg_temp.item(17)).id]);
  assert pg_temp.holds(17) = 'prh P17 5.99 21 63' and pg_temp.holds(12) = 'lunar L12 4.99 14 40', 'a locked holder: each title keeps its code: ' || pg_temp.holds(17) || ', ' || pg_temp.holds(12);

  -- A shop's own title keeps it.
  insert into public.items (title, issue_number, status, distributor, sku) values ('Own 2', '1', 'pre_order', 'prh', 'P-OWN');
  r := pg_temp.listings(pg_temp.lrow(12, 'prh', 'P-OWN'));
  assert (r->>'unchanged')::int = 1 and (select i.title from public.item_listings l join public.items i on i.id = l.item_id where l.stock_code = 'P-OWN') = 'Own 2',
    'a listing on the shop''s own title stays: ' || r::text;
  assert not pg_temp.marked('P-OWN'), 'a listing on the shop''s own title is not marked';

  -- With the switch off too: shops' listings match the catalog's before it goes on.
  update public.distributor_rule set enabled = false;
  perform pg_temp.age();
  r := pg_temp.listings(pg_temp.lrow(13, 'prh', 'P21', jsonb_build_object('price_usd', 8.99, 'foc_date', pg_temp.day(23), 'on_sale_date', pg_temp.day(49))));
  assert (r->>'updated')::int = 1 and pg_temp.lists('P21') = '13 prh 8.99 23 49', 'off: a listing moves as well: ' || pg_temp.lists('P21');
  assert pg_temp.holds(21) = 'prh P21 5.99 21 47', 'off: the title it leaves keeps its distributor, code, price and dates: ' || pg_temp.holds(21);
  assert pg_temp.holds(13) = 'prh P13 5.99 21 47', 'off: and so does the one it goes to: ' || pg_temp.holds(13);
  assert pg_temp.written() = 'P21', 'off: only the listing is written: ' || pg_temp.written();
  update public.distributor_rule set enabled = true;
end $$;

-- The catalog has the title under Other, or without a code; the shop orders it from a distributor.
do $$
declare
  r jsonb; v_more jsonb; k text;
begin
  v_more := jsonb_build_object('retail_price', 7, 'foc_date', pg_temp.day(50), 'release_date', pg_temp.day(80));
  perform pg_temp.titles(pg_temp.trow(50, 'other', null), pg_temp.trow(51, 'other', null));
  perform pg_temp.listings(pg_temp.lrow(50, 'lunar', 'L50'));
  perform public.apply_order_choices(array[(pg_temp.item(50)).id]);
  assert pg_temp.holds(50) = 'lunar L50 4.99 14 40' and pg_temp.marked('L50'), 'setup: the rule gave 50 the catalog''s Lunar listing: ' || pg_temp.holds(50);
  r := pg_temp.titles(pg_temp.trow(50, 'other', null, v_more || '{"description": "Words"}'));
  assert pg_temp.holds(50) = 'lunar L50 4.99 14 40', 'under Other, no code: the title keeps its listing''s price and dates: ' || pg_temp.holds(50);
  assert (pg_temp.item(50)).description = 'Words', 'under Other: the rest of the row still arrives';
  r := pg_temp.titles(pg_temp.trow(50, 'other', 'O50', v_more || '{"description": "Words"}'));
  assert pg_temp.holds(50) = 'lunar L50 4.99 14 40', 'under Other with a code: the same: ' || pg_temp.holds(50);
  r := pg_temp.titles(pg_temp.trow(50, null, null, v_more || '{"description": "Words"}'));
  assert pg_temp.holds(50) = 'lunar L50 4.99 14 40', 'no distributor or code: the same: ' || pg_temp.holds(50);
  perform pg_temp.age();
  r := pg_temp.titles(pg_temp.trow(50, null, null, v_more || '{"description": "Words"}'));
  assert (r->>'unchanged')::int = 1 and pg_temp.written() is null, 'and the same row again writes nothing: ' || r::text;

  -- A code only the shop knows: no listing row will ever bring its dates.
  update public.items set distributor = 'lunar', sku = 'TYPED51' where catalog_id = 51;
  assert not pg_temp.marked('TYPED51'), 'setup: the typed code is the shop''s';
  r := pg_temp.titles(pg_temp.trow(51, 'other', null, v_more));
  assert pg_temp.holds(51) = 'lunar TYPED51 7.00 50 80', 'under Other, the title on a code the shop typed: the row''s price and dates, as today: ' || pg_temp.holds(51);
end $$;

-- The shop's own titles, matched only by a code the rule moved them off.
do $$
declare
  r jsonb; v_typo bigint; v_moved bigint; v_second bigint; v_back bigint;
begin
  insert into public.items (title, issue_number, status, publisher, distributor, sku, retail_price, foc_date, release_date)
  values ('Shop Book', '1', 'pre_order', 'Image Comics', 'lunar', 'WRONG1', 4.99, public.shop_today() + 14, public.shop_today() + 40) returning id into v_typo;
  update public.items set sku = 'RIGHT1' where id = v_typo;
  r := pg_temp.titles(pg_temp.trow(80, 'lunar', 'WRONG1'));
  assert (r->>'inserted')::int = 1 and (pg_temp.item(80)).id <> v_typo and pg_temp.holds(80) = 'lunar WRONG1 4.99 14 40', 'on: a corrected code is not a match, a new title is added: ' || r::text;
  assert (select title = 'Shop Book' and catalog_id is null and sku = 'RIGHT1' from public.items where id = v_typo), 'on: the shop''s title is untouched';

  -- Moved from Lunar to PRH by the rule, then the catalog lists its Lunar code. A second title that remembers the same pair is left alone.
  insert into public.items (title, issue_number, status, publisher, distributor, sku, retail_price, foc_date, release_date)
  values ('Shop Moved', '1', 'pre_order', 'Image Comics', 'lunar', 'L81', 4.99, public.shop_today() + 14, public.shop_today() + 40) returning id into v_moved;
  insert into public.item_listings (item_id, distributor, stock_code, price_usd, foc_date, on_sale_date)
  values (v_moved, 'prh', 'P81', 5.99, public.shop_today() + 21, public.shop_today() + 47);
  assert public.apply_order_choices(array[v_moved]) = 1, 'setup: the rule moves the shop''s title';
  insert into public.items (title, issue_number, status, distributor, sku, home_distributor, home_sku)
  values ('Shop Moved Too', '1', 'pre_order', 'prh', 'P81B', 'lunar', 'L81') returning id into v_second;
  r := pg_temp.titles(pg_temp.trow(81, 'lunar', 'L81'));
  assert (r->>'updated')::int = 1 and (pg_temp.item(81)).id = v_moved, 'a title the rule moved is matched by the code it remembers, the lowest id first: ' || r::text;
  assert pg_temp.holds(81) = 'prh P81 5.99 21 47', 'and stays with the distributor it is ordered from: ' || pg_temp.holds(81);
  assert (select catalog_id is null and title = 'Shop Moved Too' from public.items where id = v_second), 'and the other is untouched';

  -- Back with the distributor it remembers, and its code corrected since: the remembered code is the mistake.
  insert into public.items (title, issue_number, status, distributor, sku, home_distributor, home_sku)
  values ('Shop Back', '1', 'pre_order', 'lunar', 'RIGHT82', 'lunar', 'WRONG82') returning id into v_back;
  r := pg_temp.titles(pg_temp.trow(82, 'lunar', 'WRONG82'));
  assert (r->>'inserted')::int = 1 and (select title from public.items where id = v_back) = 'Shop Back', 'a title back with its own distributor is not matched by a code corrected since: ' || r::text;
end $$;

-- Back from Canceled, on exactly the row's code: the title's own release date unless the row brings a new one.
do $$
declare
  row_83 jsonb := pg_temp.trow(83, 'lunar', 'L83');
begin
  perform pg_temp.titles(row_83);
  perform pg_temp.listings(pg_temp.lrow(83, 'lunar', 'L83'));
  update public.items set release_date = public.shop_today() - 60 where catalog_id = 83;
  perform pg_temp.titles(row_83 || '{"status": "canceled"}');
  perform pg_temp.titles(row_83);
  assert (pg_temp.item(83)).status = 'available' and (pg_temp.item(83)).arrived_on = public.shop_today() - 60, 'back from Canceled: the status agrees with the hand-typed release date: ' || (pg_temp.item(83)).status;
  update public.items set release_date = public.shop_today() + 40, status = 'pre_order', arrived_on = null where catalog_id = 83;
  perform pg_temp.titles(row_83 || '{"status": "canceled"}');
  row_83 := row_83 || jsonb_build_object('release_date', pg_temp.day(-50));
  perform pg_temp.titles(row_83);
  assert (pg_temp.item(83)).status = 'available' and (pg_temp.item(83)).arrived_on = public.shop_today() - 50, 'back from Canceled with a new release date: the status is the row''s: ' || (pg_temp.item(83)).status;
  perform pg_temp.listings(pg_temp.lrow(83, 'lunar', 'L83', jsonb_build_object('on_sale_date', pg_temp.day(-50))));
  assert (pg_temp.item(83)).release_date = public.shop_today() - 50, 'and its listing then brings the date';
end $$;

-- Back from Canceled with no release date on the row: the title keeps its own, and so does its status.
do $$
declare
  row_86 jsonb := pg_temp.trow(86, 'lunar', 'L86');
begin
  perform pg_temp.titles(row_86);
  perform pg_temp.listings(pg_temp.lrow(86, 'lunar', 'L86'));
  update public.items set release_date = public.shop_today() - 60 where catalog_id = 86;
  perform pg_temp.titles(row_86 || '{"status": "canceled"}');
  perform pg_temp.titles(row_86 || '{"release_date": null}');
  assert (pg_temp.item(86)).release_date = public.shop_today() - 60, 'a row without a date: the title keeps its own date';
  assert (pg_temp.item(86)).status = 'available', 'back from Canceled with no date on the row: still released, not pre-order: ' || (pg_temp.item(86)).status;
end $$;

-- Under Other with a code, and with a code but no distributor, when the row names a real distributor.
do $$
declare
  r jsonb;
begin
  perform pg_temp.titles(pg_temp.trow(84, 'other', 'O84'), pg_temp.trow(85, null, null));
  update public.items set sku = 'X85' where catalog_id = 85;
  r := pg_temp.titles(pg_temp.trow(84, 'lunar', 'L84', jsonb_build_object('retail_price', 7, 'foc_date', pg_temp.day(50), 'release_date', pg_temp.day(80))),
                      pg_temp.trow(85, 'lunar', 'L85', jsonb_build_object('retail_price', 7, 'foc_date', pg_temp.day(50), 'release_date', pg_temp.day(80))));
  assert pg_temp.holds(84) = 'other O84 7.00 50 80', 'under Other with a code: it keeps the code and takes the row''s price and dates: ' || pg_temp.holds(84);
  assert pg_temp.lists('L84') = '84 lunar 7 50 80' and (pg_temp.item(84)).home_distributor = 'lunar', 'under Other with a code: the row''s listing is there for the rule: ' || pg_temp.lists('L84');
  assert pg_temp.holds(85) = 'lunar L85 7.00 50 80', 'a code but no distributor: it takes the row''s pair, price and dates: ' || pg_temp.holds(85);
end $$;

-- A title already out takes the new distributor and code only, and the new listing keeps its own price and dates.
do $$
declare
  v_id bigint;
begin
  perform pg_temp.titles(pg_temp.trow(30, 'lunar', 'L30', jsonb_build_object('foc_date', pg_temp.day(-60), 'release_date', pg_temp.day(-30))));
  perform pg_temp.listings(pg_temp.lrow(30, 'prh', 'P30', jsonb_build_object('foc_date', pg_temp.day(-50), 'on_sale_date', pg_temp.day(-20))));
  v_id := (pg_temp.item(30)).id;
  assert (pg_temp.item(30)).status = 'available', 'setup: 30 is out';
  assert public.apply_order_choices(array[v_id]) = 1 and pg_temp.holds(30) = 'prh P30 4.99 -60 -30', 'already out: distributor and code only: ' || pg_temp.holds(30);
  assert pg_temp.lists('P30') = '30 prh 5.99 -50 -20', 'already out: the new listing keeps its own price, cutoff and release date: ' || pg_temp.lists('P30');
  perform pg_temp.age();
  perform pg_temp.listings(pg_temp.lrow(30, 'prh', 'P30', jsonb_build_object('foc_date', pg_temp.day(-50), 'on_sale_date', pg_temp.day(-20))));
  assert pg_temp.written() is null, 'already out: the same listing row writes nothing: ' || pg_temp.written();
end $$;

-- A listing that loses its price or dates: the title keeps its price and release date, as apply_order_choices does, and
-- loses its cutoff.
do $$
declare
  r jsonb;
begin
  perform pg_temp.titles(pg_temp.trow(40, 'lunar', 'L40'));
  perform pg_temp.age();
  r := pg_temp.listings(pg_temp.lrow(40, 'lunar', 'L40', '{"price_usd": null}'));
  assert pg_temp.lists('L40') = '40 lunar 14 40' and pg_temp.holds(40) = 'lunar L40 4.99 14 40', 'a price gone from the listing: the title keeps its price: ' || pg_temp.holds(40);
  assert pg_temp.written() = 'L40', 'a price gone from the listing: the title is not written: ' || pg_temp.written();
  perform pg_temp.age();
  r := pg_temp.listings(pg_temp.lrow(40, 'lunar', 'L40', '{"price_usd": null, "on_sale_date": null}'));
  assert pg_temp.lists('L40') = '40 lunar 14 -' and pg_temp.holds(40) = 'lunar L40 4.99 14 40', 'a release date gone from the listing: the title keeps its release date: ' || pg_temp.holds(40);
  assert pg_temp.written() = 'L40', 'a release date gone from the listing: the title is not written: ' || pg_temp.written();
  r := pg_temp.listings(pg_temp.lrow(40, 'lunar', 'L40', '{"price_usd": null, "on_sale_date": null, "foc_date": null}'));
  assert pg_temp.lists('L40') = '40 lunar - -' and pg_temp.holds(40) = 'lunar L40 4.99 - 40', 'a cutoff gone from the listing: the title has none either: ' || pg_temp.holds(40);
end $$;

-- The switch off in a shop that never used it: a title can be with one distributor and remember another there too, when a
-- hand-made title holds the code the catalog took it over with. It goes on following the catalog, on order or not.
do $$
declare
  r jsonb; v_hand bigint;
begin
  update public.distributor_rule set enabled = false, changed_at = null;
  perform pg_temp.titles(pg_temp.trow(90, 'prh', 'P90'));
  perform pg_temp.listings(pg_temp.lrow(90, 'prh', 'P90'));
  insert into public.items (title, issue_number, status, distributor, sku) values ('Hand Made', '1', 'pre_order', 'lunar', 'L90') returning id into v_hand;
  insert into public.reservations (order_id, item_id, quantity, status) select o.id, (pg_temp.item(90)).id, 1, 'ordered' from public.reservation_orders o;
  r := pg_temp.titles(pg_temp.trow(90, 'lunar', 'L90'));
  assert pg_temp.holds(90) = 'prh P90 4.99 14 40' and (pg_temp.item(90)).home_distributor = 'lunar', 'never used: its code is taken, the catalog''s price and dates arrive: ' || pg_temp.holds(90);
  assert public._title_locked((pg_temp.item(90)).id), 'setup: 90 is on order';
  perform pg_temp.titles(pg_temp.trow(90, 'lunar', 'L90', jsonb_build_object('foc_date', pg_temp.day(16), 'release_date', pg_temp.day(44), 'retail_price', 6.5)));
  assert pg_temp.holds(90) = 'prh P90 6.50 16 44', 'never used: and the next ones: ' || pg_temp.holds(90);
  perform pg_temp.listings(pg_temp.lrow(90, 'prh', 'P90', jsonb_build_object('foc_date', pg_temp.day(25))));
  assert pg_temp.holds(90) = 'prh P90 6.50 16 44', 'never used: a listing never writes the title: ' || pg_temp.holds(90);
  update public.items set sku = 'L90-TYPED' where id = v_hand;
  perform pg_temp.titles(pg_temp.trow(90, 'lunar', 'L90', '{"description": "Words"}'));
  assert pg_temp.holds(90) = 'lunar L90 4.99 14 40', 'never used: the code is free, so the title follows the takeover: ' || pg_temp.holds(90);
end $$;

-- The switch off again after use: a title the rule moved stays with the distributor it is on order from, and takes that
-- listing's price and dates, until its order is finished.
do $$
declare
  r jsonb; row_91 jsonb := pg_temp.trow(91, 'lunar', 'L91', '{"description": "New words"}');
begin
  perform pg_temp.titles(pg_temp.trow(91, 'lunar', 'L91'), pg_temp.trow(92, 'lunar', 'L92'), pg_temp.trow(93, 'lunar', 'L93'));
  perform pg_temp.listings(pg_temp.lrow(91, 'lunar', 'L91'), pg_temp.lrow(91, 'prh', 'P91'), pg_temp.lrow(92, 'lunar', 'L92'), pg_temp.lrow(92, 'prh', 'P92'),
                           pg_temp.lrow(93, 'lunar', 'L93'));
  perform public.set_order_rule(true);
  insert into public.reservations (order_id, item_id, quantity, status)
  select o.id, i.id, 1, 'ordered' from public.reservation_orders o, public.items i where i.catalog_id in (91, 92, 93);
  perform public.set_order_rule(false);
  assert pg_temp.holds(91) = 'prh P91 5.99 21 47' and (pg_temp.item(91)).home_distributor = 'lunar', 'setup: 91 is on order with PRH: ' || pg_temp.holds(91);

  r := pg_temp.titles(row_91);
  assert (r->>'updated')::int = 1 and (pg_temp.item(91)).description = 'New words', 'off, on order: the new description arrives: ' || r::text;
  assert pg_temp.holds(91) = 'prh P91 5.99 21 47', 'off, on order: the distributor, code, price and dates stay: ' || pg_temp.holds(91);
  perform pg_temp.age();
  r := pg_temp.titles(row_91);
  assert (r->>'unchanged')::int = 1 and pg_temp.written() is null, 'off, on order: the same row again writes nothing: ' || r::text;
  perform pg_temp.listings(pg_temp.lrow(91, 'prh', 'P91', jsonb_build_object('foc_date', pg_temp.day(23), 'on_sale_date', pg_temp.day(50), 'price_usd', 6.99)));
  assert pg_temp.holds(91) = 'prh P91 6.99 23 50', 'off, on order: its own listing brings price and dates: ' || pg_temp.holds(91);
  perform pg_temp.listings(pg_temp.lrow(91, 'lunar', 'L91', jsonb_build_object('foc_date', pg_temp.day(12))));
  assert pg_temp.holds(91) = 'prh P91 6.99 23 50', 'off, on order: the other distributor''s listing doesn''t: ' || pg_temp.holds(91);
  -- 93 is on order too, but the rule never moved it: as in any shop.
  perform pg_temp.listings(pg_temp.lrow(93, 'lunar', 'L93', jsonb_build_object('foc_date', pg_temp.day(12))));
  assert pg_temp.holds(93) = 'lunar L93 4.99 14 40', 'off, on order at home: a listing never writes the title: ' || pg_temp.holds(93);
  perform pg_temp.titles(pg_temp.trow(93, 'prh', 'P93'));
  assert pg_temp.holds(93) = 'prh P93 5.99 21 47', 'off, on order at home: it follows the catalog: ' || pg_temp.holds(93);

  -- The catalog itself goes over to PRH: the title is home, and the row brings the dates, as for any title.
  perform pg_temp.titles(pg_temp.trow(92, 'prh', 'P92', jsonb_build_object('release_date', pg_temp.day(52))));
  assert pg_temp.holds(92) = 'prh P92 5.99 21 52' and (pg_temp.item(92)).home_distributor = 'prh', 'off, on order: the catalog now has the title''s own distributor: ' || pg_temp.holds(92);

  -- Its order is finished: the next catalog change takes it home.
  update public.reservations set status = 'picked_up' where item_id = (pg_temp.item(91)).id;
  assert not public._title_locked((pg_temp.item(91)).id), 'setup: nothing of 91 is on order any more';
  perform pg_temp.titles(row_91 || '{"description": "Newer words"}');
  assert pg_temp.holds(91) = 'lunar L91 4.99 14 40', 'off, order finished: it goes home: ' || pg_temp.holds(91);
end $$;

-- Starting the copy over reads the three lists from the start, and only those.
do $$
declare
  c jsonb;
begin
  update public.catalog_sync_state set cursor_at = now(), list_cursors = '{"listings": {"id": 5}, "distributors": {"id": "prh"}, "publisher_defaults": {"id": 4}, "series": {"id": "a"}}' where id = 1;
  update public.catalog_sync_state set cursor_at = null where id = 1;
  select list_cursors into c from public.catalog_sync_state where id = 1;
  assert not c ? 'listings', 'starting over drops the listings cursor';
  assert not c ? 'distributors', 'starting over drops the distributors cursor';
  assert not c ? 'publisher_defaults', 'starting over drops the publisher defaults cursor';
  assert c = '{"series": {"id": "a"}}', 'starting over keeps the others: ' || c;
end $$;

rollback;
\echo 'catalog_apply_rule tests passed'
