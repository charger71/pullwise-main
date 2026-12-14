-- Distributor rule, step 2a, task 2 (20270505000000_order_choices.sql): which distributor each title is ordered from,
-- writing that onto titles, the titles that must not move, and the switch on, off and previewed.
-- Run with tools/test-db.sh. One transaction, rolled back. A failed check raises an exception.
\set ON_ERROR_STOP on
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

-- Publisher keys.
do $$
begin
  assert public.publisher_key('DC Comics') = 'dc', 'DC Comics is dc';
  assert public.publisher_key('DC Black Label') = 'dc', 'DC Black Label is dc';
  assert public.publisher_key('Titan Books') = 'titan', 'Titan Books is titan';
  assert public.publisher_key('BOOM! Studios') = 'boom', 'BOOM! Studios is boom';
  assert public.publisher_key('Image Comics') = 'image', 'Image Comics is image';
  assert public.publisher_key(null) is null, 'no publisher, no key';
end $$;

-- No catalog titles: the switch refuses (as it must in the catalog itself).
select pg_temp.title('Loner', 'Image', 'comics', 'lunar', 'L-LONER', false);
do $$
begin
  begin
    perform public.set_order_rule(true);
    assert false, 'the switch must refuse a database with no catalog titles';
  exception when sqlstate 'P0001' then
    assert sqlerrm = 'This database has no catalog titles.', 'message: ' || sqlerrm;
  end;
  assert not (select enabled from public.distributor_rule), 'a refused switch stays off';
end $$;

select pg_temp.title('DC Comic', 'DC Comics', 'comics', 'lunar', 'L-DCC');
select pg_temp.listing('DC Comic', 'prh', 'P-DCC');
select pg_temp.title('DC Trade', 'DC Black Label', 'trades', 'lunar', 'L-DCT');
select pg_temp.listing('DC Trade', 'prh', 'P-DCT');
select pg_temp.title('Titan Trade', 'Titan Books', 'trades', 'prh', 'P-TT');
select pg_temp.listing('Titan Trade', 'lunar', 'L-TT');
select pg_temp.title('Image Comic', 'Image Comics', 'comics', 'lunar', 'L-IC');
select pg_temp.listing('Image Comic', 'prh', 'P-IC');
select pg_temp.title('Image Trade', 'Image Comics', 'trades', 'prh', 'P-IT');
select pg_temp.listing('Image Trade', 'lunar', 'L-IT');
select pg_temp.title('Lunar Only', 'Image Comics', 'comics', 'lunar', 'L-ONLY');
select pg_temp.title('Other Only', 'Image Comics', 'comics', 'other', 'O-ONLY');

-- The rule: defaults, the shop's choices, withdrawn listings, distributors turned off.
do $$
begin
  assert pg_temp.choice('DC Comic') = 'lunar L-DCC order', 'DC comics default to Lunar: ' || pg_temp.choice('DC Comic');
  assert pg_temp.choice('DC Trade') = 'lunar L-DCT order', 'DC trades default to Lunar: ' || pg_temp.choice('DC Trade');
  assert pg_temp.choice('Titan Trade') = 'lunar L-TT order', 'Titan defaults to Lunar: ' || pg_temp.choice('Titan Trade');
  assert pg_temp.choice('Image Comic') = 'prh P-IC order', 'Image follows the rank, PRH first: ' || pg_temp.choice('Image Comic');
  assert pg_temp.choice('Lunar Only') = 'lunar L-ONLY order', 'one listing: that one: ' || pg_temp.choice('Lunar Only');
  assert pg_temp.choice('Other Only') is null, 'only an Other listing: no row';
  assert (select count(*) from public.order_choices()) = 7, 'null means every title with a listing that is not Other';

  insert into public.shop_publisher_choices values ('dc', 'trades', 'prh');
  assert pg_temp.choice('DC Trade') = 'prh P-DCT order', 'the shop''s choice wins for trades: ' || pg_temp.choice('DC Trade');
  assert pg_temp.choice('DC Comic') = 'lunar L-DCC order', 'and leaves comics alone: ' || pg_temp.choice('DC Comic');
  update public.shop_publisher_choices set distributor = null;
  assert pg_temp.choice('DC Trade') = 'prh P-DCT order', 'the shop''s "no choice" follows the rank, not the default: ' || pg_temp.choice('DC Trade');
  delete from public.shop_publisher_choices;

  insert into public.shop_publisher_choices values ('image', 'issues', 'lunar');
  assert pg_temp.choice('Image Trade') = 'lunar L-IT order', 'no trades row: the issues choice decides trades too: ' || pg_temp.choice('Image Trade');
  delete from public.shop_publisher_choices;

  update public.item_listings set withdrawn_on = public.shop_today() where stock_code = 'L-DCC';
  assert pg_temp.choice('DC Comic') = 'prh P-DCC order', 'a withdrawn listing is not chosen: ' || pg_temp.choice('DC Comic');
  update public.item_listings set withdrawn_on = public.shop_today() where stock_code = 'P-DCC';
  assert pg_temp.choice('DC Comic') = '- - ask', 'withdrawn by both: nobody, ask in store: ' || pg_temp.choice('DC Comic');
  update public.item_listings set withdrawn_on = null where stock_code in ('L-DCC', 'P-DCC');

  insert into public.shop_distributors (distributor, mode) values ('lunar', 'hide');
  assert pg_temp.choice('Lunar Only') = '- - hide', 'Lunar hidden hides a Lunar-only title: ' || pg_temp.choice('Lunar Only');
  insert into public.shop_distributors (distributor, mode) values ('prh', 'ask_in_store');
  assert pg_temp.choice('DC Comic') = '- - ask', 'hidden by one, ask for the other: ask: ' || pg_temp.choice('DC Comic');
  delete from public.shop_distributors;
end $$;

-- Switch off: applying does nothing.
select pg_temp.age();
do $$
begin
  assert public.apply_order_choices() = 0, 'the switch is off: nothing moves';
  assert pg_temp.written() is null, 'the switch is off: nothing is written: ' || pg_temp.written();
end $$;

-- More titles for the switch.
select pg_temp.title('Typed', 'DC Comics', 'comics', 'lunar', 'L-TYPED');
select pg_temp.listing('Typed', 'prh', 'P-TYPED');
update public.items set foc_date = public.shop_today() + 10 where title = 'Typed';
update public.item_listings set foc_date = public.shop_today() + 14 where stock_code = 'L-TYPED'; -- the mirror wrote the typed date there
select pg_temp.title('No Cutoff', 'Image Comics', 'comics', 'lunar', 'L-NC');
select pg_temp.listing('No Cutoff', 'prh', 'P-NC');
update public.item_listings set foc_date = null where stock_code = 'P-NC';
select pg_temp.title('Sparse', 'Image Comics', 'comics', 'lunar', 'L-SP');
select pg_temp.listing('Sparse', 'prh', 'P-SP');
update public.item_listings set price_usd = null, on_sale_date = null where stock_code = 'P-SP';
select pg_temp.title('Sent', 'Image Comics', 'comics', 'lunar', 'L-SENT');
select pg_temp.listing('Sent', 'prh', 'P-SENT');
select pg_temp.title('Reserved', 'Image Comics', 'comics', 'lunar', 'L-RES');
select pg_temp.listing('Reserved', 'prh', 'P-RES');
select pg_temp.title('Taken', 'Image Comics', 'comics', 'lunar', 'L-TAKEN');
select pg_temp.listing('Taken', 'prh', 'P-TAKEN');
select pg_temp.title('Holder', 'Image Comics', 'comics', 'prh', 'P-TAKEN'); -- the listing stays with Taken
select pg_temp.title('Own Code', 'DC Comics', 'comics', 'lunar', 'L-OC');
select pg_temp.listing('Own Code', 'prh', 'P-OC');
update public.items set sku = 'L-OC-TYPED' where title = 'Own Code';
select pg_temp.title('Other Home', 'DC Comics', 'comics', 'other', 'O-HOME');
select pg_temp.listing('Other Home', 'lunar', 'L-OH');
select pg_temp.title('Shop Title', 'Image Comics', 'comics', 'lunar', 'L-SHOP', false);
select pg_temp.listing('Shop Title', 'prh', 'P-SHOP');
select pg_temp.title('Shop Locked', 'Image Comics', 'comics', 'lunar', 'L-SLOCK', false);
select pg_temp.listing('Shop Locked', 'prh', 'P-SLOCK');
select pg_temp.title('Shop Held', 'Image Comics', 'comics', 'lunar', 'L-SHELD', false);
select pg_temp.listing('Shop Held', 'prh', 'P-SHELD');
select pg_temp.title('Canceled Sent', 'Image Comics', 'comics', 'lunar', 'L-CSENT');
select pg_temp.listing('Canceled Sent', 'prh', 'P-CSENT');
select pg_temp.title('Canceled Reserved', 'Image Comics', 'comics', 'lunar', 'L-CRES');
select pg_temp.listing('Canceled Reserved', 'prh', 'P-CRES');

insert into public.order_submissions (foc_date, distributor, location_id)
values (public.shop_today() + 14, 'lunar', public.default_location_id());
insert into public.order_submission_lines (submission_id, item_id, quantity)
select s.id, i.id, 3 from (select max(id) as id from public.order_submissions) s, public.items i where i.title in ('Sent', 'Canceled Sent');
insert into public.reservation_orders (name, phone, email) values ('Ann', '555-0001', 'ann@example.com'), ('Bo', '555-0002', 'bo@example.com');
insert into public.reservations (order_id, item_id, quantity, status)
select o.id, i.id, 1, 'ordered' from public.reservation_orders o, public.items i where o.name = 'Ann' and i.title in ('Reserved', 'Canceled Reserved');
update public.items set status = 'canceled' where title in ('Canceled Sent', 'Canceled Reserved');

-- What locks a title.
do $$
declare
  v_item bigint := (pg_temp.item('Loner')).id;
  v_loc2 bigint;
  v_sub  bigint;
begin
  assert public._title_locked((pg_temp.item('Sent')).id), 'sent copies lock a title';
  assert public._title_locked((pg_temp.item('Reserved')).id), 'an ordered reservation locks a title';
  assert not public._title_locked(v_item), 'nothing on order: not locked';
  assert public._title_locked(null) = false, 'no title: not locked';

  insert into public.stock_reorders (item_id, quantity, status) values (v_item, 1, 'open');
  assert not public._title_locked(v_item), 'an open shelf re-order does not lock';
  update public.stock_reorders set status = 'ordered' where item_id = v_item;
  assert public._title_locked(v_item), 'a shelf re-order on order locks';
  delete from public.stock_reorders where item_id = v_item;

  insert into public.shop_order_lines (item_id, quantity, status) values (v_item, 2, 'open');
  assert not public._title_locked(v_item), 'open store copies do not lock';
  update public.shop_order_lines set status = 'ordered' where item_id = v_item;
  assert public._title_locked(v_item), 'ordered store copies lock';
  update public.shop_order_lines set quantity = 0 where item_id = v_item;
  assert not public._title_locked(v_item), 'no store copies on an ordered row: not locked';
  delete from public.shop_order_lines where item_id = v_item;
  begin
    insert into public.stock_reorders (item_id, quantity, status) values (v_item, 0, 'ordered');
    assert false, 'a shelf re-order can never be 0 copies, so the lock needs no test for it';
  exception when check_violation then null;
  end;

  insert into public.reservations (order_id, item_id, quantity, status)
  select id, v_item, 1, 'open' from public.reservation_orders where name = 'Bo';
  assert not public._title_locked(v_item), 'an open reservation does not lock';
  update public.reservations set status = 'reordered' where item_id = v_item;
  assert public._title_locked(v_item), 'a reordered reservation locks';
  delete from public.reservations where item_id = v_item;

  -- Canceled titles keep their lock: changing the title back puts its lines on order again.
  assert (select status from public.reservations where item_id = (pg_temp.item('Canceled Reserved')).id) = 'title_canceled', 'setup: the line is canceled';
  assert public._title_locked((pg_temp.item('Canceled Reserved')).id), 'a canceled title whose line was ordered stays locked';
  update public.reservations set status_before_cancel = 'reordered' where item_id = (pg_temp.item('Canceled Reserved')).id;
  assert public._title_locked((pg_temp.item('Canceled Reserved')).id), 'and one whose line was reordered';
  update public.reservations set status_before_cancel = 'open' where item_id = (pg_temp.item('Canceled Reserved')).id;
  assert not public._title_locked((pg_temp.item('Canceled Reserved')).id), 'but not one whose line was still open';
  update public.reservations set status_before_cancel = 'ordered' where item_id = (pg_temp.item('Canceled Reserved')).id;
  assert public._title_locked((pg_temp.item('Canceled Sent')).id), 'a canceled title with copies sent stays locked';

  -- Sent numbers: the latest at each location counts.
  insert into public.locations (name) values ('Second') returning id into v_loc2;
  insert into public.order_submissions (distributor, location_id, submitted_at) values ('lunar', public.default_location_id(), now() - interval '3 days') returning id into v_sub;
  insert into public.order_submission_lines (submission_id, item_id, quantity) values (v_sub, v_item, 4);
  insert into public.order_submissions (distributor, location_id, submitted_at) values ('lunar', public.default_location_id(), now() - interval '2 days') returning id into v_sub;
  insert into public.order_submission_lines (submission_id, item_id, quantity) values (v_sub, v_item, 0);
  assert not public._title_locked(v_item), 'the latest number sent is 0: not locked';
  insert into public.order_submissions (distributor, location_id, submitted_at) values ('lunar', v_loc2, now() - interval '4 days') returning id into v_sub;
  insert into public.order_submission_lines (submission_id, item_id, quantity) values (v_sub, v_item, 1);
  assert public._title_locked(v_item), 'another location still has copies sent: locked';
  update public.items set status = 'available' where id = v_item;
  assert not public._title_locked(v_item), 'sent copies stop locking once the title is out';
end $$;

-- The preview, then the switch on.
create temp table before as select id, title, distributor, sku from public.items;
create temp table preview as select * from public.order_rule_preview();
select pg_temp.age();
do $$
declare
  n int;
begin
  assert pg_temp.written() is null, 'a preview writes nothing';
  n := public.set_order_rule(true);
  assert (select enabled and changed_at is not null from public.distributor_rule), 'the switch is on';
  assert n = (select count(*) from public.items i join before b using (id) where (i.distributor, i.sku) is distinct from (b.distributor, b.sku)),
    format('the count is the titles moved, got %s', n);

  assert pg_temp.holds('Image Comic') = 'prh P-IC 5.99 21 47', 'PRH''s code, price, cutoff and release date: ' || pg_temp.holds('Image Comic');
  assert (pg_temp.item('Image Comic')).price = 5.99, 'the shop charges the new price';
  assert (pg_temp.item('Image Comic')).home_distributor = 'lunar' and (pg_temp.item('Image Comic')).home_sku = 'L-IC', 'home is still Lunar';

  -- same choice writes nothing
  assert pg_temp.holds('Typed') = 'lunar L-TYPED 4.99 10 40', 'same choice writes nothing: the typed cutoff stays: ' || pg_temp.holds('Typed');
  assert (pg_temp.item('Typed')).updated_at = '2020-01-01 00:00:00+00', 'same choice writes nothing: updated_at stays';

  assert pg_temp.holds('No Cutoff') = 'prh P-NC 5.99 - 47', 'a listing without a cutoff gives none: ' || pg_temp.holds('No Cutoff');
  assert (pg_temp.item('No Cutoff')).status = 'pre_order', 'and the title stays open for pre-order';
  assert pg_temp.holds('Sparse') = 'prh P-SP 4.99 21 40', 'no price or release date on the listing: the title keeps its own: ' || pg_temp.holds('Sparse');

  assert pg_temp.holds('Sent') = 'lunar L-SENT 4.99 14 40', 'a sent title does not move: ' || pg_temp.holds('Sent');
  assert pg_temp.holds('Reserved') = 'lunar L-RES 4.99 14 40', 'a title with an ordered reservation does not move: ' || pg_temp.holds('Reserved');
  assert pg_temp.holds('Taken') = 'lunar L-TAKEN 4.99 14 40', 'a pair another title holds is skipped: ' || pg_temp.holds('Taken');
  assert pg_temp.holds('Own Code') = 'lunar L-OC-TYPED 4.99 14 40', 'on: a title with its home distributor keeps its typed code: ' || pg_temp.holds('Own Code');
  assert pg_temp.holds('Other Home') = 'lunar L-OH 4.99 14 40' and (pg_temp.item('Other Home')).home_distributor = 'other',
    'a title under Other goes to its Lunar listing and remembers Other: ' || pg_temp.holds('Other Home');
  assert pg_temp.holds('Shop Title') = 'prh P-SHOP 5.99 21 47', 'the shop''s own title moves too: ' || pg_temp.holds('Shop Title');
  assert (pg_temp.item('Shop Title')).home_distributor = 'lunar' and (pg_temp.item('Shop Title')).home_sku = 'L-SHOP', 'and remembers its pair first';
  assert not exists (select 1 from public.items where order_state <> 'order'), 'everything is orderable';

  -- The preview said the same.
  assert not exists (
    (select p.title, p.from_distributor, p.from_code, p.to_distributor, p.to_code from preview p where not p.locked)
    except
    (select b.title || ' #1', b.distributor, b.sku, i.distributor, i.sku from before b join public.items i using (id))),
    'every title in the preview moved as it said';
  assert (select count(*) from preview where not locked) = n, 'the preview lists every title that moved';
  assert (select string_agg(title, ', ' order by title) from preview where locked) = 'Canceled Reserved #1, Canceled Sent #1, Reserved #1, Sent #1', 'and marks the locked ones';

  perform pg_temp.age();
  assert public.apply_order_choices() = 0, 'a second run moves nothing';
  assert pg_temp.written() is null, 'and writes nothing: ' || pg_temp.written();
  assert pg_temp.holds('Typed') = 'lunar L-TYPED 4.99 10 40', 'same choice writes nothing on later runs: ' || pg_temp.holds('Typed');
end $$;

-- Canceled while on order with Lunar, the switch on meanwhile, then changed back: still Lunar's.
do $$
begin
  assert pg_temp.holds('Canceled Sent') = 'lunar L-CSENT 4.99 14 40', 'canceled after it was sent: it does not move: ' || pg_temp.holds('Canceled Sent');
  assert pg_temp.holds('Canceled Reserved') = 'lunar L-CRES 4.99 14 40', 'canceled with an ordered line: it does not move: ' || pg_temp.holds('Canceled Reserved');
  update public.items set status = 'pre_order' where title in ('Canceled Sent', 'Canceled Reserved');
  assert (select status from public.reservations where item_id = (pg_temp.item('Canceled Reserved')).id) = 'ordered', 'setup: the line is on order again';
  assert public.apply_order_choices() = 0, 'changed back: neither moves';
  assert pg_temp.holds('Canceled Sent') = 'lunar L-CSENT 4.99 14 40', 'changed back: the sent title is still with Lunar: ' || pg_temp.holds('Canceled Sent');
  assert pg_temp.holds('Canceled Reserved') = 'lunar L-CRES 4.99 14 40', 'changed back: the ordered one too: ' || pg_temp.holds('Canceled Reserved');
end $$;

-- Once the sent title is out and its copies are in, it takes the new distributor and code only.
insert into public.reservations (order_id, item_id, quantity, status)
select o.id, (pg_temp.item('Sent')).id, 1, 'ordered' from public.reservation_orders o where o.name = 'Bo';
update public.items set status = 'available' where title = 'Sent';
do $$
declare
  v_id bigint := (pg_temp.item('Sent')).id;
begin
  assert public.apply_order_choices(array[v_id]) = 0, 'out, but a copy is still on order: it stays';
  update public.reservations set status = 'arrived' where item_id = v_id;
  assert public.apply_order_choices(array[v_id]) = 1, 'its copies are in: it moves';
  assert pg_temp.holds('Sent') = 'prh P-SENT 4.99 14 40', 'an arrived title keeps its dates and price: ' || pg_temp.holds('Sent');
end $$;

-- Order states, and only the titles asked for.
do $$
begin
  insert into public.shop_distributors (distributor, mode) values ('lunar', 'ask_in_store');
  assert public.apply_order_choices(array[(pg_temp.item('Lunar Only')).id, (pg_temp.item('Reserved')).id]) = 0, 'neither can move';
  assert (pg_temp.item('Reserved')).order_state = 'ask', 'a locked title whose distributor is turned off: ask';
  assert pg_temp.holds('Reserved') = 'lunar L-RES 4.99 14 40', 'and it stays where it is: ' || pg_temp.holds('Reserved');
  assert (pg_temp.item('Lunar Only')).order_state = 'ask', 'nobody to order it from: ask';
  assert pg_temp.holds('Lunar Only') = 'lunar L-ONLY 4.99 14 40', 'no distributor leaves the title as it is: ' || pg_temp.holds('Lunar Only');
  assert pg_temp.holds('DC Comic') = 'lunar L-DCC 4.99 14 40', 'titles not asked for are left alone: ' || pg_temp.holds('DC Comic');

  -- Both distributors off: an unlocked title follows all its listings, a locked one only the distributor it is with.
  update public.shop_distributors set mode = 'hide' where distributor = 'lunar';
  insert into public.shop_distributors (distributor, mode) values ('prh', 'ask_in_store');
  perform public.apply_order_choices(array[(pg_temp.item('DC Comic')).id, (pg_temp.item('Reserved')).id]);
  assert (pg_temp.item('DC Comic')).order_state = 'ask', 'unlocked: ask, because PRH says ask';
  assert (pg_temp.item('Reserved')).order_state = 'hide', 'locked: hide, as its own distributor says';

  -- No listing from a distributor left: always orderable again.
  delete from public.item_listings where stock_code = 'L-ONLY';
  perform public.apply_order_choices(array[(pg_temp.item('Lunar Only')).id]);
  assert (pg_temp.item('Lunar Only')).order_state = 'order', 'a title the rule has no answer for stays orderable';

  delete from public.shop_distributors;
  perform public.apply_order_choices();
  assert not exists (select 1 from public.items where order_state <> 'order'), 'both back: everything is orderable';
end $$;

-- A title whose choice another title holds stays, and its state follows the distributor it stays with.
do $$
declare
  v_id bigint := (pg_temp.item('Taken')).id;
begin
  assert pg_temp.choice('Taken') = 'prh P-TAKEN order', 'setup: the choice is the pair Holder has: ' || pg_temp.choice('Taken');
  insert into public.shop_distributors (distributor, mode) values ('lunar', 'ask_in_store');
  assert public.apply_order_choices(array[v_id]) = 0, 'held: nothing moves';
  assert pg_temp.holds('Taken') = 'lunar L-TAKEN 4.99 14 40', 'held: the title keeps its distributor and code: ' || pg_temp.holds('Taken');
  assert (pg_temp.item('Taken')).order_state = 'ask', 'held, its own distributor on ask in store: ask, got ' || (pg_temp.item('Taken')).order_state;
  perform pg_temp.age();
  assert public.apply_order_choices(array[v_id]) = 0, 'held: a second run moves nothing';
  assert pg_temp.written() is null and (pg_temp.item('Taken')).order_state = 'ask', 'held: a second run writes nothing: ' || pg_temp.written();
  update public.shop_distributors set mode = 'hide' where distributor = 'lunar';
  perform public.apply_order_choices(array[v_id]);
  assert (pg_temp.item('Taken')).order_state = 'hide', 'held, its own distributor hidden: hide, got ' || (pg_temp.item('Taken')).order_state;
  delete from public.shop_distributors;
  perform public.apply_order_choices(array[v_id]);
  assert (pg_temp.item('Taken')).order_state = 'order', 'held, its own distributor in use: order, got ' || (pg_temp.item('Taken')).order_state;
  assert not exists (select 1 from public.order_rule_preview() where title = 'Taken #1'), 'held: the preview leaves it out';
end $$;

-- Who may run it.
grant select on public.items to authenticated;
set local role authenticated;
set local request.jwt.claim.role = 'authenticated';
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000a1';
do $$
begin
  assert public.refresh_order_choices() = '{"moved": 0}', 'staff may refresh';
  begin
    perform public.set_order_rule(false);
    assert false, 'staff cannot flip the switch';
  exception when insufficient_privilege then null;
  end;
  begin
    perform * from public.order_rule_preview();
    assert false, 'staff cannot run the preview';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.apply_order_choices();
    assert false, 'staff go through refresh_order_choices';
  exception when insufficient_privilege then null;
  end;
end $$;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000c1';
do $$
begin
  begin
    perform public.refresh_order_choices();
    assert false, 'a customer cannot refresh';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set local role service_role;
set local request.jwt.claim.role = 'service_role';
set local request.jwt.claim.sub = '';
do $$
begin
  assert public.refresh_order_choices() = '{"moved": 0}', 'the service role may refresh';
  perform * from public.order_rule_preview();
end $$;
reset role;
set local request.jwt.claim.role = '';

-- The switch off again. Titan Trade is on order with Lunar now, so it stays; two titles share a home pair, so one goes back.
insert into public.reservations (order_id, item_id, quantity, status)
select o.id, i.id, 1, 'ordered' from public.reservation_orders o, public.items i where o.name = 'Bo' and i.title in ('Titan Trade', 'Shop Locked');
select pg_temp.title('Home Holder', 'Image Comics', 'comics', 'lunar', 'L-SHELD'); -- Shop Held can't go back
update public.items set home_sku = 'L-NC' where title = 'Sparse';
update public.items set order_state = 'ask' where title in ('Titan Trade', 'Other Only');
do $$
declare
  n int;
  v_before int := (select count(*) from public.items where home_distributor is not null and distributor <> home_distributor);
begin
  n := public.set_order_rule(false);
  assert not (select enabled from public.distributor_rule), 'the switch is off';
  assert pg_temp.holds('Image Comic') = 'lunar L-IC 4.99 14 40', 'off: the Image comic is back with Lunar, its price and dates too: ' || pg_temp.holds('Image Comic');
  assert pg_temp.holds('Other Home') = 'other O-HOME 4.99 14 40', 'off: a title whose home is Other is back: ' || pg_temp.holds('Other Home');
  assert pg_temp.holds('Shop Title') = 'lunar L-SHOP 4.99 14 40', 'off: the shop''s own title is back: ' || pg_temp.holds('Shop Title');
  assert (pg_temp.item('Shop Title')).home_distributor is null and (pg_temp.item('Shop Title')).home_sku is null, 'off: and no longer remembers a home';
  assert (pg_temp.item('Shop Locked')).distributor = 'prh' and (pg_temp.item('Shop Locked')).home_distributor = 'lunar'
     and (pg_temp.item('Shop Locked')).home_sku = 'L-SLOCK', 'off: the shop''s own title on order stays, and keeps its home';
  assert (pg_temp.item('Shop Held')).distributor = 'prh' and (pg_temp.item('Shop Held')).home_distributor = 'lunar'
     and (pg_temp.item('Shop Held')).home_sku = 'L-SHELD', 'off: the shop''s own title whose home pair is taken stays, and keeps its home';
  assert (pg_temp.item('Image Comic')).home_distributor = 'lunar', 'off: a catalog title still knows its home';
  assert pg_temp.holds('Own Code') = 'lunar L-OC-TYPED 4.99 14 40', 'off: a title with its home distributor keeps its typed code: ' || pg_temp.holds('Own Code');
  assert pg_temp.holds('Typed') = 'lunar L-TYPED 4.99 10 40', 'off: the typed cutoff stays: ' || pg_temp.holds('Typed');
  assert pg_temp.holds('Sent') = 'lunar L-SENT 4.99 14 40', 'off: an arrived title takes back its distributor and code: ' || pg_temp.holds('Sent');
  assert (pg_temp.item('Titan Trade')).distributor = 'lunar', 'off: a title on order stays with its distributor';
  assert (select count(*) from public.items where distributor = 'lunar' and sku = 'L-NC') = 1, 'off: two titles with one home pair: one goes back, no error';
  assert not exists (select 1 from public.items where order_state <> 'order'), 'off: everything is orderable';
  assert n = v_before - 4, format('off: the count is the titles put back, got %s of %s', n, v_before);
  perform pg_temp.age();
  assert public.apply_order_choices() = 0 and pg_temp.written() is null, 'off: applying does nothing again';
end $$;

-- Off when it is already off: nothing to put back, so a distributor staff picked by hand stays.
update public.items set distributor = 'prh', sku = 'P-IC' where title = 'Image Comic';
update public.distributor_rule set changed_at = '2020-01-01 00:00:00+00';
select pg_temp.age();
do $$
begin
  assert public.set_order_rule(false) = 0, 'already off: nothing is put back';
  assert (pg_temp.item('Image Comic')).distributor = 'prh' and (pg_temp.item('Image Comic')).sku = 'P-IC', 'already off: the distributor staff picked stays';
  assert pg_temp.written() is null, 'already off: no title is written: ' || pg_temp.written();
  assert (select changed_at from public.distributor_rule) = '2020-01-01 00:00:00+00', 'already off: changed_at stays';
  assert public.set_order_rule(true) > 0, 'on again';
  update public.items set distributor = 'lunar', sku = 'L-IC' where title = 'Image Comic';
  assert public.set_order_rule(true) = 1, 'already on: the choices are still applied';
end $$;

-- A title of the shop's own that leaves its home distributor remembers the code it has now: staff may have corrected the code
-- since it was first moved.
select pg_temp.title('Wrong Code', 'Image Comics', 'comics', 'lunar', 'L-WRONG', false);
select pg_temp.listing('Wrong Code', 'prh', 'P-WRONG');
do $$
declare
  v_id bigint := (pg_temp.item('Wrong Code')).id;
begin
  insert into public.shop_publisher_choices values ('image', 'issues', 'prh');
  perform public.apply_order_choices(array[v_id]);
  assert pg_temp.holds('Wrong Code') = 'prh P-WRONG 5.99 21 47', 'own title: moved to PRH: ' || pg_temp.holds('Wrong Code');
  assert (pg_temp.item('Wrong Code')).home_distributor = 'lunar' and (pg_temp.item('Wrong Code')).home_sku = 'L-WRONG', 'own title: home is lunar WRONG';
  update public.shop_publisher_choices set distributor = 'lunar';
  perform public.apply_order_choices(array[v_id]);
  assert (pg_temp.item('Wrong Code')).distributor = 'lunar' and (pg_temp.item('Wrong Code')).sku = 'L-WRONG', 'own title: back with Lunar';
  update public.items set sku = 'L-RIGHT' where id = v_id;
  if not exists (select 1 from public.item_listings where item_id = v_id and stock_code = 'L-RIGHT') then
    perform pg_temp.listing('Wrong Code', 'lunar', 'L-RIGHT');
  end if;
  update public.shop_publisher_choices set distributor = 'prh';
  perform public.apply_order_choices(array[v_id]);
  assert (pg_temp.item('Wrong Code')).distributor = 'prh', 'own title: moved to PRH again';
  assert (pg_temp.item('Wrong Code')).home_distributor = 'lunar' and (pg_temp.item('Wrong Code')).home_sku = 'L-RIGHT',
    'own title: home is the corrected code: ' || coalesce((pg_temp.item('Wrong Code')).home_sku, '-');
  perform public.set_order_rule(false);
  assert (pg_temp.item('Wrong Code')).distributor = 'lunar' and (pg_temp.item('Wrong Code')).sku = 'L-RIGHT', 'own title: off puts it back on RIGHT';
  delete from public.shop_publisher_choices;
end $$;

-- Until a title is out it never moves to a listing whose cutoff has passed while its own is later, or it has none. Each title
-- here is Lunar's with its cutoff in 9 days unless it says otherwise; PRH, tried first, had its cutoff 2 days ago.
select pg_temp.title(t, 'Image Comics', 'comics', 'lunar', 'L-' || t), pg_temp.listing(t, 'prh', 'P-' || t)
from unnest(array['Late', 'Late Today', 'Late Yesterday', 'Late None', 'Late Canceled', 'Open Target', 'Own Earlier', 'Not Ours', 'Withdrawn Here', 'Late Out']) t;
update public.item_listings set foc_date = public.shop_today() - 2
where stock_code in ('P-Late', 'P-Late Today', 'P-Late Yesterday', 'P-Late None', 'P-Late Canceled', 'P-Own Earlier', 'P-Not Ours', 'P-Withdrawn Here', 'P-Late Out');
update public.item_listings set foc_date = null where stock_code = 'P-Open Target';
update public.items set foc_date = public.shop_today() + 9
where title in ('Late', 'Late Canceled', 'Open Target', 'Not Ours', 'Withdrawn Here', 'Late Out');
update public.items set foc_date = public.shop_today() where title = 'Late Today';
update public.items set foc_date = public.shop_today() - 1 where title = 'Late Yesterday';
update public.items set foc_date = null where title = 'Late None';
update public.items set foc_date = public.shop_today() - 3 where title = 'Own Earlier';
update public.items set status = 'canceled' where title = 'Late Canceled';
update public.items set status = 'available' where title = 'Late Out';
update public.item_listings set withdrawn_on = public.shop_today() where stock_code = 'L-Withdrawn Here';
insert into public.reservations (order_id, item_id, quantity, status)
select o.id, i.id, 3, 'open' from public.reservation_orders o, public.items i where o.name = 'Bo' and i.title = 'Late';
create temp table late_before as select id, title, distributor, sku from public.items;
create temp table late_preview as select * from public.order_rule_preview();
do $$
declare
  n int;
begin
  n := public.set_order_rule(true);
  assert pg_temp.holds('Late') = 'lunar L-Late 4.99 9 40', 'PRH''s cutoff has passed, Lunar''s has not: it stays: ' || pg_temp.holds('Late');
  assert (pg_temp.item('Late')).status = 'pre_order' and (pg_temp.item('Late')).order_state = 'order', 'and stays open for pre-order';
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', true); -- only staff see counted copies
  assert (select customer_copies from public._order_rows(public.shop_today() + 9, 'lunar', null) where item_id = (pg_temp.item('Late')).id) = 3,
    'and its copies are still in Lunar''s order';
  perform set_config('request.jwt.claim.sub', '', true);
  assert pg_temp.holds('Late Today') = 'lunar L-Late Today 4.99 0 40', 'no move on its own cutoff day: ' || pg_temp.holds('Late Today');
  assert pg_temp.holds('Late Yesterday') = 'lunar L-Late Yesterday 4.99 -1 40', 'nor the day after: ' || pg_temp.holds('Late Yesterday');
  assert pg_temp.holds('Late None') = 'lunar L-Late None 4.99 - 40', 'no cutoff of its own: it stays: ' || pg_temp.holds('Late None');
  assert pg_temp.holds('Late Canceled') = 'lunar L-Late Canceled 4.99 9 40', 'canceled, not out: it stays, so it comes back as it was: ' || pg_temp.holds('Late Canceled');
  assert pg_temp.holds('Open Target') = 'prh P-Open Target 5.99 - 47', 'PRH has no cutoff: it moves: ' || pg_temp.holds('Open Target');
  assert pg_temp.holds('Own Earlier') = 'prh P-Own Earlier 5.99 -2 47', 'its own cutoff passed first: it moves: ' || pg_temp.holds('Own Earlier');
  assert pg_temp.holds('Withdrawn Here') = 'prh P-Withdrawn Here 5.99 -2 47', 'Lunar withdrew it: it moves: ' || pg_temp.holds('Withdrawn Here');
  assert pg_temp.holds('Late Out') = 'prh P-Late Out 4.99 9 40', 'already out: re-orders go to PRH: ' || pg_temp.holds('Late Out');

  -- The preview said the same.
  assert (select count(*) from late_preview where not locked) = n, 'the preview lists every title that moved';
  assert not exists (
    (select p.title, p.to_distributor, p.to_code from late_preview p where not p.locked)
    except
    (select b.title || ' #1', i.distributor, i.sku from late_before b join public.items i using (id) where (b.distributor, b.sku) is distinct from (i.distributor, i.sku))),
    'and only those';
  assert not exists (select 1 from late_preview where title like 'Late%' and title <> 'Late Out #1'), 'a title that stays is not in the preview, locked or not';

  -- The shop stops ordering from Lunar: nothing keeps the title there.
  assert pg_temp.holds('Not Ours') = 'lunar L-Not Ours 4.99 9 40', 'setup: it stayed: ' || pg_temp.holds('Not Ours');
  insert into public.shop_distributors (distributor, mode) values ('lunar', 'ask_in_store');
  assert public.apply_order_choices(array[(pg_temp.item('Not Ours')).id]) = 1, 'its own distributor is turned off: it moves';
  assert pg_temp.holds('Not Ours') = 'prh P-Not Ours 5.99 -2 47', 'its own distributor is turned off: PRH''s: ' || pg_temp.holds('Not Ours');
  delete from public.shop_distributors;

  -- Out now: it follows the rule again, distributor and code only.
  delete from public.reservations where item_id = (pg_temp.item('Late')).id;
  update public.items set status = 'available' where title = 'Late';
  assert public.apply_order_choices(array[(pg_temp.item('Late')).id]) = 1, 'once it is out it moves';
  assert pg_temp.holds('Late') = 'prh P-Late 4.99 9 40', 'once it is out: PRH''s code: ' || pg_temp.holds('Late');
end $$;

rollback;
