-- The hourly PRH update follows PRH's listings, not only PRH's titles (prh-sync, 20270220000000_prh_sync.sql).
--
-- A title Lunar sells can also be listed by PRH. Its PRH listing is looked up too, and what PRH says about dates and
-- price goes to that listing (item_listings, 20270428000000_item_listings.sql), not to the title. For a PRH title
-- nothing changes: the update writes items and the items_mirror_listing trigger copies price and dates to the listing.
--
-- This is a new function, prh_sync_titles, and prh_sync_batch stays as it is (PRH's own titles only). The old prh-sync
-- writes every row it gets to the title, so if it ever ran against the new list (between the database and function
-- deploys, or after a code revert) it would put PRH's dates and price on Lunar's titles.
--
-- Same windows and order as before. One row per title (its lowest PRH listing id), so the limit counts titles. For a
-- title that isn't PRH's, price, dates and code come from the PRH listing (a 978/979 13-digit code is an ISBN, any
-- other code a UPC), because Lunar's takeover may have replaced the title's own. Called only by prh-sync (service role).
create function public.prh_sync_titles(p_limit int)
returns table (id bigint, upc text, isbn text, description text, creators text, retail_price numeric,
               foc_date date, release_date date, title_is_prh boolean)
language sql stable security definer set search_path = public
as $$
  with candidates as (
    select distinct on (i.id)
           i.id,
           case when i.distributor = 'prh' then i.upc
                when l.stock_code ~ '^97[89][0-9]{10}$' then null else l.stock_code end as upc,
           case when i.distributor = 'prh' then i.isbn
                when l.stock_code ~ '^97[89][0-9]{10}$' then l.stock_code else null end as isbn,
           i.description, i.creators,
           case when i.distributor = 'prh' then i.retail_price else l.price_usd end as retail_price,
           case when i.distributor = 'prh' then i.foc_date else l.foc_date end as foc_date,
           case when i.distributor = 'prh' then i.release_date else l.on_sale_date end as release_date,
           i.distributor = 'prh' as title_is_prh
    from public.items i
    left join public.item_listings l
           on l.item_id = i.id and l.distributor = 'prh' and l.withdrawn_on is null
    where i.distributor = 'prh' or l.id is not null
    order by i.id, l.id
  )
  select c.id, c.upc, c.isbn, c.description, c.creators, c.retail_price, c.foc_date, c.release_date, c.title_is_prh
  from candidates c
  left join public.prh_titles p on p.item_id = c.id
  where (c.upc is not null or c.isbn is not null)
    and (c.release_date is null or c.release_date >= public.shop_today() - 60 or nullif(c.description, '') is null)
    and (p.checked_at is null or p.checked_at < now() - case
      when c.release_date is null or c.release_date >= public.shop_today() - 60 then interval '20 hours'
      else interval '30 days' end)
  order by p.checked_at nulls first, c.release_date desc nulls first, c.id
  limit p_limit;
$$;
revoke execute on function public.prh_sync_titles(int) from public, anon, authenticated;
grant execute on function public.prh_sync_titles(int) to service_role;
