-- prh_sync_titles and prh_sync_batch (20270430000000_prh_sync_listings.sql). Run with tools/test-db.sh. One transaction, rolled back.
\set ON_ERROR_STOP on
set client_min_messages = warning;
begin;

do $$
declare
  d_foc date := date '2027-03-10';
  d_rel date := date '2027-04-07';
  p_foc date := date '2027-03-17';
  p_rel date := date '2027-04-14';
  v_o bigint; v_n bigint; v_l bigint; v_p bigint; v_w bigint; v_u bigint;
  r record; n int;
begin
  -- A Lunar title with no ISBN of its own, that PRH also lists.
  insert into public.items (title, issue_number, distributor, sku, retail_price, foc_date, release_date)
  values ('Lunar Book', '1', 'lunar', 'L1', 3.99, d_foc, d_rel) returning id into v_l;
  insert into public.item_listings (item_id, distributor, stock_code, price_usd, foc_date, on_sale_date)
  values (v_l, 'prh', '9781302950000', 24.99, p_foc, p_rel);

  -- A PRH title.
  insert into public.items (title, issue_number, distributor, sku, isbn, retail_price, foc_date, release_date)
  values ('PRH Book', '1', 'prh', '9781302950001', '9781302950001', 10, d_foc, d_rel) returning id into v_p;

  -- A Lunar title whose PRH listing is withdrawn.
  insert into public.items (title, issue_number, distributor, sku, retail_price, release_date)
  values ('Gone Book', '1', 'lunar', 'L3', 3.99, d_rel) returning id into v_w;
  insert into public.item_listings (item_id, distributor, stock_code, price_usd, on_sale_date, withdrawn_on)
  values (v_w, 'prh', '9781302950002', 9, p_rel, date '2027-01-01');

  -- A Lunar title whose PRH listing is a comic UPC, not an ISBN; two PRH listings give one row.
  insert into public.items (title, issue_number, distributor, sku, retail_price, release_date)
  values ('Comic', '1', 'lunar', 'L4', 3.99, d_rel) returning id into v_u;
  insert into public.item_listings (item_id, distributor, stock_code, price_usd, on_sale_date)
  values (v_u, 'prh', '75960621436500421', 3.5, p_rel), (v_u, 'prh', '75960621436500422', 3.6, p_rel);

  select * into r from public.prh_sync_titles(100) where id = v_l;
  assert found, 'a Lunar title with a PRH listing is returned';
  assert r.title_is_prh = false, 'not PRH''s own';
  assert r.isbn = '9781302950000' and r.upc is null, 'code from the listing: ' || coalesce(r.isbn, '-') || '/' || coalesce(r.upc, '-');
  assert r.retail_price = 24.99 and r.foc_date = p_foc and r.release_date = p_rel, 'the listing''s price and dates';

  select * into r from public.prh_sync_titles(100) where id = v_p;
  assert found and r.title_is_prh = true, 'a PRH title is returned as PRH''s';
  assert r.retail_price = 10 and r.foc_date = d_foc and r.release_date = d_rel, 'its own price and dates';
  assert r.isbn = '9781302950001', 'its own ISBN';

  assert not exists (select 1 from public.prh_sync_titles(100) where id = v_w), 'a withdrawn PRH listing is not looked up';

  select * into r from public.prh_sync_titles(100) where id = v_u;
  assert r.isbn is null and r.upc = '75960621436500421', 'a non-ISBN code is the UPC, lowest listing first';
  select count(*) into n from public.prh_sync_titles(100) where id = v_u;
  assert n = 1, 'one row per title: ' || n;

  -- The limit counts titles, not listings.
  select count(distinct id) into n from public.prh_sync_titles(3);
  assert n = 3 and (select count(*) from public.prh_sync_titles(3)) = 3, 'limit counts titles, each once: ' || n;

  -- prh_sync_batch is unchanged: PRH's own titles only.
  assert exists (select 1 from public.prh_sync_batch(100) where id = v_p), 'the old list has PRH titles';
  assert not exists (select 1 from public.prh_sync_batch(100) where id in (v_l, v_w, v_u)), 'the old list has no Lunar titles';

  -- The 60-day window follows the listing's date for a title PRH doesn't own (titles with a description).
  insert into public.items (title, issue_number, distributor, sku, description, release_date)
  values ('Old title, new listing', '1', 'lunar', 'L5', 'x', current_date - 400) returning id into v_o;
  insert into public.item_listings (item_id, distributor, stock_code, on_sale_date)
  values (v_o, 'prh', '9781302950005', current_date + 10);
  insert into public.items (title, issue_number, distributor, sku, description, release_date)
  values ('New title, old listing', '1', 'lunar', 'L6', 'x', current_date + 10) returning id into v_n;
  insert into public.item_listings (item_id, distributor, stock_code, on_sale_date)
  values (v_n, 'prh', '9781302950006', current_date - 400);
  assert exists (select 1 from public.prh_sync_titles(100) where id = v_o), 'recent listing date: returned';
  assert not exists (select 1 from public.prh_sync_titles(100) where id = v_n), 'old listing date: not returned';

  -- Checked recently: left alone until the window passes.
  insert into public.prh_titles (item_id, checked_at, found) values (v_l, now(), true);
  assert not exists (select 1 from public.prh_sync_titles(100) where id = v_l), 'checked within 20 hours is skipped';
  assert exists (select 1 from public.prh_sync_titles(100) where id = v_p), 'others still due';

  -- Service role only.
  assert not has_function_privilege('anon', 'public.prh_sync_titles(int)', 'execute'), 'anon cannot call';
  assert not has_function_privilege('authenticated', 'public.prh_sync_titles(int)', 'execute'), 'staff cannot call';
  assert has_function_privilege('service_role', 'public.prh_sync_titles(int)', 'execute'), 'service can call';
  assert not has_function_privilege('authenticated', 'public.prh_sync_batch(int)', 'execute'), 'old list stays closed';
end $$;

rollback;
