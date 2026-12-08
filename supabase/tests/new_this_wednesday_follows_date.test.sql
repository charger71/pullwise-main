-- New This Wednesday follows the release date (20270426000000_new_this_wednesday_follows_date.sql). Run with
-- tools/test-db.sh. One transaction, rolled back.
\set ON_ERROR_STOP on
set client_min_messages = warning;
begin;

do $$
declare
  v_today date := public.shop_today();
  v_start date := public.shop_today() - extract(dow from public.shop_today())::int;  -- this week's Sunday
  v_item  bigint;
  v_late  bigint;
  v_out   bigint;
  st      text;
begin
  -- Releasing this week: keeps the tag.
  insert into public.items (title, issue_number, status, price, foc_date, release_date, arrived_on, distributor, sku, catalog_id)
  values ('Calexit', '3', 'new_this_wednesday', 4.99, v_start + 30, v_start + 6, v_today, 'lunar', 'CX3', 910001)
  returning id into v_item;
  assert (select status from public.items where id = v_item) = 'new_this_wednesday', 'this week keeps the tag';

  -- The distributor moves it two weeks out: a Pre-Order again, with no arrival date.
  update public.items set release_date = v_start + 20 where id = v_item;
  select status || '/' || coalesce(arrived_on::text, '-') into st from public.items where id = v_item;
  assert st = 'pre_order/-', 'moved later: ' || st;

  -- The hourly job leaves it a Pre-Order.
  perform public.flip_item_statuses();
  assert (select status from public.items where id = v_item) = 'pre_order', 'the job agrees';

  -- From the catalog sync: back to this week (staff tag it), then moved out again by the catalog.
  update public.items set release_date = v_start + 6, status = 'new_this_wednesday' where id = v_item;
  assert (select status from public.items where id = v_item) = 'new_this_wednesday', 'tagged again';
  perform public.catalog_apply(jsonb_build_array(jsonb_build_object('id', 910001, 'title', 'Calexit', 'issue_number', '3',
    'foc_date', v_start + 30, 'release_date', v_start + 13, 'distributor', 'lunar', 'sku', 'CX3')));
  assert (select status from public.items where id = v_item) = 'pre_order', 'moved by the catalog';

  -- Past its order cutoff: Coming Soon rather than Pre-Order.
  insert into public.items (title, issue_number, status, price, foc_date, release_date, distributor, sku)
  values ('Late', '1', 'new_this_wednesday', 3.99, v_today - 3, v_start + 6, 'lunar', 'LT1') returning id into v_late;
  update public.items set release_date = v_start + 9 where id = v_late;
  assert (select status from public.items where id = v_late) = 'coming_soon', 'past cutoff is Coming Soon';

  -- Saved with the tag but releasing later, or with no date: never tagged.
  update public.items set status = 'new_this_wednesday' where id = v_late;
  assert (select status from public.items where id = v_late) = 'coming_soon', 'staff can''t tag a later title';
  insert into public.items (title, status, price, distributor, sku)
  values ('Undated', 'new_this_wednesday', 3.99, 'lunar', 'UD1') returning id into v_out;
  assert (select status from public.items where id = v_out) = 'pre_order', 'no date is a Pre-Order';

  -- Already out and on the shelf: a later date is left alone.
  insert into public.items (title, status, price, release_date, arrived_on, distributor, sku)
  values ('Shelved', 'just_arrived', 3.99, v_today, v_today, 'lunar', 'SH1') returning id into v_out;
  update public.items set release_date = v_start + 20 where id = v_out;
  assert (select status from public.items where id = v_out) = 'just_arrived', 'Just Arrived stays';
end;
$$;
rollback;
