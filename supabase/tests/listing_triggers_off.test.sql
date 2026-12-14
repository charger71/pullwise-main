-- The script that takes the listing triggers out (supabase/rollback/listing_triggers_off.sql), and the way back its
-- header describes. Run with tools/test-db.sh. One transaction, rolled back, so the dropped triggers come back for the next file.
-- \ir reads the script relative to this file's folder.
\set ON_ERROR_STOP on
set client_min_messages = warning;
begin;

-- Titles listed before the triggers go, whose price and date change while they are out: the shop's own, and one from the catalog.
insert into public.items (title, issue_number, status, price, foc_date, release_date, distributor, sku, catalog_id)
values ('Was On', '1', 'pre_order', 4, public.shop_today() + 10, public.shop_today() + 40, 'lunar', 'ON1', null),
       ('Was On Too', '1', 'pre_order', 4, public.shop_today() + 10, public.shop_today() + 40, 'lunar', 'ON2', 920003);
-- A second distributor's listing on it, with its own price: never the title's.
insert into public.item_listings (item_id, distributor, stock_code, price_usd)
select id, 'prh', 'ON1PRH', 9 from public.items where sku = 'ON1';

-- Before: the three triggers exist.
do $$
begin
  assert (select count(*) from pg_trigger where not tgisinternal and tgname in ('items_mirror_listing', 'order_submission_lines_stock_code', 'catalog_sync_state_restart')) = 3, 'three triggers to start with';
end $$;

\ir ../rollback/listing_triggers_off.sql

do $$
declare
  v_item bigint; v_order bigint;
begin
  assert (select count(*) from pg_trigger where not tgisinternal and tgname in ('items_mirror_listing', 'order_submission_lines_stock_code', 'catalog_sync_state_restart')) = 0, 'the three triggers are gone';
  assert exists (select 1 from pg_trigger where tgname = 'item_listings_touch'), 'the listing touch trigger stays';
  assert exists (select 1 from pg_proc where proname = 'fill_item_listings'), 'functions stay';

  -- A title saves, with no listing made.
  insert into public.items (title, issue_number, status, price, release_date, distributor, sku, catalog_id)
  values ('Off', '1', 'pre_order', 4, public.shop_today() + 40, 'lunar', 'OFF1', 920001) returning id into v_item;
  assert not exists (select 1 from public.item_listings where item_id = v_item), 'no listing for a new title';
  update public.items set release_date = public.shop_today() + 50 where id = v_item;
  assert (select release_date from public.items where id = v_item) = public.shop_today() + 50, 'a date change saves';
  assert not exists (select 1 from public.item_listings where item_id = v_item), 'still no listing';

  update public.items set retail_price = 5, release_date = public.shop_today() + 60 where sku in ('ON1', 'ON2');
  assert (select price_usd from public.item_listings where stock_code = 'ON1') = 4, 'its listing is left behind';

  -- A sent line saves, with a null code.
  insert into public.order_submissions (distributor, location_id) values ('lunar', (select id from public.locations order by id limit 1)) returning id into v_order;
  insert into public.order_submission_lines (submission_id, item_id, quantity) values (v_order, v_item, 1);
  assert (select stock_code from public.order_submission_lines where submission_id = v_order and item_id = v_item) is null, 'sent line has a null code';

  -- Restarting the catalog copy leaves the cursors as they were.
  update public.catalog_sync_state set list_cursors = '{"listings":{"id":5}}', cursor_at = now(), cursor_id = 3 where id = 1;
  update public.catalog_sync_state set cursor_at = null where id = 1;
  assert (select list_cursors from public.catalog_sync_state where id = 1) = '{"listings":{"id":5}}'::jsonb, 'list_cursors untouched';
end $$;

-- Running it again raises nothing.
\ir ../rollback/listing_triggers_off.sql

-- The way back, as the script's header writes it: the three triggers again, then the cleanup, the refill and the catch-up.
create trigger items_mirror_listing after insert or update of distributor, sku, price, retail_price, foc_date, release_date on public.items
  for each row execute function public.items_mirror_listing();
create trigger order_submission_lines_stock_code before insert on public.order_submission_lines
  for each row execute function public.order_submission_lines_stock_code();
create trigger catalog_sync_state_restart before update of cursor_at on public.catalog_sync_state
  for each row when (new.cursor_at is null) execute function public.catalog_sync_state_restart();
delete from public.item_listings l where not exists (select 1 from public.items i where i.id = l.item_id);
select public.fill_item_listings();
update public.item_listings l set price_usd = i.retail_price, foc_date = i.foc_date, on_sale_date = i.release_date
  from public.items i
  where i.id = l.item_id and i.catalog_id is null and i.distributor = l.distributor and i.sku = l.stock_code
    and (l.price_usd, l.foc_date, l.on_sale_date) is distinct from (i.retail_price, i.foc_date, i.release_date);

do $$
declare v_new bigint;
begin
  assert exists (select 1 from public.item_listings where distributor = 'lunar' and stock_code = 'OFF1'), 'the refill brings back the title saved while the triggers were off';
  assert (select (price_usd, on_sale_date) from public.item_listings where stock_code = 'ON1') = (5::numeric, public.shop_today() + 60), 'a price and date changed while the triggers were off reach the listing';
  assert (select (price_usd, on_sale_date) from public.item_listings where stock_code = 'ON2') = (4::numeric, public.shop_today() + 40), 'a catalog title''s listing keeps what the catalog gave it';
  assert (select price_usd from public.item_listings where stock_code = 'ON1PRH') = 9, 'the other distributor''s listing keeps its own price';
  insert into public.items (title, issue_number, status, price, distributor, sku, catalog_id)
  values ('Back', '1', 'pre_order', 4, 'lunar', 'BACK1', 920002) returning id into v_new;
  assert exists (select 1 from public.item_listings where item_id = v_new), 'a new title gets a listing again';
  assert (select count(*) from pg_trigger where not tgisinternal and tgname in ('items_mirror_listing', 'order_submission_lines_stock_code', 'catalog_sync_state_restart')) = 3, 'three triggers back';
end $$;

rollback;
