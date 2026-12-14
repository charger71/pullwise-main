-- Distributor rule, step 2a, task 3 (docs/superpowers/plans/2026-12-13-distributor-rule-step-2a.md): the hourly copy keeps the
-- distributor a shop orders each title from.
--
-- With the switch on (20270505000000_order_choices.sql), the title's price, cutoff and release date belong to the listing it
-- is ordered from:
--  * catalog_apply (titles) never changes the distributor or code of a title that has both. The catalog's own choice goes
--    to home_distributor / home_sku and to a listing; apply_order_choices, run after the copy, decides.
--  * catalog_apply_listings (listings) writes to the title each of price, cutoff and release date that changed on the listing
--    it is ordered from, and nothing else, so what the shop typed stays until the catalog changes that same field.
-- With it off, titles are copied as before; only home_*, catalog_category and the listings move. One exception, in a shop that
-- has used the switch (changed_at): a title on order that isn't with its home distributor is still copied as with it on, until
-- its order is finished. Elsewhere such a title can only be one whose home code another title holds, and it's copied as before.
--
-- Both read the switch without locking its row, and never call the rule: they hold titles, and the rule takes that row
-- first and titles second, so either would make a deadlock possible.
--
-- The same migration runs in the catalog, whose titles have no catalog_id: they mirror their listings as before.

-- Titles first, as a save takes them: this file locks their listings, and the other order could deadlock with a save.
-- Reading stays possible: a shop reading the listings here needs the titles too, and would deadlock with a full lock.
do $$ begin lock table public.items in share row exclusive mode; end $$;

-- Whose listing it is. Adding the column writes no rows, so updated_at stays and no shop copies the catalog's listings for it.
alter table public.item_listings add column from_catalog boolean not null default false;
comment on column public.item_listings.from_catalog is 'True: the catalog has this listing, so its price and date changes arrive by catalog_apply_listings. False: only this shop knows it. Always false in the catalog itself.';

-- As in 20270428000000_item_listings.sql, except for a title from the catalog (catalog_id): it adds a missing listing but never
-- changes one that is there. The catalog's copy is the authority on those, so a price or date typed on the title isn't
-- taken for the distributor's, and a title moved to another code doesn't carry its old price and dates to that listing.
create or replace function public.items_mirror_listing()
returns trigger
language plpgsql security definer set search_path = public
as $$
begin
  if current_setting('app.restoring', true) = 'on' then return new; end if; -- a restore puts the listings back itself
  if new.distributor is null or new.sku is null then return new; end if;
  if new.catalog_id is not null then
    insert into public.item_listings (item_id, distributor, stock_code, price_usd, foc_date, on_sale_date)
    select new.id, new.distributor, new.sku, new.retail_price, new.foc_date, new.release_date
    where exists (select 1 from public.distributors d where d.key = new.distributor)
    on conflict (distributor, stock_code) do nothing;
    return new;
  end if;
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

-- For the match below by the code a shop's own title remembers.
create index items_uncataloged_home_idx on public.items (home_distributor, home_sku, id) where catalog_id is null and home_sku is not null;

-- The body from 20270503000000_catalog_apply_facts.sql, plus home_*, catalog_category, the match by home_*, and the
-- rule's switch (v_rule, v_kept). A title the catalog has marked Canceled or brings back follows as before.
create or replace function public.catalog_apply(p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  r          record;
  v_id       bigint;
  v_today    date := public.shop_today();
  v_start    date := public.shop_today() - extract(dow from public.shop_today())::int;  -- this week's Sunday
  v_status   public.item_status;
  v_ins      int := 0;
  v_upd      int := 0;
  v_same     int := 0;
  v_fail     int := 0;
  v_error    text;
  v_switch   boolean;
  v_found    boolean;
  v_rule     boolean := coalesce((select enabled from public.distributor_rule where id = 1), false); -- read, never locked
  v_used     boolean := coalesce((select changed_at is not null from public.distributor_rule where id = 1), false); -- the shop has used the switch
  v_kept     boolean;  -- the title keeps its distributor and code: rule on, or on order from where the rule moved it
  v_apart    boolean;  -- v_kept: the title is ordered from a distributor this row isn't about
  v_keep     boolean;  -- v_kept: the title's own listing brings its price and dates, not this row
  v_own      date;     -- the title's release date
  v_listed   date;     -- its listing's
  v_release  date;     -- the one the status follows
begin
  for r in
    select * from jsonb_to_recordset(p_rows) as x(
      id bigint, title text, issue_number text, variant text, publisher text, retail_price numeric,
      foc_date date, release_date date, upc text, isbn text, creators text, mature boolean, description text,
      cover_url text, cover_thumb_url text, distributor text, sku text, badges text[], category_slug text, status text,
      publisher_name text, imprint_name text, page_count int, media_rating text, adult boolean, primary_format_type text,
      series_type text, series_frequency text, max_issue int)
  loop
    begin
      v_id := null;
      select id into v_id from public.items where catalog_id = r.id;
      if v_id is null and r.sku is not null then
        select id into v_id from public.items where catalog_id is null and distributor = r.distributor and sku = r.sku;
      end if;
      -- The shop's own title, moved off this code by the rule. Never by a listing, which also stays when staff correct a code.
      if v_id is null and r.sku is not null then
        select id into v_id from public.items
        where catalog_id is null and home_distributor = r.distributor and home_sku = r.sku and distributor is distinct from home_distributor
        order by id limit 1;
      end if;
      if v_id is null and r.upc is not null then
        select id into v_id from public.items where catalog_id is null and upc = r.upc;
      end if;
      if v_id is null and r.isbn is not null then
        select id into v_id from public.items where catalog_id is null and isbn = r.isbn order by id limit 1;
      end if;

      v_release := r.release_date;
      if v_id is not null then
        -- The catalog moved this title to another distributor (Lunar taking over a DC title PRH listed first): the
        -- shop's copy follows, unless another of its titles already has that distributor and SKU. A kept title doesn't:
        -- apply_order_choices decides, and only a title without a distributor or code takes the row's. With the rule off
        -- again, a title is kept while it's on order from another distributor than its home, before and after this row.
        select k.kept, r.sku is not null and i.sku is not null and i.distributor is distinct from r.distributor
               and not exists (select 1 from public.items o where o.distributor = r.distributor and o.sku = r.sku and o.id <> i.id)
               and (not k.kept or i.distributor is null),
               -- The row's distributor is another real one; or the row names none (Other, or no code) and the title is on a
               -- listing of the catalog's. A code only the shop knows has nothing else to bring its dates.
               k.kept and i.sku is not null and coalesce(i.distributor <> 'other', false) and case
                 when r.sku is null or coalesce(r.distributor, 'other') = 'other' then exists (
                   select 1 from public.item_listings l
                   where l.item_id = i.id and l.distributor = i.distributor and l.stock_code = i.sku and l.from_catalog)
                 else i.distributor <> r.distributor end,
               i.release_date
          into v_kept, v_switch, v_apart, v_own
          from public.items i
          cross join lateral (
            select v_rule or (v_used and coalesce(
                     i.home_distributor <> i.distributor
                     and (r.distributor is null or r.sku is null or r.distributor <> i.distributor)
                     and public._title_locked(i.id), false)) as kept) k
          where i.id = v_id
          for no key update of i; -- decided from the title as it stays until the update; a customer's reservation doesn't wait for it
        -- On exactly the row's code, with the listing on this title: catalog_apply_listings brings what changed, so a
        -- price or date the shop typed stays. Looked up before the update, whose trigger may add the listing.
        v_keep := v_apart;
        if v_kept and not v_apart then
          select l.on_sale_date into v_listed
          from public.items i join public.item_listings l on l.item_id = i.id and l.distributor = i.distributor and l.stock_code = i.sku
          where i.id = v_id and i.distributor = r.distributor and i.sku = r.sku;
          v_keep := found;
        end if;
        -- The date the status follows is the one the title keeps: its own, unless its listing is about to bring the row's.
        -- A row without a date brings none, so a title keeping its own date follows that.
        if v_apart or (v_keep and (r.release_date is null or v_listed is not distinct from r.release_date)) then v_release := v_own; end if;
      end if;

      -- The status a first import gives (js/import/apply.js initialStatus).
      v_status := case
        when v_release is null or v_release >= v_start + 7 then 'pre_order'
        when v_release > v_today then 'new_this_wednesday'
        when v_release >= v_start then 'just_arrived'
        else 'available' end;

      if v_id is not null then
        update public.items i set
          catalog_id = r.id,
          title = r.title, issue_number = r.issue_number, variant = r.variant, publisher = r.publisher,
          retail_price = case when v_keep then i.retail_price else r.retail_price end,
          foc_date = case when v_keep then i.foc_date else r.foc_date end,
          release_date = case when v_keep then i.release_date else r.release_date end,
          isbn = r.isbn, creators = r.creators, mature = coalesce(r.mature, false), description = r.description,
          -- A shop's own cover stays if the catalog has none.
          cover_url = coalesce(r.cover_url, i.cover_url),
          cover_thumb_url = case when r.cover_url is not null then r.cover_thumb_url else i.cover_thumb_url end,
          -- UPC and SKU are unique per shop: only take the catalog's when no other title has it.
          upc = case when r.upc is null or exists (select 1 from public.items o where o.upc = r.upc and o.id <> i.id) then i.upc else r.upc end,
          distributor = case when v_switch or (i.sku is null and r.sku is not null
            and not exists (select 1 from public.items o where o.distributor = r.distributor and o.sku = r.sku and o.id <> i.id))
            then r.distributor else i.distributor end,
          sku = case when v_switch or (i.sku is null and r.sku is not null
            and not exists (select 1 from public.items o where o.distributor = r.distributor and o.sku = r.sku and o.id <> i.id))
            then r.sku else i.sku end,
          -- What the title has while the rule is off. A row with no distributor or code says nothing about it.
          home_distributor = case when r.distributor is not null and r.sku is not null then r.distributor else i.home_distributor end,
          home_sku = case when r.distributor is not null and r.sku is not null then r.sku else i.home_sku end,
          catalog_category = r.category_slug,
          -- A catalog without a fact never clears the shop's own.
          publisher_name = coalesce(r.publisher_name, i.publisher_name),
          imprint_name = coalesce(r.imprint_name, i.imprint_name),
          page_count = coalesce(r.page_count, i.page_count),
          media_rating = coalesce(r.media_rating, i.media_rating),
          adult = coalesce(r.adult, i.adult),
          primary_format_type = coalesce(r.primary_format_type, i.primary_format_type),
          series_type = coalesce(r.series_type, i.series_type),
          series_frequency = coalesce(r.series_frequency, i.series_frequency),
          max_issue = coalesce(r.max_issue, i.max_issue)
        where i.id = v_id
          and (v_switch or (i.catalog_id, i.title, i.issue_number, i.variant, i.publisher, i.retail_price, i.foc_date, i.release_date,
               i.isbn, i.creators, i.mature, i.description, i.cover_url, i.upc,
               i.publisher_name, i.imprint_name, i.page_count, i.media_rating, i.adult, i.primary_format_type, i.series_type,
               i.series_frequency, i.max_issue, i.home_distributor, i.home_sku, i.catalog_category)
          is distinct from
              (r.id, r.title, r.issue_number, r.variant, r.publisher,
               case when v_keep then i.retail_price else r.retail_price end, case when v_keep then i.foc_date else r.foc_date end,
               case when v_keep then i.release_date else r.release_date end,
               r.isbn, r.creators, coalesce(r.mature, false), r.description, coalesce(r.cover_url, i.cover_url), coalesce(r.upc, i.upc),
               coalesce(r.publisher_name, i.publisher_name), coalesce(r.imprint_name, i.imprint_name), coalesce(r.page_count, i.page_count),
               coalesce(r.media_rating, i.media_rating), coalesce(r.adult, i.adult), coalesce(r.primary_format_type, i.primary_format_type),
               coalesce(r.series_type, i.series_type), coalesce(r.series_frequency, i.series_frequency), coalesce(r.max_issue, i.max_issue),
               case when r.distributor is not null and r.sku is not null then r.distributor else i.home_distributor end,
               case when r.distributor is not null and r.sku is not null then r.sku else i.home_sku end, r.category_slug));
        v_found := found;
        -- The catalog's own listing, for the rule to choose from (a new title's comes from items_mirror_listing).
        if v_kept and r.sku is not null then
          insert into public.item_listings (item_id, distributor, stock_code, price_usd, foc_date, on_sale_date, from_catalog)
          select v_id, r.distributor, r.sku, r.retail_price, r.foc_date, r.release_date, true
          where exists (select 1 from public.distributors d where d.key = r.distributor)
          on conflict (distributor, stock_code) do nothing;
          v_found := v_found or found;
        end if;
        if r.status = 'canceled' then
          update public.items i set status = 'canceled', catalog_canceled = true where i.id = v_id and not i.catalog_canceled;
          v_found := v_found or found;
        elsif r.status is not null then
          update public.items i set
            catalog_canceled = false,
            status = case when i.status = 'canceled' then v_status else i.status end,
            arrived_on = case when i.status = 'canceled' and v_status in ('just_arrived', 'available') then v_release else i.arrived_on end
          where i.id = v_id and i.catalog_canceled;
          v_found := v_found or found;
        end if;
        if v_found then v_upd := v_upd + 1; else v_same := v_same + 1; end if;
      else
        v_status := case when r.status = 'canceled' then 'canceled' else v_status end;
        insert into public.items (
          catalog_id, title, issue_number, variant, publisher, retail_price, foc_date, release_date, isbn, creators, mature,
          description, cover_url, cover_thumb_url, badges, category_id, status, arrived_on, upc, distributor, sku, catalog_canceled,
          publisher_name, imprint_name, page_count, media_rating, adult, primary_format_type, series_type, series_frequency, max_issue,
          home_distributor, home_sku, catalog_category)
        values (
          r.id, r.title, r.issue_number, r.variant, r.publisher, r.retail_price, r.foc_date, r.release_date, r.isbn, r.creators,
          coalesce(r.mature, false), r.description, r.cover_url, r.cover_thumb_url, coalesce(r.badges, '{}'),
          (select c.id from public.categories c where c.slug = r.category_slug),
          v_status, case when v_status in ('just_arrived', 'available') then r.release_date end,
          case when exists (select 1 from public.items o where o.upc = r.upc) then null else r.upc end,
          case when exists (select 1 from public.items o where o.distributor = r.distributor and o.sku = r.sku) then null else r.distributor end,
          case when exists (select 1 from public.items o where o.distributor = r.distributor and o.sku = r.sku) then null else r.sku end,
          v_status = 'canceled',
          r.publisher_name, r.imprint_name, r.page_count, r.media_rating, r.adult, r.primary_format_type, r.series_type,
          r.series_frequency, r.max_issue,
          case when r.sku is not null then r.distributor end, case when r.distributor is not null then r.sku end, r.category_slug);
        v_ins := v_ins + 1;
      end if;
    exception when others then
      v_fail := v_fail + 1;
      v_error := coalesce(v_error, format('catalog title %s: %s', r.id, sqlerrm));
    end;
  end loop;
  return jsonb_build_object('inserted', v_ins, 'updated', v_upd, 'unchanged', v_same, 'failed', v_fail, 'error', v_error);
end;
$$;

revoke execute on function public.catalog_apply(jsonb) from public, anon, authenticated;
grant execute on function public.catalog_apply(jsonb) to service_role;

-- As in 20270501000000_catalog_apply_listings.sql, plus three things:
--   * A code held by another title from the catalog moves to the title this row names, unless copies of the holder are on
--     order (_title_locked). One held by a shop's own title still stays.
--   * Every listing it adds or updates is marked from_catalog. Marking alone never writes the title.
--   * Switch on, and the title is ordered under this listing's code: each of price, cutoff and release date that differs
--     between the stored listing and the row goes to the title too. As in apply_order_choices, a price or release date the
--     row doesn't have leaves the title's, and a missing cutoff clears it. With the switch off, the same for a title that
--     catalog_apply keeps where the rule moved it because it's on order.
create or replace function public.catalog_apply_listings(p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  r       record;
  l       public.item_listings;
  v_item  bigint;
  v_ins   int := 0;
  v_upd   int := 0;
  v_same  int := 0;
  v_fail  int := 0;
  v_error text;
  v_rule  boolean := coalesce((select enabled from public.distributor_rule where id = 1), false); -- read, never locked
  v_used  boolean := coalesce((select changed_at is not null from public.distributor_rule where id = 1), false);
begin
  for r in
    select * from jsonb_to_recordset(p_rows) as x(
      item_id bigint, distributor text, stock_code text, full_title text, price_usd numeric, initial_order_date date,
      foc_date date, on_sale_date date, sales_status_code text, withdrawn_on date)
  loop
    begin
      select i.id into v_item from public.items i where i.catalog_id = r.item_id;
      if v_item is null then
        v_same := v_same + 1;
        continue;
      end if;
      select * into l from public.item_listings where distributor = r.distributor and stock_code = r.stock_code;
      if found then
        if l.item_id <> v_item
           and (exists (select 1 from public.items o where o.id = l.item_id and o.catalog_id is null) or public._title_locked(l.item_id)) then
          v_same := v_same + 1;
        else
          -- Only what the catalog changed, so the rest stays as the shop typed it. The title before its listing, the order
          -- a title's own save takes them in.
          if v_rule or v_used then
            update public.items i set
              retail_price = case when l.price_usd is distinct from r.price_usd then coalesce(r.price_usd, i.retail_price) else i.retail_price end,
              foc_date = case when l.foc_date is distinct from r.foc_date then r.foc_date else i.foc_date end,
              release_date = case when l.on_sale_date is distinct from r.on_sale_date then coalesce(r.on_sale_date, i.release_date) else i.release_date end
            where i.id = v_item and i.distributor = r.distributor and i.sku = r.stock_code
              and (v_rule or (i.home_distributor <> i.distributor and public._title_locked(i.id)))
              and ((l.price_usd is distinct from r.price_usd and i.retail_price is distinct from coalesce(r.price_usd, i.retail_price))
                or (l.foc_date is distinct from r.foc_date and i.foc_date is distinct from r.foc_date)
                or (l.on_sale_date is distinct from r.on_sale_date and i.release_date is distinct from coalesce(r.on_sale_date, i.release_date)));
          end if;
          update public.item_listings set
            item_id = v_item, full_title = r.full_title, price_usd = r.price_usd, initial_order_date = r.initial_order_date, foc_date = r.foc_date,
            on_sale_date = r.on_sale_date, sales_status_code = r.sales_status_code, withdrawn_on = r.withdrawn_on,
            from_catalog = true
          where id = l.id
            and (item_id, full_title, price_usd, initial_order_date, foc_date, on_sale_date, sales_status_code, withdrawn_on, from_catalog)
                is distinct from (v_item, r.full_title, r.price_usd, r.initial_order_date, r.foc_date, r.on_sale_date, r.sales_status_code, r.withdrawn_on, true);
          if found then v_upd := v_upd + 1; else v_same := v_same + 1; end if;
        end if;
      else
        insert into public.item_listings (item_id, distributor, stock_code, full_title, price_usd, initial_order_date, foc_date,
                                          on_sale_date, sales_status_code, withdrawn_on, from_catalog)
        values (v_item, r.distributor, r.stock_code, r.full_title, r.price_usd, r.initial_order_date, r.foc_date,
                r.on_sale_date, r.sales_status_code, r.withdrawn_on, true);
        v_ins := v_ins + 1;
      end if;
    exception when others then
      v_fail := v_fail + 1;
      v_error := coalesce(v_error, format('listing %s %s: %s', r.distributor, r.stock_code, sqlerrm));
    end;
  end loop;
  return jsonb_build_object('inserted', v_ins, 'updated', v_upd, 'unchanged', v_same, 'failed', v_fail, 'error', v_error);
end;
$$;
revoke execute on function public.catalog_apply_listings(jsonb) from public, anon, authenticated;
grant execute on function public.catalog_apply_listings(jsonb) to service_role;

-- The catalog's distributors and publisher defaults, for the rule. Like the other catalog_apply_* functions: a bad row is
-- counted and the rest go on, the same rows again write nothing, and nothing is ever deleted.
create function public.catalog_apply_distributors(p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  r       record;
  v_ins   int := 0;
  v_upd   int := 0;
  v_same  int := 0;
  v_fail  int := 0;
  v_error text;
begin
  for r in
    select * from jsonb_to_recordset(p_rows) as x(key text, name text, status text, closed_on date, default_rank int)
  loop
    begin
      if exists (select 1 from public.distributors d where d.key = r.key) then
        update public.distributors d set name = r.name, status = r.status, closed_on = r.closed_on, default_rank = r.default_rank
        where d.key = r.key
          and (d.name, d.status, d.closed_on, d.default_rank) is distinct from (r.name, r.status, r.closed_on, r.default_rank);
        if found then v_upd := v_upd + 1; else v_same := v_same + 1; end if;
      else
        insert into public.distributors (key, name, status, closed_on, default_rank)
        values (r.key, r.name, r.status, r.closed_on, r.default_rank);
        v_ins := v_ins + 1;
      end if;
    exception when others then
      v_fail := v_fail + 1;
      v_error := coalesce(v_error, format('distributor %s: %s', r.key, sqlerrm));
    end;
  end loop;
  return jsonb_build_object('inserted', v_ins, 'updated', v_upd, 'unchanged', v_same, 'failed', v_fail, 'error', v_error);
end;
$$;
revoke execute on function public.catalog_apply_distributors(jsonb) from public, anon, authenticated;
grant execute on function public.catalog_apply_distributors(jsonb) to service_role;

-- A null distributor is a default the catalog took away. The row's id is the catalog's own and isn't used.
create function public.catalog_apply_publisher_defaults(p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  r       record;
  v_ins   int := 0;
  v_upd   int := 0;
  v_same  int := 0;
  v_fail  int := 0;
  v_error text;
begin
  for r in
    select * from jsonb_to_recordset(p_rows) as x(publisher_key text, format text, distributor text)
  loop
    begin
      if exists (select 1 from public.distributor_publisher_defaults d where d.publisher_key = r.publisher_key and d.format = r.format) then
        update public.distributor_publisher_defaults d set distributor = r.distributor
        where d.publisher_key = r.publisher_key and d.format = r.format
          and d.distributor is distinct from r.distributor;
        if found then v_upd := v_upd + 1; else v_same := v_same + 1; end if;
      else
        insert into public.distributor_publisher_defaults (publisher_key, format, distributor)
        values (r.publisher_key, r.format, r.distributor);
        v_ins := v_ins + 1;
      end if;
    exception when others then
      v_fail := v_fail + 1;
      v_error := coalesce(v_error, format('publisher default %s %s: %s', r.publisher_key, r.format, sqlerrm));
    end;
  end loop;
  return jsonb_build_object('inserted', v_ins, 'updated', v_upd, 'unchanged', v_same, 'failed', v_fail, 'error', v_error);
end;
$$;
revoke execute on function public.catalog_apply_publisher_defaults(jsonb) from public, anon, authenticated;
grant execute on function public.catalog_apply_publisher_defaults(jsonb) to service_role;

-- As in 20270501000000_catalog_apply_listings.sql, plus the two new lists' positions.
create or replace function public.catalog_sync_state_restart()
returns trigger
language plpgsql security definer set search_path = public
as $$
begin
  new.list_cursors := coalesce(new.list_cursors, '{}'::jsonb) - 'listings' - 'distributors' - 'publisher_defaults';
  delete from public.item_listings l where not exists (select 1 from public.items i where i.id = l.item_id);
  perform public.fill_item_listings();
  return new;
end;
$$;
revoke execute on function public.catalog_sync_state_restart() from public, anon, authenticated;

-- Every shop reads the catalog's listings again from the start, so they are marked and match before its switch goes on: until now a shop's
-- own edits were mirrored onto them. The position in titles stays (cursor_at is not touched).
update public.catalog_sync_state set list_cursors = list_cursors - 'listings' where list_cursors ? 'listings';
