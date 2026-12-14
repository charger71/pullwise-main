-- Distributor settings, step 2c, task 1 (docs/superpowers/plans/2026-12-14-distributor-settings-step-2c.md): what has to be right
-- before an owner can change which distributors the shop orders from.
--  * A title that only changes order_state keeps its updated_at. Turning a distributor off and on again changes thousands of
--    titles, and the home page's newest shelves and the admin's Titles list are sorted by it.
--  * A new title from the hourly copy starts in the state the shop's setting for its distributor gives it, or
--    orderable if it has no listing of its own. Until now every new title was orderable until the rule ran after the copy.
-- The copy and apply_order_choices both take a distributor's state from _distributor_state, so they can't disagree.

-- Titles first, as a save takes them.
do $$ begin lock table public.items in access exclusive mode; end $$;

-- The state of a title that is ordered from this distributor, whatever other distributors list it.
create function public._distributor_state(p_distributor text)
returns text
language sql stable set search_path = public
as $$
  select case
    when p_distributor is null or p_distributor = 'other' then 'order'
    when exists (select 1 from public.distributors d where d.key = p_distributor and d.status = 'active')
         and coalesce((select s.mode from public.shop_distributors s where s.distributor = p_distributor), 'order') = 'order' then 'order'
    when (select s.mode from public.shop_distributors s where s.distributor = p_distributor) = 'hide' then 'hide'
    else 'ask' end;
$$;
revoke execute on function public._distributor_state(text) from public, anon, authenticated;

-- updated_at moves on every write except one that changes the state and none of what moves with a title's distributor. The columns
-- are named because whole rows can't be compared here: generated columns are still empty in a before trigger.
create function public.items_touch_updated_at()
returns trigger
language plpgsql set search_path = public
as $$
begin
  if new.order_state is distinct from old.order_state
     and (new.distributor, new.sku, new.retail_price, new.foc_date, new.release_date)
         is not distinct from (old.distributor, old.sku, old.retail_price, old.foc_date, old.release_date) then
    return new;
  end if;
  new.updated_at := now();
  return new;
end;
$$;
revoke execute on function public.items_touch_updated_at() from public, anon, authenticated;
create or replace trigger items_touch before update on public.items for each row execute function public.items_touch_updated_at();

-- As in 20270505000000_order_choices.sql, with _distributor_state for a title that has to stay.
create or replace function public.apply_order_choices(p_items bigint[] default null)
returns int
language plpgsql security definer set search_path = public
as $$
declare
  n int;
begin
  -- One at a time, and never while an order is being marked (_order_rule_hold). Everything is read in the statement after
  -- this one, so it sees what whoever held the row did. Take this row before any title or reservation, never after.
  perform 1 from public.distributor_rule where id = 1 and enabled for update;
  if not found then return 0; end if;

  with m as materialized (
    select m.item_id, m.distributor, m.stock_code, m.differs and not m.locked as moves,
           i.status in ('pre_order', 'coming_soon', 'new_this_wednesday') as upcoming,
           -- A title that has to stay (locked or held) is orderable while the shop uses the distributor it is with, whatever
           -- the others say.
           case when not (m.held or coalesce(m.locked, false)) then m.order_state
                else public._distributor_state(i.distributor) end as order_state
    from public._order_moves(p_items) m
    join public.items i on i.id = m.item_id
    union all -- no listing the rule looks at: always orderable
    select i.id, null, null, false, false, 'order'
    from public.items i
    where i.order_state <> 'order' and (p_items is null or i.id = any (p_items))
      and not exists (select 1 from public.item_listings l where l.item_id = i.id and l.distributor <> 'other')
  ), moved as (
    update public.items i
    -- Home is the pair first seen. A title of the shop's own that leaves its home distributor records the pair it has now,
    -- as staff may have corrected the code since; a catalog title's home belongs to the catalog's row.
    set home_distributor = case when i.home_distributor is null then i.distributor else i.home_distributor end,
        home_sku = case when i.home_distributor is null or (i.catalog_id is null and i.distributor = i.home_distributor)
                        then i.sku else i.home_sku end,
        distributor = m.distributor,
        sku = m.stock_code,
        retail_price = case when m.upcoming then coalesce(l.price_usd, i.retail_price) else i.retail_price end,
        foc_date = case when m.upcoming then l.foc_date else i.foc_date end,
        release_date = case when m.upcoming then coalesce(l.on_sale_date, i.release_date) else i.release_date end,
        order_state = m.order_state
    from m
    join public.item_listings l on l.distributor = m.distributor and l.stock_code = m.stock_code
    where m.moves and i.id = m.item_id
    returning 1
  ), stated as ( -- its own statement part, so a title that only changes state doesn't fire the date and listing triggers
    update public.items i set order_state = m.order_state
    from m
    where not m.moves and i.id = m.item_id and i.order_state <> m.order_state
  )
  select count(*) into n from moved;
  return n;
end;
$$;
revoke execute on function public.apply_order_choices(bigint[]) from public, anon, authenticated;

-- As in 20270506000000_catalog_apply_rule.sql, plus a new title's order_state. It reads the switch and the settings without
-- locking them and never calls the rule: this holds titles, and the rule takes its own row first and titles second.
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
  v_from     text;     -- the distributor a new title is inserted with
  v_state    text;     -- and its order_state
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
        v_from := case when exists (select 1 from public.items o where o.distributor = r.distributor and o.sku = r.sku) then null else r.distributor end;
        -- As the rule sees it: a title without a listing of its own is always orderable. Looked up before the insert, whose
        -- trigger adds the listing: one that is there already is another title's.
        v_state := case
          when not v_rule or r.sku is null
            or exists (select 1 from public.item_listings l where l.distributor = v_from and l.stock_code = r.sku) then 'order'
          else public._distributor_state(v_from) end;
        insert into public.items (
          catalog_id, title, issue_number, variant, publisher, retail_price, foc_date, release_date, isbn, creators, mature,
          description, cover_url, cover_thumb_url, badges, category_id, status, arrived_on, upc, distributor, sku, catalog_canceled,
          publisher_name, imprint_name, page_count, media_rating, adult, primary_format_type, series_type, series_frequency, max_issue,
          home_distributor, home_sku, catalog_category, order_state)
        values (
          r.id, r.title, r.issue_number, r.variant, r.publisher, r.retail_price, r.foc_date, r.release_date, r.isbn, r.creators,
          coalesce(r.mature, false), r.description, r.cover_url, r.cover_thumb_url, coalesce(r.badges, '{}'),
          (select c.id from public.categories c where c.slug = r.category_slug),
          v_status, case when v_status in ('just_arrived', 'available') then r.release_date end,
          case when exists (select 1 from public.items o where o.upc = r.upc) then null else r.upc end,
          v_from,
          case when exists (select 1 from public.items o where o.distributor = r.distributor and o.sku = r.sku) then null else r.sku end,
          v_status = 'canceled',
          r.publisher_name, r.imprint_name, r.page_count, r.media_rating, r.adult, r.primary_format_type, r.series_type,
          r.series_frequency, r.max_issue,
          case when r.sku is not null then r.distributor end, case when r.distributor is not null then r.sku end, r.category_slug,
          v_state);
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
