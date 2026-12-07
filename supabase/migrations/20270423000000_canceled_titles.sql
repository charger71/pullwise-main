-- Canceled titles (20270422000000_canceled_status.sql).
--
-- Marking a title Canceled keeps it on customers' pull lists, marked Canceled: its lines still to come (open, ordered,
-- reordered) become title_canceled, a status of its own, so every order total, export, email and "ready" job, which
-- name the statuses they count, leaves them out. The status each line had is kept, so changing the title back restores
-- it. Copies already in (Ready, Picked up) aren't touched.

alter table public.reservations add column status_before_cancel public.reservation_status;
-- Set while the master catalog says the title is canceled, so a shop that changes its own copy back isn't overruled.
alter table public.items add column catalog_canceled boolean not null default false;

create or replace function public._items_canceled()
returns trigger
language plpgsql security definer set search_path = public
as $$
declare
  v_name text := new.title || coalesce(' #' || nullif(new.issue_number, ''), '') || coalesce(' · ' || nullif(new.variant, ''), '');
begin
  if new.status = 'canceled' then
    with done as (
      update public.reservations r
      set status_before_cancel = r.status, status = 'title_canceled'
      where r.item_id = new.id and r.status in ('open', 'ordered', 'reordered')
      returning r.id, r.order_id, r.status_before_cancel as was
    )
    insert into public.pull_list_log (customer_id, reservation_id, action, detail)
    select o.customer_id, d.id, 'status', v_name || ': ' || public._line_status_label(d.was) || ' → ' || public._line_status_label('title_canceled')
    from done d join public.reservation_orders o on o.id = d.order_id
    where o.customer_id is not null;
  else
    with done as (
      update public.reservations r
      set status = coalesce(r.status_before_cancel, 'open'), status_before_cancel = null
      where r.item_id = new.id and r.status = 'title_canceled'
      returning r.id, r.order_id, r.status as now_is
    )
    insert into public.pull_list_log (customer_id, reservation_id, action, detail)
    select o.customer_id, d.id, 'status', v_name || ': ' || public._line_status_label('title_canceled') || ' → ' || public._line_status_label(d.now_is)
    from done d join public.reservation_orders o on o.id = d.order_id
    where o.customer_id is not null;
  end if;
  return null;
end;
$$;
revoke execute on function public._items_canceled() from public, anon, authenticated;

create trigger items_canceled after update of status on public.items
  for each row when ((old.status = 'canceled') is distinct from (new.status = 'canceled'))
  execute function public._items_canceled();

-- The history log's wording. As in 20270113000000_admin_audit_fixes.sql.
create or replace function public._line_status_label(s public.reservation_status)
returns text
language sql immutable set search_path = public
as $$
  select case s
    when 'open' then 'Open' when 'ordered' then 'Ordered' when 'reordered' then 'Reordered' when 'arrived' then 'Ready'
    when 'picked_up' then 'Picked up' when 'released' then 'Released to shelf' when 'not_ordered' then 'Not ordered'
    when 'title_canceled' then 'Title canceled' when 'cancelled' then 'Cancelled' else s::text end;
$$;

-- A line coming back with its title isn't a new one, so a paused customer gets it back too. As in 20270317000000_pickup_pause_manual.sql.
create or replace function public.reservations_pause_guard()
returns trigger
language plpgsql security definer set search_path = public
as $$
declare
  v_uid  uuid := auth.uid();
  v_via  text;
begin
  if new.status <> 'open' then
    return new;
  end if;
  if tg_op = 'UPDATE' and old.status = 'open' and new.quantity <= old.quantity then
    return new;
  end if;
  if tg_op = 'UPDATE' and old.status = 'title_canceled' then
    return new;
  end if;
  if public._paused_customer_for_order(new.order_id) is null then
    return new;
  end if;

  if new.source in ('series', 'artist') and (tg_op = 'INSERT' or old.status <> 'open') then
    return null;
  end if;
  v_via := case
    when v_uid is not null and public.is_staff() then 'staff'
    when v_uid is not null then 'customer'
    when coalesce(auth.role(), '') = 'anon' then 'guest'
    else 'system'
  end;
  if v_via = 'staff' then
    return new;
  end if;
  if v_via = 'system' then
    return null;
  end if;
  if v_via = 'guest' then
    raise exception 'We can’t take new pre-orders under these contact details right now. Please contact the shop.' using errcode = 'P0001';
  end if;
  raise exception 'Your pull list is on hold right now, so new titles can’t be added. Please contact the shop.' using errcode = 'P0001';
end;
$$;

-- Customers can't re-order a canceled title. As in 20270415000000_customer_reorders_trades_only.sql.
create or replace function public._reorderable(item public.items)
returns boolean
language sql stable security definer set search_path = public
as $$
  select item.id is not null and not item.hidden and item.status not in ('pre_order', 'canceled')
    and exists (select 1 from public.categories k where k.id = item.category_id and k.slug in ('trades', 'omnibuses'));
$$;

-- Neither can staff. As in 20270212000000_reorders.sql.
create or replace function public.staff_reorder(p_item_id bigint, p_quantity int, p_customer bigint default null, p_location bigint default null)
returns bigint
language plpgsql security definer set search_path = public
as $$
declare
  c    public.customers;
  item public.items;
  v_id bigint;
begin
  if not public.is_staff() then
    raise exception 'Staff only.' using errcode = '42501';
  end if;
  if p_quantity is null or p_quantity < 1 or p_quantity > 100 then
    raise exception 'Quantity must be between 1 and 100.' using errcode = 'P0001';
  end if;
  select * into item from public.items where id = p_item_id;
  if item.id is null then
    raise exception 'That title no longer exists.' using errcode = 'P0001';
  end if;
  if item.status = 'canceled' then
    raise exception 'That title is canceled. Change its status in Titles first.' using errcode = 'P0001';
  end if;
  if p_customer is null then
    insert into public.stock_reorders (item_id, quantity, location_id)
    values (item.id, p_quantity, coalesce(p_location, public.default_location_id()))
    returning id into v_id;
    return v_id;
  end if;
  select * into c from public.customers where id = p_customer;
  if c.id is null then
    raise exception 'That customer no longer exists.' using errcode = 'P0001';
  end if;
  return public._reorder_put(c, item, p_quantity, 'staff');
end;
$$;

-- Canceled titles leave Place Order, Store Order and every cutoff's totals; neither are they a "last issue". As in 20270404000000_shop_order_helps.sql.
create or replace function public._order_rows(p_foc date, p_distributor text, p_location bigint)
returns setof public.order_row
language sql stable set search_path = public
as $$
  with base as (
    select i.*
    from public.items i
    where i.foc_date is not distinct from p_foc and i.status <> 'canceled'
      and (p_distributor = 'all' or coalesce(i.distributor, 'none') = p_distributor)
      and (p_foc is not null
           or exists (select 1 from public.reservations r
                      where r.item_id = i.id and not r.reorder and r.status in ('open', 'ordered', 'arrived', 'picked_up')
                        and (p_location is null or r.location_id = p_location))
           or exists (select 1 from public.shop_order_lines s
                      where s.item_id = i.id and s.quantity > 0 and s.status <> 'cancelled'
                        and (p_location is null or s.location_id = p_location)))
  ),
  cust as (
    select r.item_id,
           sum(r.quantity) as copies,
           coalesce(sum(r.quantity) filter (where r.status = 'open'), 0) as open_copies,
           count(distinct r.order_id) as orders
    from public.reservations r
    join base b on b.id = r.item_id
    where not r.reorder
      and (p_location is null or r.location_id = p_location)
      and (r.status in ('ordered', 'arrived', 'picked_up') or (r.status = 'open' and public.counts_for_order(r)))
    group by r.item_id
  ),
  shop as (
    select s.item_id,
           sum(s.quantity) filter (where s.status <> 'cancelled') as qty,
           count(*) filter (where s.status <> 'cancelled') as rows_kept,
           case when bool_or(s.status = 'open') then 'open'
                when bool_or(s.status = 'ordered') then 'ordered'
                when bool_or(s.status = 'received') then 'received' end as status
    from public.shop_order_lines s
    join base b on b.id = s.item_id
    where p_location is null or s.location_id = p_location
    group by s.item_id
  ),
  -- What a title with no row of its own starts at: the series' standing number, else last issue's.
  pick as (
    select b.id,
           c.copies, c.open_copies, c.orders,
           s.qty, s.rows_kept, s.status,
           li.qty as li_qty, li.total as li_total, sq.qty as sq_qty,
           -- Once the cutoff has passed, a title with no row of its own had no store copies ordered: no default.
           case when coalesce(s.rows_kept, 0) > 0 then s.qty
                when b.foc_date < public.shop_today() then 0
                else coalesce(sq.qty, li.qty, 0) end as shop_copies
    from base b
    left join cust c on c.item_id = b.id
    left join shop s on s.item_id = b.id
    -- Last issue: the latest earlier title in the series with the same variant label, its own store rows and its
    -- customer copies (counted the same way as cust above).
    left join lateral (
      select (select sum(x.quantity) from public.shop_order_lines x
              where x.item_id = p.id and x.status <> 'cancelled' and (p_location is null or x.location_id = p_location)) as qty,
             (select coalesce(sum(x.quantity), 0) from public.shop_order_lines x
              where x.item_id = p.id and x.status <> 'cancelled' and (p_location is null or x.location_id = p_location))
             + (select coalesce(sum(r.quantity), 0) from public.reservations r
                where r.item_id = p.id and not r.reorder and (p_location is null or r.location_id = p_location)
                  and (r.status in ('ordered', 'arrived', 'picked_up') or (r.status = 'open' and public.counts_for_order(r)))) as total
      from public.items p
      where b.series_key is not null and b.foc_date is not null
        and p.series_key = b.series_key and p.variant is not distinct from b.variant and p.foc_date < b.foc_date and p.status <> 'canceled'
      order by p.foc_date desc, p.id desc
      limit 1
    ) li on true
    left join lateral (
      select sum(q.quantity) as qty
      from public.series_shop_qty q
      where b.series_key is not null and q.series_key = b.series_key and q.variant = coalesce(b.variant, '')
        and (p_location is null or q.location_id = p_location)
      having count(*) > 0
    ) sq on true
  )
  select b.id, b.title, b.issue_number, b.variant, b.publisher, k.slug::text, b.price::numeric, b.release_date, b.foc_date,
         b.distributor, b.sku, b.upc, b.isbn, b.hidden,
         coalesce(x.copies, 0)::int,
         coalesce(x.open_copies, 0)::int,
         coalesce(x.orders, 0)::int,
         x.shop_copies::int,
         coalesce(x.rows_kept, 0) > 0,
         x.status,
         x.li_qty::int,
         (coalesce(x.copies, 0) + x.shop_copies)::int,
         sb.qty::int,
         sb.at,
         sb.foc,
         coalesce(sb.qty is not null and sb.foc is distinct from b.foc_date, false),
         case when sb.qty is null then null else (coalesce(x.copies, 0) + x.shop_copies - sb.qty)::int end,
         x.li_total::int,
         x.sq_qty::int
  from base b
  join pick x on x.id = b.id
  left join public.categories k on k.id = b.category_id
  -- Submitted: the latest submission line for the title at each location, added up.
  left join lateral (
    select sum(t.quantity) as qty, max(t.submitted_at) as at,
           (array_agg(t.foc_date order by t.submitted_at desc))[1] as foc
    from (
      select distinct on (o.location_id) l.quantity, l.foc_date, o.submitted_at
      from public.order_submission_lines l
      join public.order_submissions o on o.id = l.submission_id
      where l.item_id = b.id and (p_location is null or o.location_id = p_location)
      order by o.location_id, o.submitted_at desc, o.id desc
    ) t
    having count(*) > 0
  ) sb on true
  order by b.title, substring(b.issue_number from '^[0-9]+(?:\.[0-9]+)?')::numeric nulls first, b.issue_number, b.variant nulls first, b.id;
$$;

-- A title the catalog marks Canceled is canceled in every shop, and comes back when the catalog changes it back (unless the shop already did). No other status carries over; a row with no status (an older catalog-sync) changes nothing. As in 20270412000000_catalog_follows_distributor.sql.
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
begin
  for r in
    select * from jsonb_to_recordset(p_rows) as x(
      id bigint, title text, issue_number text, variant text, publisher text, retail_price numeric,
      foc_date date, release_date date, upc text, isbn text, creators text, mature boolean, description text,
      cover_url text, cover_thumb_url text, distributor text, sku text, badges text[], category_slug text, status text)
  loop
    begin
      v_id := null;
      select id into v_id from public.items where catalog_id = r.id;
      if v_id is null and r.sku is not null then
        select id into v_id from public.items where catalog_id is null and distributor = r.distributor and sku = r.sku;
      end if;
      if v_id is null and r.upc is not null then
        select id into v_id from public.items where catalog_id is null and upc = r.upc;
      end if;
      if v_id is null and r.isbn is not null then
        select id into v_id from public.items where catalog_id is null and isbn = r.isbn order by id limit 1;
      end if;

      -- The status a first import gives (js/import/apply.js initialStatus).
      v_status := case
        when r.release_date is null or r.release_date >= v_start + 7 then 'pre_order'
        when r.release_date > v_today then 'new_this_wednesday'
        when r.release_date >= v_start then 'just_arrived'
        else 'available' end;

      if v_id is not null then
        -- The catalog moved this title to another distributor (Lunar taking over a DC title PRH listed first): the
        -- shop's copy follows, unless another of its titles already has that distributor and SKU.
        select r.sku is not null and i.sku is not null and i.distributor is distinct from r.distributor
               and not exists (select 1 from public.items o where o.distributor = r.distributor and o.sku = r.sku and o.id <> i.id)
          into v_switch
          from public.items i where i.id = v_id;
        update public.items i set
          catalog_id = r.id,
          title = r.title, issue_number = r.issue_number, variant = r.variant, publisher = r.publisher,
          retail_price = r.retail_price, foc_date = r.foc_date, release_date = r.release_date,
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
            then r.sku else i.sku end
        where i.id = v_id
          and (v_switch or (i.catalog_id, i.title, i.issue_number, i.variant, i.publisher, i.retail_price, i.foc_date, i.release_date,
               i.isbn, i.creators, i.mature, i.description, i.cover_url, i.upc)
          is distinct from
              (r.id, r.title, r.issue_number, r.variant, r.publisher, r.retail_price, r.foc_date, r.release_date,
               r.isbn, r.creators, coalesce(r.mature, false), r.description, coalesce(r.cover_url, i.cover_url), coalesce(r.upc, i.upc)));
        v_found := found;
        if r.status = 'canceled' then
          update public.items i set status = 'canceled', catalog_canceled = true where i.id = v_id and not i.catalog_canceled;
          v_found := v_found or found;
        elsif r.status is not null then
          update public.items i set
            catalog_canceled = false,
            status = case when i.status = 'canceled' then v_status else i.status end,
            arrived_on = case when i.status = 'canceled' and v_status in ('just_arrived', 'available') then r.release_date else i.arrived_on end
          where i.id = v_id and i.catalog_canceled;
          v_found := v_found or found;
        end if;
        if v_found then v_upd := v_upd + 1; else v_same := v_same + 1; end if;
      else
        v_status := case when r.status = 'canceled' then 'canceled' else v_status end;
        insert into public.items (
          catalog_id, title, issue_number, variant, publisher, retail_price, foc_date, release_date, isbn, creators, mature,
          description, cover_url, cover_thumb_url, badges, category_id, status, arrived_on, upc, distributor, sku, catalog_canceled)
        values (
          r.id, r.title, r.issue_number, r.variant, r.publisher, r.retail_price, r.foc_date, r.release_date, r.isbn, r.creators,
          coalesce(r.mature, false), r.description, r.cover_url, r.cover_thumb_url, coalesce(r.badges, '{}'),
          (select c.id from public.categories c where c.slug = r.category_slug),
          v_status, case when v_status in ('just_arrived', 'available') then r.release_date end,
          case when exists (select 1 from public.items o where o.upc = r.upc) then null else r.upc end,
          case when exists (select 1 from public.items o where o.distributor = r.distributor and o.sku = r.sku) then null else r.distributor end,
          case when exists (select 1 from public.items o where o.distributor = r.distributor and o.sku = r.sku) then null else r.sku end,
          v_status = 'canceled');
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

-- ---- Telling customers ------------------------------------------------------------------------------------------------
-- Each line says once, in the next weekly email and in an app notification, that its title was canceled. Both wait an
-- hour after canceled_at, so a status set by mistake and changed back tells nobody; a line that comes back and is
-- canceled again is told again.
alter table public.reservations
  add column canceled_at       timestamptz,
  add column cancel_emailed_at timestamptz,
  add column cancel_pushed_at  timestamptz;

-- Sending those notices isn't an edit either, and the dates follow the status. As in 20270209000000_push_reminders.sql.
create or replace function public.reservations_stamp()
returns trigger
language plpgsql set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
begin
  if tg_op = 'UPDATE' then
    if (new.arrival_notified_at is distinct from old.arrival_notified_at
        or new.arrival_pushed_at is distinct from old.arrival_pushed_at
        or new.pickup_reminders is distinct from old.pickup_reminders
        or new.cancel_emailed_at is distinct from old.cancel_emailed_at
        or new.cancel_pushed_at is distinct from old.cancel_pushed_at)
       and new.status = old.status and new.quantity = old.quantity then
      return new;
    end if;
    if new.status is distinct from old.status and new.status <> 'arrived' then
      new.arrival_notified_at := null;
      new.arrival_pushed_at := null;
      new.pickup_reminders := 0;
    end if;
    if (new.status = 'title_canceled') is distinct from (old.status = 'title_canceled') then
      new.canceled_at := case when new.status = 'title_canceled' then now() end;
      new.cancel_emailed_at := null;
      new.cancel_pushed_at := null;
    end if;
  end if;
  new.updated_at := now();
  new.updated_by := v_uid;
  new.updated_via := case
    when v_uid is not null and public.is_staff() then 'staff'
    when v_uid is not null then 'customer'
    when coalesce(auth.role(), '') = 'anon' then 'guest'
    else 'system'
  end;
  return new;
end;
$$;

-- Also when a reserved title was canceled (push-notify/messages.js CANCEL_WAIT_MS, CANCEL_STALE_MS). As in 20270210000000_stock_alerts.sql.
create or replace function public.push_notify_tick()
returns void
language plpgsql security definer set search_path = public, extensions
as $$
declare
  s       public.settings;
  v_hr    int;
  v_today date;
  v_url   text;
  v_key   text;
begin
  select * into s from public.settings where id = 1;
  if s.id is null then
    return;
  end if;
  v_hr := extract(hour from (now() at time zone coalesce(s.timezone, 'America/New_York')))::int;
  if v_hr < s.arrival_email_after_hour or v_hr >= s.arrival_email_before_hour then
    return;
  end if;
  v_today := public.shop_today();
  if not exists (
    select 1
    from public.reservations r
    join public.reservation_orders o on o.id = r.order_id
    join public.customers c on c.id = o.customer_id
    left join public.items i on i.id = r.item_id
    where exists (select 1 from public.push_subscriptions p where p.customer_id = c.id)
      and (
        (c.push_arrivals and r.status = 'arrived' and r.arrival_pushed_at is null)
        or (c.push_arrivals and r.status = 'title_canceled' and r.cancel_pushed_at is null
            and r.canceled_at between now() - interval '14 days' and now() - interval '1 hour')
        or (c.push_new_titles and r.status = 'open' and r.source in ('series', 'artist')
            and r.created_at > coalesce(c.new_titles_pushed_at, now() - interval '1 day'))
        -- a week waiting, or two days of the hold left (messages.js pickupDue)
        or (c.push_reminders and r.status = 'arrived' and r.arrived_on is not null
            and r.arrived_on + s.hold_days >= v_today
            and ((r.pickup_reminders < 1 and r.arrived_on <= v_today - 7)
                 or (r.pickup_reminders < 2 and r.arrived_on + s.hold_days <= v_today + 2)))
        -- tomorrow is the last day to change it
        or (c.push_reminders and r.status = 'open' and i.foc_date is not null
            and public.last_change_day(i.foc_date) = v_today + 1
            and c.cutoff_pushed_on is distinct from v_today + 1)
      )
  ) and not exists (
    -- a title someone asked about is in the shop now
    select 1
    from public.stock_alerts a
    join public.items i on i.id = a.item_id
    where i.status in ('new_this_wednesday', 'just_arrived', 'available', 'low_stock', 'sale', 'clearance')
      and exists (select 1 from public.push_subscriptions p where p.customer_id = a.customer_id)
  ) then
    return;
  end if;

  select decrypted_secret into v_url from vault.decrypted_secrets where name = 'weekly_email_url';
  select decrypted_secret into v_key from vault.decrypted_secrets where name = 'weekly_email_secret';
  if v_url is null or v_key is null then
    raise warning 'app notifications are waiting but the weekly_email_url / weekly_email_secret Vault secrets are missing';
    return;
  end if;

  perform net.http_post(
    url := regexp_replace(v_url, '/weekly-pull-list$', '/push-notify'),
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-secret', v_key),
    body := jsonb_build_object('mode', 'send'),
    timeout_milliseconds := 120000
  );
end;
$$;
