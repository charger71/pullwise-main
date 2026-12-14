-- Distributor rule, step 2a, task 2 (docs/superpowers/plans/2026-12-13-distributor-rule-step-2a.md): which distributor each
-- title is ordered from, and the switch that puts the answer on the titles.
--
-- The chosen listing lives in the title's own fields (distributor, sku, retail_price, foc_date, release_date), so order
-- screens, exports, the storefront and the date triggers need no change:
--  * order_choices() works out the answer, whether or not the switch is on. It writes nothing.
--  * apply_order_choices() writes it onto titles while the switch is on. A title whose answer is what it already has is not
--    written at all, so a cutoff or price the shop typed stays.
--  * A title with copies on order never moves (_title_locked).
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
-- the title is out, copies in the latest order sent for any location (as _order_rows reads the Submitted number).
create function public._title_locked(p_item bigint)
returns boolean
language sql stable set search_path = public
as $$
  select exists (select 1 from public.reservations r where r.item_id = p_item and r.status in ('ordered', 'reordered'))
      or exists (select 1 from public.shop_order_lines s where s.item_id = p_item and s.status = 'ordered')
      or exists (select 1 from public.stock_reorders s where s.item_id = p_item and s.status = 'ordered')
      or (exists (select 1 from public.items i where i.id = p_item and i.status in ('pre_order', 'coming_soon', 'new_this_wednesday'))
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
-- differs: the rule gives another distributor or code, and no other title holds that pair. held: it gives another pair, but
-- another title holds it. Both false: the title is already on its pair, or the shop can't order it. locked: worked out only
-- where it matters, for a title that differs or that the shop can't order; null for the rest.
create function public._order_moves(p_items bigint[])
returns table (item_id bigint, distributor text, stock_code text, order_state text, differs boolean, held boolean, locked boolean)
language sql stable set search_path = public
as $$
  with c as materialized (
    select oc.item_id, oc.distributor, oc.stock_code, oc.order_state,
           oc.distributor is not null and (oc.distributor, oc.stock_code) is distinct from (i.distributor, i.sku) as other_pair,
           exists (select 1 from public.items o
                   where o.distributor = oc.distributor and o.sku = oc.stock_code and o.id <> i.id) as taken
    from public.order_choices(p_items) oc join public.items i on i.id = oc.item_id
  )
  select c.item_id, c.distributor, c.stock_code, c.order_state, c.other_pair and not c.taken, c.other_pair and c.taken,
         case when (c.other_pair and not c.taken) or c.distributor is null then public._title_locked(c.item_id) end
  from c;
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
  -- The row lock makes a switch going off wait for this run, so it puts back everything this run moves.
  perform 1 from public.distributor_rule where id = 1 and enabled for share;
  if not found then return 0; end if;

  with m as materialized (
    select m.item_id, m.distributor, m.stock_code, m.differs and not m.locked as moves,
           i.status in ('pre_order', 'coming_soon', 'new_this_wednesday') as upcoming,
           -- A title that has to stay (locked, or its pair is held) is orderable while the shop uses the distributor it is
           -- with, whatever the others say.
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
    set home_distributor = case when i.home_distributor is null then i.distributor else i.home_distributor end,
        home_sku = case when i.home_distributor is null then i.sku else i.home_sku end,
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
-- On again applies the choices again; off when it is already off does nothing.
-- Off: every title not on order whose distributor isn't its home one goes back, with the home listing's price and dates by
-- the same rules as apply_order_choices. A title still with its home distributor isn't touched, whatever its code.
create function public.set_order_rule(p_on boolean)
returns int
language plpgsql security definer set search_path = public
as $$
declare
  n int;
begin
  if p_on then
    if not exists (select 1 from public.items where catalog_id is not null) then
      raise exception 'This database has no catalog titles.' using errcode = 'P0001';
    end if;
    update public.distributor_rule set enabled = true, changed_at = now() where id = 1 and not enabled;
    return public.apply_order_choices();
  end if;

  -- Waits for a run or another switch in progress, then looks again: only the call that turns it off puts titles back.
  perform 1 from public.distributor_rule where id = 1 and enabled for update;
  if not found then return 0; end if;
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
  where catalog_id is null and (home_distributor is not null or home_sku is not null);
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
