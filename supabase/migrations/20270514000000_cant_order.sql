-- Distributor settings, step 2c, task 3 (docs/superpowers/plans/2026-12-14-distributor-settings-step-2c.md): titles the shop can't
-- order leave the order screens, so nobody orders them by mistake, and Can't Order lists their reservations.
--  * A title waits (_order_waits) when the shop can't order it and no copies of it were sent to a distributor. One that was sent stays
--    on Place Order as before until it is out.
--  * A waiting title is never on Place Order (staff_order_rows with p_ordering_only), in the distributors' files built from those rows, or
--    in the figures of staff_order_cutoffs. So copies got another way and marked ordered by hand aren't asked for again, and no title
--    shows a change that Mark Ordered would skip.
--  * The full view (Store Order, Past Orders' totals) has a row for it only if something was ordered for it before. That row keeps what
--    was ordered, received and picked up, and what isn't ordered yet counts as 0, customers' and the store's.
--  * So every open copy that isn't a re-order is in one place: on the order screens, held back there (counts_for_order), or in
--    staff_cant_order(). Held copies of a waiting title are in Can't Order too.
--  * staff_title_listings() is Title Info's table: every distributor that lists a title, which one orders go to, and why.
-- With every title on order, all of it gives what it gave before.

-- The shop can't order the title, and nothing was sent that staff still follow on Place Order. Callers check order_state first, so
-- titles that can be ordered cost nothing; in plpgsql for speed, as _title_sent.
create function public._order_waits(i public.items)
returns boolean
language plpgsql stable set search_path = public
as $$
begin
  return i.order_state <> 'order' and not public._title_sent(i.id);
end;
$$;
revoke execute on function public._order_waits(public.items) from public, anon, authenticated;

-- As in 20270423000000_canceled_titles.sql, except for waiting titles: left out unless something was ever ordered for them, and then
-- without the copies that aren't ordered yet.
create or replace function public._order_rows(p_foc date, p_distributor text, p_location bigint)
returns setof public.order_row
language sql stable set search_path = public
as $$
  with found as (
    select i.*, case when i.order_state <> 'order' then public._order_waits(i) else false end as waits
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
  base as (
    select f.*
    from found f
    where not f.waits
       or exists (select 1 from public.order_submission_lines l join public.order_submissions o on o.id = l.submission_id
                  where l.item_id = f.id and (p_location is null or o.location_id = p_location))
       or exists (select 1 from public.reservations r
                  where r.item_id = f.id and not r.reorder and r.status in ('ordered', 'arrived', 'picked_up')
                    and (p_location is null or r.location_id = p_location))
       or exists (select 1 from public.shop_order_lines s
                  where s.item_id = f.id and s.quantity > 0 and s.status in ('ordered', 'received')
                    and (p_location is null or s.location_id = p_location))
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
      and not (b.waits and r.status = 'open')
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
    where (p_location is null or s.location_id = p_location)
      and not (b.waits and s.status = 'open')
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
                when b.waits or b.foc_date < public.shop_today() then 0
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
revoke execute on function public._order_rows(date, text, bigint) from public, anon, authenticated;

-- As in 20270403000000_shop_ordering.sql, except that p_ordering_only leaves waiting titles out, whatever was ordered for them before.
create or replace function public.staff_order_rows(p_foc date, p_distributor text, p_location bigint default null, p_ordering_only boolean default false)
returns setof public.order_row
language plpgsql stable security definer set search_path = public
as $$
begin
  perform public._order_check(p_distributor, p_location);
  return query
    select * from public._order_rows(p_foc, p_distributor, p_location) r
    where not p_ordering_only
       or ((r.total > 0 or r.submitted is not null)
           and not coalesce((select public._order_waits(i) from public.items i where i.id = r.item_id and i.order_state <> 'order'), false));
end;
$$;
revoke execute on function public.staff_order_rows(date, text, bigint, boolean) from public, anon;
grant execute on function public.staff_order_rows(date, text, bigint, boolean) to authenticated;

-- As in 20270403000000_shop_ordering.sql, except for waiting titles: every figure but all_titles leaves them out, so it is that of the
-- rows p_ordering_only gives, and their open copies don't keep a passed cutoff on the list. A cutoff without any row isn't listed.
create or replace function public.staff_order_cutoffs(p_distributor text, p_location bigint default null)
returns table (
  foc_date        date,
  titles          int,      -- titles with copies to order
  all_titles      int,      -- every title in the cutoff (Store Order)
  customer_copies int,
  shop_copies     int,
  total           int,
  cost            numeric,  -- total at cover price
  submitted_at    timestamptz,
  changed         int       -- titles whose total differs from what was sent
)
language plpgsql stable security definer set search_path = public
as $$
#variable_conflict use_column
declare
  v_today date := public.shop_today();
begin
  perform public._order_check(p_distributor, p_location);
  -- (the output columns share names with _order_rows' fields; every reference below is qualified)
  return query
    with focs as (
      select i.foc_date as f from public.items i
      where i.foc_date >= v_today and (p_distributor = 'all' or coalesce(i.distributor, 'none') = p_distributor)
      union
      select i.foc_date from public.reservations r join public.items i on i.id = r.item_id
      where r.status = 'open' and not r.reorder and (i.order_state = 'order' or not public._order_waits(i)) and (p_location is null or r.location_id = p_location)
        and (p_distributor = 'all' or coalesce(i.distributor, 'none') = p_distributor)
      union
      select i.foc_date from public.shop_order_lines s join public.items i on i.id = s.item_id
      where s.status = 'open' and s.quantity > 0 and (i.order_state = 'order' or not public._order_waits(i)) and (p_location is null or s.location_id = p_location)
        and (p_distributor = 'all' or coalesce(i.distributor, 'none') = p_distributor)
    )
    select f.f,
           (count(*) filter (where r.total > 0 and not r.waits))::int,
           count(r.item_id)::int,
           coalesce(sum(r.customer_copies) filter (where not r.waits), 0)::int,
           coalesce(sum(r.shop_copies) filter (where not r.waits), 0)::int,
           coalesce(sum(r.total) filter (where not r.waits), 0)::int,
           coalesce(sum(r.total * r.price) filter (where not r.waits), 0)::numeric,
           max(r.submitted_at) filter (where not r.waits),
           (count(*) filter (where r.change <> 0 and not r.waits))::int
    from focs f
    left join lateral (
      select o.*, coalesce((select public._order_waits(i) from public.items i where i.id = o.item_id and i.order_state <> 'order'), false) as waits
      from public._order_rows(f.f, p_distributor, p_location) o
    ) r on true
    group by f.f
    having count(r.item_id) > 0
    order by f.f nulls last;
end;
$$;
revoke execute on function public.staff_order_cutoffs(text, bigint) from public, anon;
grant execute on function public.staff_order_cutoffs(text, bigint) to authenticated;

-- As in 20270329000000_staff_line_summary.sql, except that open copies of waiting titles are no longer copies to order (open_copies,
-- by_foc). The money and the most reserved titles still have them.
create or replace function public.staff_line_summary(p_location bigint default null, p_overdue_before date default null)
returns jsonb
language plpgsql stable security definer set search_path = public
as $$
declare
  v_today date := public.shop_today();
  v_verify boolean := coalesce((select t.verification_enabled from public.trust_settings t where t.id = 1), false);
  v_out jsonb;
begin
  if not public.is_staff() then raise exception 'Staff only.' using errcode = '42501'; end if;

  with cant as materialized ( -- once per title with open lines, not per line
    select i.id, public._order_waits(i) as waits
    from public.items i
    where i.order_state <> 'order'
      and exists (select 1 from public.reservations r where r.item_id = i.id and r.status = 'open')
  ),
  lines as (
    select r.id, r.order_id, r.item_id, r.quantity, r.status, r.arrived_on, i.price, i.foc_date,
           case when r.status <> 'open' then true
                when r.item_id in (select c.id from cant c where c.waits) then false
                when o.customer_id is not null then
                  not exists (select 1 from public.customer_standing st
                              where st.customer_id = o.customer_id
                                and (st.account_state = 'unapproved'
                                     or (st.paused_at is not null and (i.foc_date is null or i.foc_date >= v_today))))
                  and not exists (select 1 from public.line_cap_flags f where f.reservation_id = r.id and f.status = 'over_cap')
                else
                  not v_verify
                  or exists (select 1 from public.guest_order_approvals g where g.order_id = o.id)
                  or exists (select 1 from public.customers c join public.customer_standing st on st.customer_id = c.id
                             where st.account_state in ('approved', 'proven') and st.paused_at is null
                               and ((o.email is not null and lower(c.email) = lower(o.email))
                                 or (o.phone_digits is not null and c.phone_digits = o.phone_digits)))
           end as counts
    from public.reservations r
    join public.reservation_orders o on o.id = r.order_id
    join public.items i on i.id = r.item_id
    where r.status in ('open', 'ordered', 'reordered', 'arrived')
      and (p_location is null or r.location_id = p_location)
  ),
  per_item as (
    select item_id, sum(quantity) as copies from lines group by item_id having sum(quantity) > 0
  ),
  top as (
    -- the 50 titles with most copies, plus any tied with the 50th (the screen breaks ties by name)
    select p.item_id, p.copies from per_item p
    where p.copies >= coalesce((select copies from per_item order by copies desc offset 49 limit 1), 0)
  )
  select jsonb_build_object(
    'open_copies',    coalesce((select sum(quantity) from lines where status = 'open' and counts), 0),
    'arrived_copies', coalesce((select sum(quantity) from lines where status = 'arrived'), 0),
    'arrived_orders', (select count(distinct order_id) from lines where status = 'arrived'),
    'overdue_lines',  (select count(*) from lines where status = 'arrived' and arrived_on < p_overdue_before),
    'by_foc', coalesce((select jsonb_agg(jsonb_build_object('foc_date', foc_date, 'copies', copies, 'orders', orders) order by foc_date)
                        from (select foc_date, sum(quantity) as copies, count(distinct order_id) as orders
                              from lines where status = 'open' and counts and foc_date >= v_today group by foc_date) f), '[]'),
    'top', coalesce((select jsonb_agg(jsonb_build_object(
                       'copies', t.copies,
                       'item', jsonb_build_object('id', i.id, 'title', i.title, 'issue_number', i.issue_number, 'variant', i.variant,
                                                  'publisher', i.publisher, 'price', i.price, 'foc_date', i.foc_date,
                                                  'release_date', i.release_date, 'cover_url', i.cover_url))
                       order by t.copies desc, t.item_id)
                     from top t join public.items i on i.id = t.item_id), '[]'),
    'money', jsonb_build_object(
      'ready',  coalesce((select sum(price * quantity) from lines where status = 'arrived' and price > 0), 0),
      'coming', coalesce((select sum(price * quantity) from lines where status <> 'arrived' and price > 0), 0),
      'unpriced_ids', coalesce((select jsonb_agg(id order by id) from lines where price is null or price <= 0), '[]'))
  ) into v_out;
  return v_out;
end;
$$;
revoke execute on function public.staff_line_summary(bigint, date) from public, anon;
grant execute on function public.staff_line_summary(bigint, date) to authenticated;

-- As in 20270505000000_order_choices.sql, except that a waiting title on a page left open is skipped like one that left the cutoff,
-- also when it still has a row.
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
    join public.items i on i.id = r.item_id
    where r.item_id in (select item_id from pg_temp.mark_sent) and (i.order_state = 'order' or not public._order_waits(i));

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
  join pg_temp.mark_now n on n.item_id = r.item_id
  where r.total <> s.quantity;

  return jsonb_build_object('submission_id', v_sub, 'titles', v_titles, 'copies', v_copies, 'skipped', v_skipped, 'changed', v_changed);
end;
$$;
revoke execute on function public.staff_mark_ordered(date, text, bigint, jsonb) from public, anon;
grant execute on function public.staff_mark_ordered(date, text, bigint, jsonb) to authenticated;

-- Can't Order: the open lines of waiting titles, and open re-orders of any title the shop can't order (those were never part of what was
-- sent). Copies held back for a paused or unapproved customer are in it. A customer counts once, and each guest order once, as in
-- distributor_off_preview. distributor is the one the title was ordered from.
create function public.staff_cant_order(p_location bigint default null)
returns table (
  item_id      bigint,
  title        text,
  issue_number text,
  variant      text,
  publisher    text,
  release_date date,
  foc_date     date,
  distributor  text,
  customers    int,
  copies       int,
  line_ids     bigint[]
)
language plpgsql stable security definer set search_path = public
as $$
#variable_conflict use_column
begin
  perform public._order_check('all', p_location);
  return query
    with cant as materialized ( -- once per title with open lines, not per line
      select i.id, public._order_waits(i) as waits
      from public.items i
      where i.order_state <> 'order' and i.status <> 'canceled'
        and exists (select 1 from public.reservations r where r.item_id = i.id and r.status = 'open')
    ), lines as (
      select r.item_id, count(distinct o.customer_id) + count(distinct o.id) filter (where o.customer_id is null) as customers,
             sum(r.quantity) as copies, array_agg(r.id order by r.id) as line_ids
      from cant c
      join public.reservations r on r.item_id = c.id and r.status = 'open' and (c.waits or r.reorder)
      join public.reservation_orders o on o.id = r.order_id
      where p_location is null or r.location_id = p_location
      group by r.item_id
    )
    select i.id, i.title, i.issue_number, i.variant, i.publisher, i.release_date, i.foc_date, i.distributor,
           l.customers::int, l.copies::int, l.line_ids
    from lines l join public.items i on i.id = l.item_id
    order by i.release_date nulls last, i.title, substring(i.issue_number from '^[0-9]+(?:\.[0-9]+)?')::numeric nulls first, i.issue_number, i.variant nulls first, i.id;
end;
$$;
revoke execute on function public.staff_cant_order(bigint) from public, anon;
grant execute on function public.staff_cant_order(bigint) to authenticated;

-- Title Info: every listing of a title, the one orders go to first, then the others the shop could order from, in its order of
-- preference. No row is marked orders_here when the shop can't order the title, unless copies are on order.
-- reason, where orders go: rule_off; on_order (copies are on order, so it stays, whatever the rule says); stays (the rule picks another,
-- but its cutoff has passed or another title has its code); only (nobody else the shop orders from lists it); publisher (the
-- publisher's choice); ranked (the order of preference).
-- reason, elsewhere: unlisted (withdrawn); off (the shop doesn't order from them); next. Null while the rule is off, for Other beside a
-- real distributor, as the rule never picks it, and where the shop would order if another title didn't have the code.
create function public.staff_title_listings(p_item bigint)
returns table (distributor text, name text, stock_code text, orders_here boolean, reason text)
language plpgsql stable security definer set search_path = public
as $$
#variable_conflict use_column
declare
  item     public.items;
  m        record;   -- the rule's answer for the title
  v_on     boolean := coalesce((select enabled from public.distributor_rule where id = 1), false);
  v_to     text;     -- where orders go: the distributor, its code and why
  v_code   text;
  v_why    text;
  v_choice text;     -- the publisher's choice for the title's format
begin
  if not public.is_staff() then
    raise exception 'Staff only.' using errcode = '42501';
  end if;
  select * into item from public.items where id = p_item;
  if not found then return; end if;

  v_to := item.distributor;
  v_code := item.sku;
  if not v_on then
    v_why := 'rule_off';
  else
    select * into m from public._order_moves(array[p_item]);
    if not found then -- only Other lists it
      v_why := 'only';
    elsif (m.distributor is null or m.differs or m.held) and public._title_locked(p_item) then
      v_why := 'on_order';
    elsif m.held and public._distributor_state(item.distributor) = 'order' then
      v_why := 'stays';
    elsif m.held or m.distributor is null then
      v_to := null;
    else
      v_to := m.distributor;
      v_code := m.stock_code;
      select c.choice into v_choice from public._publisher_choices() c
      where c.key = public.publisher_key(item.publisher)
        and (c.format = 'issues' or coalesce(item.catalog_category, (select k.slug from public.categories k where k.id = item.category_id)) in ('trades', 'omnibuses'))
      order by c.format desc limit 1; -- trades before issues
      v_why := case
        when (select count(distinct l.distributor) from public.item_listings l
              where l.item_id = p_item and l.distributor <> 'other' and l.withdrawn_on is null and public._distributor_state(l.distributor) = 'order') = 1 then 'only'
        when v_to = v_choice then 'publisher'
        else 'ranked' end;
    end if;
  end if;

  return query
    select l.distributor, d.name, l.stock_code, x.here,
           case when x.here then v_why
                when not v_on or l.distributor = 'other' then null
                when l.withdrawn_on is not null then 'unlisted'
                when not x.usable then 'off'
                when v_to is not null then 'next' end
    from public.item_listings l
    join public.distributors d on d.key = l.distributor
    left join public.shop_distributors s on s.distributor = l.distributor
    cross join lateral (select coalesce((l.distributor, l.stock_code) = (v_to, v_code), false) as here,
                               l.distributor <> 'other' and l.withdrawn_on is null and public._distributor_state(l.distributor) = 'order' as usable) x
    where l.item_id = p_item
    order by x.here desc, x.usable desc, coalesce(s.rank, d.default_rank) nulls last, d.default_rank nulls last, d.key, l.id;
end;
$$;
revoke execute on function public.staff_title_listings(bigint) from public, anon;
grant execute on function public.staff_title_listings(bigint) to authenticated;
