-- Distributor listings (20270428000000_item_listings.sql). Run with tools/test-db.sh. One transaction, rolled back.
\set ON_ERROR_STOP on
set client_min_messages = warning;
begin;

do $$
declare
  d1 date := date '2027-03-10';
  d2 date := date '2027-04-07';
  d3 date := date '2027-05-05';
  old_ts timestamptz := timestamptz '2020-01-01 00:00:00+00';
  v_a bigint; v_b bigint; v_p bigint; v_c bigint;
  n int; lst public.item_listings;
begin
  -- A new title gets its listing.
  insert into public.items (title, issue_number, distributor, sku, retail_price, foc_date, release_date)
  values ('Batman', '1', 'lunar', 'L1', 3.99, d1, d2) returning id into v_a;
  select count(*) into n from public.item_listings where item_id = v_a;
  assert n = 1, 'one listing per new title: ' || n;
  select * into lst from public.item_listings where item_id = v_a;
  assert lst.distributor = 'lunar' and lst.stock_code = 'L1', 'listing code';
  assert lst.price_usd = 3.99 and lst.foc_date = d1 and lst.on_sale_date = d2, 'listing price and dates';
  assert lst.last_seen_on is null and lst.withdrawn_on is null and lst.full_title is null, 'nothing else filled';

  -- Changing the title's release date moves the listing and bumps updated_at.
  alter table public.item_listings disable trigger item_listings_touch;
  update public.item_listings set updated_at = old_ts where item_id = v_a;
  alter table public.item_listings enable trigger item_listings_touch;
  update public.items set release_date = d3 where id = v_a;
  select * into lst from public.item_listings where item_id = v_a;
  assert lst.on_sale_date = d3, 'release date follows into on_sale_date';
  assert lst.updated_at > old_ts, 'a real change bumps updated_at';

  -- Saving a title without changing what the listing holds touches nothing.
  alter table public.item_listings disable trigger item_listings_touch;
  update public.item_listings set updated_at = old_ts where item_id = v_a;
  alter table public.item_listings enable trigger item_listings_touch;
  update public.items set retail_price = 3.99 where id = v_a;
  update public.items set foc_date = d1 where id = v_a;
  assert (select updated_at from public.item_listings where item_id = v_a) = old_ts, 'title saved unchanged keeps updated_at';

  -- unchanged upsert keeps updated_at
  insert into public.item_listings (item_id, distributor, stock_code, price_usd, foc_date, on_sale_date)
  values (v_a, 'lunar', 'L1', 3.99, d1, d3)
  on conflict (distributor, stock_code) do update
    set price_usd = excluded.price_usd, foc_date = excluded.foc_date, on_sale_date = excluded.on_sale_date;
  assert (select updated_at from public.item_listings where item_id = v_a) = old_ts, 'unchanged upsert keeps updated_at';

  -- record_listings: matched rows only, last_seen_on never bumps updated_at.
  n := public.record_listings('lunar', '[{"stock_code":"L1"},{"stock_code":"NOPE"}]'::jsonb, d3);
  assert n = 1, 'record_listings returns the listings matched: ' || n;
  select * into lst from public.item_listings where item_id = v_a;
  assert lst.last_seen_on = d3, 'last_seen_on set';
  assert lst.updated_at = old_ts, 'last_seen_on leaves updated_at';
  assert not exists (select 1 from public.item_listings where stock_code = 'NOPE'), 'unmatched rows ignored';

  n := public.record_listings('lunar',
    '[{"stock_code":"L1","full_title":"BATMAN #1 CVR A","initial_order_date":"2026-10-22"}]'::jsonb, d3);
  select * into lst from public.item_listings where item_id = v_a;
  assert lst.full_title = 'BATMAN #1 CVR A' and lst.initial_order_date = date '2026-10-22', 'title and order date stored';
  assert lst.updated_at > old_ts, 'new facts bump updated_at';

  alter table public.item_listings disable trigger item_listings_touch;
  update public.item_listings set updated_at = old_ts where item_id = v_a;
  alter table public.item_listings enable trigger item_listings_touch;
  n := public.record_listings('lunar', '[{"stock_code":"L1","sales_status_code":null}]'::jsonb, d3);
  select * into lst from public.item_listings where item_id = v_a;
  assert lst.full_title = 'BATMAN #1 CVR A' and lst.initial_order_date = date '2026-10-22', 'a row without them keeps both';
  assert lst.updated_at = old_ts, 'nothing new leaves updated_at';
  n := public.record_listings('lunar', '[{"stock_code":"L1","sales_status_code":"A"}]'::jsonb, d3);
  assert (select sales_status_code from public.item_listings where item_id = v_a) = 'A', 'sales status stored';

  -- Restoring: the mirror waits, and fill_item_listings catches up.
  perform set_config('app.restoring', 'on', true);
  insert into public.items (title, issue_number, distributor, sku) values ('Restored', '1', 'lunar', 'R1') returning id into v_c;
  perform set_config('app.restoring', 'off', true);
  select count(*) into n from public.item_listings where item_id = v_c;
  assert n = 0, 'no listing while restoring: ' || n;
  n := public.fill_item_listings();
  assert n = 1, 'fill_item_listings adds the missing one: ' || n;
  assert exists (select 1 from public.item_listings where item_id = v_c and stock_code = 'R1'), 'filled listing';
  assert public.fill_item_listings() = 0, 'fill is repeatable';

  -- A distributor takes over a title: the old listing stays.
  insert into public.items (title, issue_number, distributor, sku) values ('Takeover', '1', 'prh', 'P1') returning id into v_p;
  update public.items set distributor = 'lunar', sku = 'L9' where id = v_p;
  assert exists (select 1 from public.item_listings where item_id = v_p and distributor = 'prh' and stock_code = 'P1'), 'PRH listing kept';
  assert exists (select 1 from public.item_listings where item_id = v_p and distributor = 'lunar' and stock_code = 'L9'), 'Lunar listing added';

  -- A listing is never moved to another title (the catalog's copy of it sits on title A).
  insert into public.item_listings (item_id, distributor, stock_code) values (v_a, 'prh', 'P5');
  insert into public.items (title, issue_number, distributor, sku) values ('Other', '1', 'prh', 'P5') returning id into v_b;
  assert (select item_id from public.item_listings where distributor = 'prh' and stock_code = 'P5') = v_a, 'listing stays on its title';

  -- No SKU, no listing.
  insert into public.items (title, issue_number, distributor, sku) values ('Hand added', '1', 'other', null);
  insert into public.items (title, issue_number, distributor, sku) values ('No distributor', '1', null, 'X1');
  assert not exists (select 1 from public.item_listings where stock_code = 'X1') and
    (select count(*) from public.item_listings l join public.items i on i.id = l.item_id where i.title = 'Hand added') = 0,
    'no code, no listing';

  -- Deleting a title takes its listings.
  delete from public.items where id = v_p;
  assert not exists (select 1 from public.item_listings where item_id = v_p), 'listings go with the title';

  -- The registry.
  assert (select count(*) from public.distributors where key in ('lunar', 'prh', 'other') and status = 'active') = 3, 'registry seeded';
end $$;

-- Review fixes: price-only edits, re-saving recreates, RLS, duplicate rows.
do $$
declare
  v_i bigint; v_h bigint; n int; c bigint;
begin
  insert into public.items (title, issue_number, distributor, sku, retail_price) values ('Priced', '1', 'lunar', 'Q1', 3.99) returning id into v_i;
  update public.items set price = 4.99 where id = v_i;
  assert (select price_usd from public.item_listings where stock_code = 'Q1') = 4.99, 'a price-only edit reaches the listing';

  delete from public.item_listings where stock_code = 'Q1';
  update public.items set title = 'Priced again' where id = v_i;
  assert not exists (select 1 from public.item_listings where stock_code = 'Q1'), 'an unrelated column does not recreate it';
  update public.items set price = 4.99 where id = v_i;
  assert exists (select 1 from public.item_listings where stock_code = 'Q1' and price_usd = 4.99), 'a re-save with the same values brings a deleted listing back';

  -- The same code twice in one call: the last row wins.
  n := public.record_listings('lunar',
    '[{"stock_code":"Q1","full_title":"FIRST"},{"stock_code":"Q1","full_title":"SECOND","sales_status_code":"Z"},{"stock_code":"Q1","full_title":null}]'::jsonb,
    date '2027-01-01');
  assert n = 1, 'duplicate rows count one listing: ' || n;
  assert (select full_title from public.item_listings where stock_code = 'Q1') = 'SECOND', 'last row with a value wins';
  assert (select sales_status_code from public.item_listings where stock_code = 'Q1') = 'Z', 'fields merge across duplicates';

  -- RLS.
  insert into public.items (title, issue_number, distributor, sku, hidden) values ('Secret', '1', 'lunar', 'H1', true) returning id into v_h;
  grant select on public.items to anon, authenticated; -- hosted Supabase grants these by default; the local stand-in doesn't
  set local role anon;
  select count(*) into c from public.item_listings where stock_code = 'H1';
  assert c = 0, 'anon cannot read a hidden title''s listing';
  select count(*) into c from public.item_listings where stock_code = 'Q1';
  assert c = 1, 'anon reads a visible title''s listing';
  reset role;
  set local role authenticated;
  begin
    insert into public.item_listings (item_id, distributor, stock_code) values (v_i, 'prh', 'W1');
    assert false, 'a non-staff insert must be rejected';
  exception when insufficient_privilege then null;
  end;
  update public.item_listings set price_usd = 1 where stock_code = 'Q1';
  get diagnostics n = row_count;
  assert n = 0, 'a non-staff update changes nothing';
  delete from public.item_listings where stock_code = 'Q1';
  get diagnostics n = row_count;
  assert n = 0, 'a non-staff delete removes nothing';
  reset role;
  assert exists (select 1 from public.item_listings where stock_code = 'Q1' and price_usd = 4.99), 'untouched by non-staff';
end $$;

-- Only the service role may call the two helpers.
do $$
begin
  assert not has_function_privilege('anon', 'public.record_listings(text, jsonb, date)', 'execute'), 'anon cannot record';
  assert not has_function_privilege('authenticated', 'public.record_listings(text, jsonb, date)', 'execute'), 'staff cannot record';
  assert not has_function_privilege('authenticated', 'public.fill_item_listings()', 'execute'), 'staff cannot fill';
  assert has_function_privilege('service_role', 'public.record_listings(text, jsonb, date)', 'execute'), 'service can record';
end $$;

rollback;
