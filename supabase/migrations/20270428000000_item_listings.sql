-- Distributor listings, step 1 (docs/superpowers/specs/2026-12-10-distributors-per-shop-design.md; names from
-- docs/superpowers/specs/2026-12-13-comet-catalog-format.md).
--
-- A title can be sold by more than one distributor, each with its own code, price and dates. item_listings holds one row
-- per (distributor, code) beside items, which keeps the distributor and SKU the title is ordered from today. Nothing reads
-- listings yet: orders, the storefront and exports still use items.distributor / items.sku.
--
-- A trigger mirrors each title's current distributor and SKU as a listing, so every write path that saves a title
-- (imports, Title edit, catalog_apply) fills listings without change. A listing is never deleted or moved to another
-- title by it: when a title's distributor or SKU changes, the old listing stays and a new one is added.
--
-- Shops copy every listing whose updated_at moved, so a write that changes nothing must not bump it, and last_seen_on
-- (when an importer last saw the code) never does.
--
-- Column names follow COMET (see comment on column); items.sku is stock_code here, items.retail_price is price_usd and
-- items.release_date is on_sale_date.

create table public.distributors (
  key text primary key,
  name text not null,
  status text not null default 'active' check (status in ('active', 'coming_soon', 'closed')),
  closed_on date
);
comment on table public.distributors is 'The distributors a title can be listed with. Step 1 only registers them; ordering still follows items.distributor.';
insert into public.distributors (key, name) values ('lunar', 'Lunar'), ('prh', 'PRH'), ('other', 'Other') on conflict do nothing;

create table public.item_listings (
  id bigint generated always as identity primary key,
  item_id bigint not null references public.items (id) on delete cascade,
  distributor text not null references public.distributors (key),
  stock_code text not null,
  full_title text,
  price_usd numeric,
  initial_order_date date,
  foc_date date,
  on_sale_date date,
  sales_status_code text,
  last_seen_on date,
  withdrawn_on date,
  updated_at timestamptz not null default now(),
  unique (distributor, stock_code)
);
create index item_listings_item_idx on public.item_listings (item_id);
create index item_listings_updated_idx on public.item_listings (updated_at, id);
comment on table public.item_listings is 'One row per distributor code a title is sold under: that distributor''s code, price, dates and sale status. Copied from the master catalog to shops by updated_at.';
comment on column public.item_listings.stock_code is 'COMET StockCode (items.sku).';
comment on column public.item_listings.full_title is 'COMET FullTitle: the distributor''s wording of the title.';
comment on column public.item_listings.price_usd is 'COMET PriceUSD (items.retail_price).';
comment on column public.item_listings.initial_order_date is 'COMET InitialOrderDate.';
comment on column public.item_listings.foc_date is 'COMET FOCDate: final order cutoff.';
comment on column public.item_listings.on_sale_date is 'COMET OnSaleDate (items.release_date).';
comment on column public.item_listings.sales_status_code is 'COMET SalesStatusCode.';
comment on column public.item_listings.last_seen_on is 'The last day an importer saw this code. Never bumps updated_at and is not copied to shops.';

-- updated_at moves only when something other than last_seen_on changes.
create function public.item_listings_touch()
returns trigger
language plpgsql set search_path = public
as $$
begin
  if (to_jsonb(new) - 'last_seen_on' - 'updated_at') is distinct from (to_jsonb(old) - 'last_seen_on' - 'updated_at') then
    new.updated_at := now();
  else
    new.updated_at := old.updated_at;
  end if;
  return new;
end;
$$;
create trigger item_listings_touch before update on public.item_listings
  for each row execute function public.item_listings_touch();

-- Mirrors a title's distributor and SKU as a listing. Runs on every title save in every shop: no errors for ordinary
-- data, and no write when nothing the listing holds has changed.
create function public.items_mirror_listing()
returns trigger
language plpgsql security definer set search_path = public
as $$
begin
  if current_setting('app.restoring', true) = 'on' then return new; end if; -- a restore puts the listings back itself
  if new.distributor is null or new.sku is null then return new; end if;
  insert into public.item_listings as l (item_id, distributor, stock_code, price_usd, foc_date, on_sale_date)
  select new.id, new.distributor, new.sku, new.retail_price, new.foc_date, new.release_date
  where exists (select 1 from public.distributors d where d.key = new.distributor)
  on conflict (distributor, stock_code) do update
    set price_usd = excluded.price_usd, foc_date = excluded.foc_date, on_sale_date = excluded.on_sale_date
    where l.item_id = excluded.item_id
      and (l.price_usd, l.foc_date, l.on_sale_date) is distinct from (excluded.price_usd, excluded.foc_date, excluded.on_sale_date);
  return new;
end;
$$;
revoke execute on function public.items_mirror_listing() from public, anon, authenticated;
-- `price` is listed too: updating only `price` makes items_effective_price (a before trigger) rewrite retail_price, and
-- Postgres matches `update of` against the columns the statement sets, not the ones a before trigger changes.
-- A save that changes nothing still comes through here and re-creates a listing someone deleted; the upsert below
-- writes nothing when the listing already holds the same values.
create trigger items_mirror_listing after insert or update of distributor, sku, price, retail_price, foc_date, release_date on public.items
  for each row execute function public.items_mirror_listing();

-- An importer saw these codes on p_on. rows: [{stock_code, full_title, initial_order_date, sales_status_code}]. A field the
-- row has no value for keeps the stored one. Rows with no listing are ignored. Returns the listings matched.
create function public.record_listings(p_distributor text, p_rows jsonb, p_on date)
returns int
language plpgsql security definer set search_path = public
as $$
declare
  n int;
begin
  -- The same code twice: per field, the last row in the array that has a value wins.
  with r as (
    select x.stock_code,
           (array_agg(x.full_title order by e.o desc) filter (where x.full_title is not null))[1] as full_title,
           (array_agg(x.initial_order_date order by e.o desc) filter (where x.initial_order_date is not null))[1] as initial_order_date,
           (array_agg(x.sales_status_code order by e.o desc) filter (where x.sales_status_code is not null))[1] as sales_status_code
    from jsonb_array_elements(p_rows) with ordinality as e(v, o),
         jsonb_to_record(e.v) as x(stock_code text, full_title text, initial_order_date date, sales_status_code text)
    group by x.stock_code
  ), u as (
    update public.item_listings l
    set last_seen_on = p_on,
        full_title = coalesce(r.full_title, l.full_title),
        initial_order_date = coalesce(r.initial_order_date, l.initial_order_date),
        sales_status_code = coalesce(r.sales_status_code, l.sales_status_code)
    from r
    where l.distributor = p_distributor and l.stock_code = r.stock_code
    returning 1
  )
  select count(*) into n from u;
  return n;
end;
$$;
revoke execute on function public.record_listings(text, jsonb, date) from public, anon, authenticated;
grant execute on function public.record_listings(text, jsonb, date) to service_role;

-- One listing per title with a distributor and SKU, for titles that don't have one yet. Returns the listings added.
create function public.fill_item_listings()
returns int
language plpgsql security definer set search_path = public
as $$
declare
  n int;
begin
  insert into public.item_listings (item_id, distributor, stock_code, price_usd, foc_date, on_sale_date)
  select i.id, i.distributor, i.sku, i.retail_price, i.foc_date, i.release_date
  from public.items i
  where i.distributor is not null and i.sku is not null
    and exists (select 1 from public.distributors d where d.key = i.distributor)
  on conflict do nothing;
  get diagnostics n = row_count;
  return n;
end;
$$;
revoke execute on function public.fill_item_listings() from public, anon, authenticated;
grant execute on function public.fill_item_listings() to service_role;

alter table public.distributors enable row level security;
create policy "everyone reads distributors" on public.distributors for select using (true);
grant select on public.distributors to anon, authenticated;

alter table public.item_listings enable row level security;
-- Whoever can see the title can see its listings (items' own policies decide).
create policy "read listings of visible titles" on public.item_listings for select to anon, authenticated
  using (exists (select 1 from public.items i where i.id = item_id));
create policy "staff insert listings" on public.item_listings for insert to authenticated with check ((select public.is_staff()));
create policy "staff update listings" on public.item_listings for update to authenticated
  using ((select public.is_staff())) with check ((select public.is_staff()));
create policy "staff delete listings" on public.item_listings for delete to authenticated using ((select public.is_staff()));
grant select on public.item_listings to anon, authenticated;
grant insert, update, delete on public.item_listings to authenticated;

select public.fill_item_listings();
