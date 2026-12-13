-- The script that takes the listing triggers out (supabase/rollback/listing_triggers_off.sql), and the way back its
-- header describes. Run with tools/test-db.sh. One transaction, rolled back, so the dropped triggers come back for the next file.
-- \ir reads the script relative to this file's folder.
\set ON_ERROR_STOP on
set client_min_messages = warning;
begin;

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

-- The way back, as the script's header writes it: the three triggers again, then the cleanup and the refill.
create trigger items_mirror_listing after insert or update of distributor, sku, price, retail_price, foc_date, release_date on public.items
  for each row execute function public.items_mirror_listing();
create trigger order_submission_lines_stock_code before insert on public.order_submission_lines
  for each row execute function public.order_submission_lines_stock_code();
create trigger catalog_sync_state_restart before update of cursor_at on public.catalog_sync_state
  for each row when (new.cursor_at is null) execute function public.catalog_sync_state_restart();
delete from public.item_listings l where not exists (select 1 from public.items i where i.id = l.item_id);
select public.fill_item_listings();

do $$
declare v_new bigint;
begin
  assert exists (select 1 from public.item_listings where distributor = 'lunar' and stock_code = 'OFF1'), 'the refill brings back the title saved while the triggers were off';
  insert into public.items (title, issue_number, status, price, distributor, sku, catalog_id)
  values ('Back', '1', 'pre_order', 4, 'lunar', 'BACK1', 920002) returning id into v_new;
  assert exists (select 1 from public.item_listings where item_id = v_new), 'a new title gets a listing again';
  assert (select count(*) from pg_trigger where not tgisinternal and tgname in ('items_mirror_listing', 'order_submission_lines_stock_code', 'catalog_sync_state_restart')) = 3, 'three triggers back';
end $$;

rollback;
