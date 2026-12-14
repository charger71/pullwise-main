-- Distributor rule, step 2a, task 2 (docs/superpowers/plans/2026-12-13-distributor-rule-step-2a.md): which distributor each
-- title is ordered from, and the switch that puts the answer on the titles.
--
-- The chosen listing lives in the title's own fields (distributor, sku, retail_price, foc_date, release_date), so order
-- screens, exports, the storefront and the date triggers need no change:
--  * order_choices() works out the answer, whether or not the switch is on. It writes nothing.
--  * apply_order_choices() writes it onto titles while the switch is on. A title whose answer is what it already has is not
--    written at all, so a cutoff or price the shop typed stays.
--  * A title with copies on order never moves (_title_locked), nor one that would go to a cutoff that has passed (_order_moves).
--  * Everyone takes turns on the distributor_rule row: a run or the switch alone, marking an order together with other marking
--    (_order_rule_hold), so a title can't move while its order is being marked sent.
--  * set_order_rule() is the per-shop switch, order_rule_preview() what turning it on would move. Off puts titles back
--    to home_distributor / home_sku.
-- The switch starts off (20270504000000_distributor_choices.sql) and nothing here turns it on.

-- One key for every spelling and imprint of a publisher: "DC Comics" and "DC Black Label" are both dc.
create function public.publisher_key(p_name text)
returns text
language sql immutable set search_path = public
as $$
  select public.publisher_group(coalesce(public.publisher_family(public.publisher_group(p_name)), p_name));
$$;

-- The rule. One row per title with a listing from a distributor other than Other (null p_items: every title); a title without
-- one returns no row and is always orderable. Distributor and code are null when the shop can't order the title.
-- One pass over all listings: a lookup per title is several times slower. is_now comes before is_home on purpose, so a title
-- with two codes from the same distributor keeps the one it has.
create function public.order_choices(p_items bigint[] default null)
returns table (item_id bigint, distributor text, stock_code text, order_state text)
language sql stable set search_path = public
as $$
  with d as (   -- each distributor as this shop treats it
    select d.key, coalesce(s.mode, case when d.status = 'active' then 'order' else 'ask_in_store' end) as mode,
           d.status = 'active' and coalesce(s.mode, 'order') = 'order' as usable,
           coalesce(s.rank, d.default_rank) as rank, d.default_rank
    from public.distributors d left join public.shop_distributors s on s.distributor = d.key where d.key <> 'other'
  ), pc as (    -- publisher choices: the shop's where it has one, else the default
    select coalesce(s.publisher_key, p.publisher_key) as publisher_key, coalesce(s.format, p.format) as format,
           case when s.publisher_key is not null then s.distributor else p.distributor end as distributor,
           s.publisher_key is not null or p.distributor is not null as set_here
    from public.shop_publisher_choices s
    full join public.distributor_publisher_defaults p on p.publisher_key = s.publisher_key and p.format = s.format
  ), cand as (
    select l.item_id, l.id, l.distributor, l.stock_code, d.mode, d.rank, d.default_rank,
           d.usable and l.withdrawn_on is null as usable,
           i.distributor = l.distributor and i.sku = l.stock_code as is_now, l.stock_code = i.home_sku as is_home,
           i.publisher, coalesce(i.catalog_category, k.slug) in ('trades', 'omnibuses') as trades,
           min(l.distributor) over w <> max(l.distributor) over w as several
    from public.item_listings l join d on d.key = l.distributor join public.items i on i.id = l.item_id
    left join public.categories k on k.id = i.category_id
    where p_items is null or l.item_id = any (p_items)
    window w as (partition by l.item_id)
  ), keyed as (
    select c.*, case when several then public.publisher_key(c.publisher) end as pk from cand c
  ), picked as ( -- trades use their own row when there is one, else the issues row
    select k.*, case when k.trades and t.set_here then t.distributor else n.distributor end as wanted
    from keyed k
    left join pc t on t.publisher_key = k.pk and t.format = 'trades'
    left join pc n on n.publisher_key = k.pk and n.format = 'issues'
  ), st as (
    select item_id, case when bool_or(usable) then 'order' when bool_and(mode = 'hide') then 'hide' else 'ask' end as order_state
    from picked group by item_id
  )
  select distinct on (p.item_id) p.item_id, case when p.usable then p.distributor end,
         case when p.usable then p.stock_code end, st.order_state
  from picked p join st using (item_id)
  order by p.item_id, p.usable desc, (p.distributor = p.wanted) desc nulls last, p.rank nulls last,
           p.default_rank nulls last, p.distributor, p.is_now desc nulls last, p.is_home desc nulls last, p.id desc;
$$;
revoke execute on function public.order_choices(bigint[]) from public, anon, authenticated;

-- Copies of the title are on order, so it stays with its distributor: a customer's or the store's copies ordered, or, until
-- the title is out, copies in the latest order sent for any location (as _order_rows reads the Submitted number). A canceled
-- title keeps its lock: changing it back puts its lines on order again (20270423000000_canceled_titles.sql).
create function public._title_locked(p_item bigint)
returns boolean
language sql stable set search_path = public
as $$
  select exists (select 1 from public.reservations r where r.item_id = p_item
                   and (r.status in ('ordered', 'reordered') or (r.status = 'title_canceled' and r.status_before_cancel in ('ordered', 'reordered'))))
      or exists (select 1 from public.shop_order_lines s where s.item_id = p_item and s.status = 'ordered' and s.quantity > 0)
      or exists (select 1 from public.stock_reorders s where s.item_id = p_item and s.status = 'ordered')
      or (exists (select 1 from public.items i where i.id = p_item and i.status in ('pre_order', 'coming_soon', 'new_this_wednesday', 'canceled'))
          and exists (
            select 1 from (
              select distinct on (o.location_id) l.quantity
              from public.order_submission_lines l join public.order_submissions o on o.id = l.submission_id
              where l.item_id = p_item
              order by o.location_id, o.submitted_at desc, o.id desc
            ) t where t.quantity > 0));
$$;
revoke execute on function public._title_locked(bigint) from public, anon, authenticated;

-- The rule's answers next to what the titles hold, for apply_order_choices and order_rule_preview so they can't disagree.
-- differs: the rule gives another distributor or code, and the title can take it. held: it gives another pair, but the title
-- stays where it is: another title holds that pair, or its cutoff has passed (late). Both false: the title is already on its
-- pair, or the shop can't order it. locked: worked out only where it matters, for a title that differs or that the shop can't
-- order; null for the rest.
-- late: until a title is out, it doesn't move to a listing whose cutoff has passed while its own is later, or it has none, and
-- the shop can still order it from the distributor it is with. Its own cutoff is compared with the listing's, not with today,
-- or a title would change distributor on its own cutoff day, while staff are ordering it.
create function public._order_moves(p_items bigint[])
returns table (item_id bigint, distributor text, stock_code text, order_state text, differs boolean, held boolean, locked boolean)
language sql stable set search_path = public
as $$
  with c as materialized (
    select oc.item_id, oc.distributor, oc.stock_code, oc.order_state,
           oc.distributor is not null and (oc.distributor, oc.stock_code) is distinct from (i.distributor, i.sku) as other_pair,
           exists (select 1 from public.items o
                   where o.distributor = oc.distributor and o.sku = oc.stock_code and o.id <> i.id) as taken,
           i.status in ('pre_order', 'coming_soon', 'new_this_wednesday', 'canceled') as not_out, i.foc_date, i.distributor as with_now
    from public.order_choices(p_items) oc join public.items i on i.id = oc.item_id
  ), m as materialized (
    select c.*, c.other_pair and (c.taken or (c.not_out
             and exists (select 1 from public.item_listings l
                         where l.distributor = c.distributor and l.stock_code = c.stock_code
                           and l.foc_date <= (select public.reservations_close_through()) and (c.foc_date is null or c.foc_date > l.foc_date))
             and exists (select 1 from public.item_listings l join public.distributors d on d.key = l.distributor
                         left join public.shop_distributors s on s.distributor = d.key
                         where l.item_id = c.item_id and l.distributor = c.with_now and l.withdrawn_on is null
                           and d.key <> 'other' and d.status = 'active' and coalesce(s.mode, 'order') = 'order'))) as stays
    from c
  )
  select m.item_id, m.distributor, m.stock_code, m.order_state, m.other_pair and not m.stays, m.stays,
         case when (m.other_pair and not m.stays) or m.distributor is null then public._title_locked(m.item_id) end
  from m;
$$;
revoke execute on function public._order_moves(bigint[]) from public, anon, authenticated;

-- Puts the rule's answers on the titles (null p_items: every title). Returns the titles moved; 0 with the switch off.
-- Until a title is out it takes the listing's price, cutoff and release date with the code (no cutoff on the listing means
-- none on the title; a missing price or release date keeps the title's). Afterwards only distributor and code, for re-orders.
create function public.apply_order_choices(p_items bigint[] default null)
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
                when i.distributor is null or (d.status = 'active' and coalesce(s.mode, 'order') = 'order') then 'order'
                when s.mode = 'hide' then 'hide'
                else 'ask' end as order_state
    from public._order_moves(p_items) m
    join public.items i on i.id = m.item_id
    left join public.distributors d on d.key = i.distributor
    left join public.shop_distributors s on s.distributor = i.distributor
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

-- Works the choices out again: after the hourly copy (service role), and after staff import or change something.
create function public.refresh_order_choices()
returns jsonb
language plpgsql security definer set search_path = public
as $$
begin
  if not (public.is_staff() or auth.role() = 'service_role') then
    raise exception 'Staff only.' using errcode = '42501';
  end if;
  return jsonb_build_object('moved', public.apply_order_choices());
end;
$$;
revoke execute on function public.refresh_order_choices() from public, anon;
grant execute on function public.refresh_order_choices() to authenticated, service_role;

-- The switch. Returns the titles moved. On: needs titles from the catalog, so it can never go on in the catalog itself.
-- On again applies the choices again; off when it is already off does nothing. The shop's own titles forget their home once
-- they are back with it; one that had to stay keeps it.
-- Off: every title not on order whose distributor isn't its home one goes back, with the home listing's price and dates by
-- the same rules as apply_order_choices. A title still with its home distributor isn't touched, whatever its code.
create function public.set_order_rule(p_on boolean)
returns int
language plpgsql security definer set search_path = public
as $$
declare
  v_on boolean;
  n    int;
begin
  -- Takes its turn before deciding anything; see apply_order_choices.
  select enabled into v_on from public.distributor_rule where id = 1 for update;
  if p_on then
    if not exists (select 1 from public.items where catalog_id is not null) then
      raise exception 'This database has no catalog titles.' using errcode = 'P0001';
    end if;
    if not v_on then update public.distributor_rule set enabled = true, changed_at = now() where id = 1; end if;
    return public.apply_order_choices();
  end if;

  if not v_on then return 0; end if;
  update public.distributor_rule set enabled = p_on, changed_at = now() where id = 1; -- a null p_on fails here

  with b as materialized (
    select i.id, l.id as listing, l.price_usd, l.foc_date, l.on_sale_date,
           i.status in ('pre_order', 'coming_soon', 'new_this_wednesday') and l.id is not null as dated,
           -- Two titles can remember the same pair; only one can have it.
           row_number() over (partition by i.home_distributor, i.home_sku order by i.catalog_id is null, i.id) as nth
    from public.items i
    left join public.item_listings l on l.item_id = i.id and l.distributor = i.home_distributor and l.stock_code = i.home_sku
    where i.home_distributor is not null and i.distributor is distinct from i.home_distributor
      and not exists (select 1 from public.items o
                      where o.distributor = i.home_distributor and o.sku = i.home_sku and o.id <> i.id)
      and not public._title_locked(i.id)
  ), back as (
    update public.items i
    set distributor = i.home_distributor,
        sku = i.home_sku,
        retail_price = case when b.dated then coalesce(b.price_usd, i.retail_price) else i.retail_price end,
        foc_date = case when b.dated then b.foc_date else i.foc_date end,
        release_date = case when b.dated then coalesce(b.on_sale_date, i.release_date) else i.release_date end
    from b
    where i.id = b.id and (b.nth = 1 or i.home_sku is null)
    returning 1
  )
  select count(*) into n from back;

  update public.items set order_state = 'order' where order_state <> 'order';
  update public.items set home_distributor = null, home_sku = null
  where catalog_id is null and distributor = home_distributor;
  return n;
end;
$$;
revoke execute on function public.set_order_rule(boolean) from public, anon, authenticated;
grant execute on function public.set_order_rule(boolean) to service_role;

-- What turning the switch on would move. Locked titles are listed too: they would move if nothing were on order.
create function public.order_rule_preview()
returns table (title text, from_distributor text, from_code text, to_distributor text, to_code text, locked boolean)
language sql stable security definer set search_path = public
as $$
  select i.title || coalesce(' #' || nullif(i.issue_number, ''), '') || coalesce(' · ' || nullif(i.variant, ''), ''),
         i.distributor, i.sku, m.distributor, m.stock_code, m.locked
  from public._order_moves(null) m join public.items i on i.id = m.item_id
  where m.differs
  order by 1, i.id;
$$;
revoke execute on function public.order_rule_preview() from public, anon, authenticated;
grant execute on function public.order_rule_preview() to service_role;

-- ---------------------------------------------------------------------------------------------------------------------
-- Marking copies ordered takes its turn with the rule
-- ---------------------------------------------------------------------------------------------------------------------

-- Holds the rule still until the caller's transaction ends: a run or the switch waits for it, and it waits for them. Any
-- number of callers hold it together. Whatever records copies as ordered calls this first, before it reads a title or locks
-- anything, so the title it reads is the one the order is recorded for.
create function public._order_rule_hold()
returns void
language plpgsql set search_path = public
as $$
begin
  perform 1 from public.distributor_rule where id = 1 for share;
end;
$$;
revoke execute on function public._order_rule_hold() from public, anon, authenticated;

-- As in 20270403000000_shop_ordering.sql, plus the hold.
create or replace function public.staff_mark_ordered(p_foc date, p_distributor text, p_location bigint, p_lines jsonb)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  v_loc     bigint;
  v_sub     bigint;
  v_titles  int;
  v_copies  int;
  v_skipped int;
  v_changed int;
  v_ids     bigint[];
begin
  perform public._order_check(p_distributor, p_location, false);
  perform public._order_rule_hold();
  v_loc := public._order_location(p_location);
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then
    raise exception 'Nothing to mark ordered.' using errcode = 'P0001';
  end if;
  if exists (select 1 from jsonb_array_elements(p_lines) e
             where jsonb_typeof(e -> 'item_id') <> 'number' or jsonb_typeof(e -> 'quantity') <> 'number'
                or (e ->> 'quantity')::numeric not between 0 and 9999 or (e ->> 'quantity')::numeric <> trunc((e ->> 'quantity')::numeric)) then
    raise exception 'Each title needs a quantity between 0 and 9999.' using errcode = 'P0001';
  end if;

  drop table if exists pg_temp.mark_sent, pg_temp.mark_now;
  create temporary table pg_temp.mark_sent on commit drop as
    select (e ->> 'item_id')::bigint as item_id, max((e ->> 'quantity')::int) as quantity
    from jsonb_array_elements(p_lines) e
    group by 1;
  create temporary table pg_temp.mark_now on commit drop as
    select r.* from public._order_rows(p_foc, p_distributor, p_location) r
    where r.item_id in (select item_id from pg_temp.mark_sent);

  select count(*) into v_skipped from pg_temp.mark_sent s where not exists (select 1 from pg_temp.mark_now n where n.item_id = s.item_id);
  if v_skipped = (select count(*) from pg_temp.mark_sent) then
    raise exception 'None of those titles are in this cutoff any more. Refresh and export again.' using errcode = 'P0001';
  end if;

  insert into public.order_submissions (foc_date, distributor, location_id)
  values (p_foc, p_distributor, v_loc)
  returning id into v_sub;
  insert into public.order_submission_lines (submission_id, item_id, quantity, customer_copies, shop_copies, foc_date)
  select v_sub, n.item_id, s.quantity, n.customer_copies, n.shop_copies, n.foc_date
  from pg_temp.mark_now n join pg_temp.mark_sent s on s.item_id = n.item_id;

  -- Store copies: last issue's number becomes the title's own row; every open row becomes ordered.
  insert into public.shop_order_lines (item_id, location_id, quantity, status, ordered_at)
  select n.item_id, v_loc, n.shop_copies, 'ordered', now()
  from pg_temp.mark_now n
  where not n.shop_saved and n.shop_copies > 0
  on conflict (item_id, location_id) do nothing;
  update public.shop_order_lines l
  set status = 'ordered', ordered_at = now(), updated_by = auth.uid(), updated_at = now()
  from pg_temp.mark_now n
  where l.item_id = n.item_id and l.location_id = v_loc and l.status = 'open';

  -- Customer lines still open (the ones that count) become Ordered.
  select coalesce(array_agg(r.id), '{}') into v_ids
  from public.reservations r
  join pg_temp.mark_now n on n.item_id = r.item_id
  where r.location_id = v_loc and r.status = 'open' and not r.reorder;
  if cardinality(v_ids) > 0 then
    perform public.staff_set_line_status(v_ids, 'ordered', array['open']::public.reservation_status[]);
  end if;

  select count(*), coalesce(sum(s.quantity), 0) into v_titles, v_copies
  from pg_temp.mark_now n join pg_temp.mark_sent s on s.item_id = n.item_id;
  select count(*) into v_changed
  from public._order_rows(p_foc, p_distributor, p_location) r
  join pg_temp.mark_sent s on s.item_id = r.item_id
  where r.total <> s.quantity;

  return jsonb_build_object('submission_id', v_sub, 'titles', v_titles, 'copies', v_copies, 'skipped', v_skipped, 'changed', v_changed);
end;
$$;
revoke execute on function public.staff_mark_ordered(date, text, bigint, jsonb) from public, anon;
grant execute on function public.staff_mark_ordered(date, text, bigint, jsonb) to authenticated;

-- As in 20270403000000_shop_ordering.sql, plus the hold.
create or replace function public.staff_set_submitted(p_item_id bigint, p_quantity int, p_location bigint default null, p_note text default null)
returns setof public.order_row
language plpgsql security definer set search_path = public
as $$
declare
  item  public.items;
  v_loc bigint;
  v_sub bigint;
  v_now public.order_row;
begin
  if not public.is_staff() then
    raise exception 'Staff only.' using errcode = '42501';
  end if;
  perform public._order_rule_hold();
  if p_quantity is null or p_quantity < 0 or p_quantity > 9999 then
    raise exception 'Copies sent must be between 0 and 9999.' using errcode = 'P0001';
  end if;
  select * into item from public.items where id = p_item_id;
  if item.id is null then
    raise exception 'That title no longer exists.' using errcode = 'P0001';
  end if;
  v_loc := public._order_location(p_location);
  select * into v_now from public._order_rows(item.foc_date, coalesce(item.distributor, 'none'), v_loc) r where r.item_id = item.id;
  insert into public.order_submissions (foc_date, distributor, location_id, source, note)
  values (item.foc_date, coalesce(item.distributor, 'none'), v_loc, 'manual', nullif(trim(p_note), ''))
  returning id into v_sub;
  insert into public.order_submission_lines (submission_id, item_id, quantity, customer_copies, shop_copies, foc_date)
  values (v_sub, item.id, p_quantity, coalesce(v_now.customer_copies, 0), coalesce(v_now.shop_copies, 0), item.foc_date);
  return query select * from public._order_rows(item.foc_date, coalesce(item.distributor, 'none'), p_location) r where r.item_id = item.id;
end;
$$;
revoke execute on function public.staff_set_submitted(bigint, int, bigint, text) from public, anon;
grant execute on function public.staff_set_submitted(bigint, int, bigint, text) to authenticated;

-- As in 20270317000000_pickup_pause_manual.sql, plus the hold when lines become ordered or reordered.
create or replace function public.staff_set_line_status(p_ids bigint[], p_status public.reservation_status, p_from public.reservation_status[] default null)
returns int
language plpgsql security definer set search_path = public
as $$
declare
  v_n int;
begin
  if not public.is_staff() then raise exception 'Staff only.' using errcode = '42501'; end if;
  if p_status in ('ordered', 'reordered') then perform public._order_rule_hold(); end if;
  with old as (
    -- Locking re-checks the status against the latest row, so a line changed meanwhile is left alone.
    select r.id, r.status from public.reservations r
    where r.id = any (p_ids) and r.status <> p_status and (p_from is null or r.status = any (p_from))
      and not (p_status = 'ordered' and r.status = 'open' and not public._line_counts(r.order_id, r.item_id))
    order by r.id
    for update
  ), done as (
    update public.reservations r
    set status = p_status, arrived_on = case when p_status = 'arrived' then public.shop_today() else r.arrived_on end
    from old where r.id = old.id
    returning r.id, r.order_id, r.item_id, old.status as was
  ), logged as (
    insert into public.pull_list_log (customer_id, reservation_id, action, detail)
    select o.customer_id, d.id, 'status',
           i.title || coalesce(' #' || nullif(i.issue_number, ''), '') || coalesce(' · ' || nullif(i.variant, ''), '')
           || ': ' || public._line_status_label(d.was) || ' → ' || public._line_status_label(p_status)
    from done d
    join public.reservation_orders o on o.id = d.order_id
    join public.items i on i.id = d.item_id
    where o.customer_id is not null
  )
  select count(*) into v_n from done;
  return v_n;
end;
$$;
revoke execute on function public.staff_set_line_status(bigint[], public.reservation_status, public.reservation_status[]) from public, anon;
grant execute on function public.staff_set_line_status(bigint[], public.reservation_status, public.reservation_status[]) to authenticated;
