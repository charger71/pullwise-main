-- Distributor rule, step 2b: follows skip the titles a shop can't order (items.order_state 'ask' or 'hide') and say so.
--
--  * _follow_matches() is the matching apply_subscriptions() did itself: every open title each follow is for, whatever
--    its order_state. The main cover of an issue is picked first and its state read after, so a follow never swaps in
--    another cover.
--  * apply_subscriptions() adds the matches that are 'order'. Follows stay, so a title is added by the next sweep if
--    the shop can order it later.
--  * my_follow_notes() says which of the signed-in customer's follows have new issues they must ask for in store.
--  * series_order_state(), series_follow_preview() and search_series() say it before anyone follows a series.
--
-- With every title on 'order' nothing changes.

-- Empty while a shop can order everything, so looking for such titles costs nothing.
create index if not exists items_unorderable_idx on public.items (id) where order_state <> 'order';

-- The open titles each follow is for (p_customer null: every customer). A title can come up more than once for a follow
-- (a credited cover artist also named in the cover text).
create function public._follow_matches(p_customer bigint)
returns table(subscription_id bigint, customer_id bigint, item_id bigint, quantity int, kind text, order_state text, mature boolean)
language sql
stable
security definer
set search_path = public
as $$
  with open_items as materialized (
    select i.id, i.series_key, i.mature, i.order_state,
           public.is_reprint(i.title, i.variant, i.badges) as reprint,
           row_number() over (
             partition by lower(trim(i.title)), i.issue_number, i.publisher
             order by (i.variant is null) desc, (i.variant ~* '^(cvr|cover)\s*a\M') desc, i.id
           ) as rn
    from public.items i
    where i.status = 'pre_order' and not i.hidden
      and not public.is_incentive_variant(i.variant)
      and (i.foc_date is null or i.foc_date > (select public.reservations_close_through()))
  ),
  subs as (select * from public.subscriptions s where p_customer is null or s.customer_id = p_customer)
  -- series: the main cover of each issue, or every cover when the follow is set to all covers
  select s.id, s.customer_id, oi.id, s.quantity::int, s.kind, oi.order_state, oi.mature
  from subs s join open_items oi on s.kind = 'series' and (oi.rn = 1 or s.all_covers) and oi.series_key = s.key and not oi.reprint
  union all
  -- credited cover artists: every cover they drew (on one series, when the follow names one)
  select s.id, s.customer_id, oi.id, s.quantity::int, s.kind, oi.order_state, oi.mature
  from subs s
  join public.item_creators ic on s.kind = 'artist' and s.role = 'cover' and ic.key = s.key and ic.role = 'cover'
  join open_items oi on oi.id = ic.item_id and (s.in_series is null or oi.series_key = s.in_series)
  union all
  -- writers and artists: the main cover of each issue they're on
  select s.id, s.customer_id, oi.id, s.quantity::int, s.kind, oi.order_state, oi.mature
  from subs s
  join public.item_creators ic on s.kind = 'artist' and s.role = 'creator' and ic.key = s.key
  join open_items oi on oi.id = ic.item_id and oi.rn = 1
  union all
  -- cover artists named only in the cover text
  select s.id, s.customer_id, oi.id, s.quantity::int, s.kind, oi.order_state, oi.mature
  from subs s
  join public.items i on s.kind = 'artist' and s.role = 'cover' and s.key like '% %'
                     and i.variant_words like '% ' || s.key || ' %'
  join open_items oi on oi.id = i.id and (s.in_series is null or oi.series_key = s.in_series);
$$;
revoke execute on function public._follow_matches(bigint) from public, anon, authenticated;

-- Only the query changes: it reads _follow_matches() and leaves out what the shop can't order.
create or replace function public.apply_subscriptions(p_customer bigint default null, p_cap integer default 60)
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  m       record;
  c       public.customers;
  item    public.items;
  v_total   int := 0;
  v_n       int := 0;
  v_problem text;
begin
  for m in
    with picked as (
      select distinct on (mt.customer_id, mt.item_id) mt.*
      from public._follow_matches(p_customer) mt
      where mt.order_state = 'order'
      order by mt.customer_id, mt.item_id, (mt.kind = 'artist') desc
    )
    select p.*
    from picked p
    join public.customers cu on cu.id = p.customer_id
    where (cu.email is not null or cu.phone is not null) -- a pull list order needs one of them
      and (cu.mature_ok or not p.mature)
      and not exists (select 1 from public.pull_list_exclusions x where x.customer_id = p.customer_id and x.item_id = p.item_id)
      and not exists (
        select 1 from public.reservations r join public.reservation_orders o on o.id = r.order_id
        where r.item_id = p.item_id and o.customer_id = p.customer_id)
    order by p.customer_id, p.item_id
  loop
    if c.id is distinct from m.customer_id then
      select * into c from public.customers where id = m.customer_id;
      v_n := 0;
    end if;
    continue when v_n >= p_cap;
    select * into item from public.items where id = m.item_id;
    v_problem := public._pull_list_problem(c, item, m.quantity);
    if v_problem is null then
      if public._pull_list_put(c, item, m.quantity, m.kind, true) is not null then
        v_n := v_n + 1;
        v_total := v_total + 1;
      end if;
    elsif v_problem like 'Your pull list is full%' then
      v_n := p_cap; -- nothing more fits on this customer's list: skip the rest of their titles
    end if;
  end loop;
  return v_total;
end;
$$;
revoke execute on function public.apply_subscriptions(bigint, int) from public, anon, authenticated;

-- The signed-in customer's follows with open issues the shop can't order: 'all' when it can't order any of the follow's
-- open issues, else 'some'. An issue the follow wouldn't add anyway (already on the list, removed by the customer, or
-- mature without permission) causes no note.
create function public.my_follow_notes()
returns table(id bigint, state text)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  c public.customers;
begin
  if not exists (select 1 from public.items i where i.order_state <> 'order' and i.status = 'pre_order' and not i.hidden) then
    return;
  end if;
  select cu.* into c from public.customers cu where cu.user_id = auth.uid();
  if c.id is null then
    return;
  end if;
  return query
    select mt.subscription_id, case when bool_or(mt.order_state = 'order') then 'some' else 'all' end
    from public._follow_matches(c.id) mt
    group by mt.subscription_id
    having bool_or(
      mt.order_state <> 'order'
      and (c.mature_ok or not mt.mature)
      and not exists (select 1 from public.pull_list_exclusions x where x.customer_id = c.id and x.item_id = mt.item_id)
      and not exists (
        select 1 from public.reservations r join public.reservation_orders o on o.id = r.order_id
        where r.item_id = mt.item_id and o.customer_id = c.id));
end;
$$;
revoke execute on function public.my_follow_notes() from public, anon;
grant execute on function public.my_follow_notes() to authenticated;

-- Whether the shop can order a series: the best state ('order', then 'ask', then 'hide') of its pre-orders still open, or
-- of all its titles when none is. 'hide' only when every title is: with the open ones all 'hide' but another title still
-- showing (a back issue), it is 'ask', so the series can still be found. 'order' for a series with no titles. Runs with
-- the maker's rights because customers can't read 'hide' titles.
create function public.series_order_state(p_key text)
returns text
language sql
stable
security definer
set search_path = public
as $$
  select case
           when min(t.rank) filter (where t.open) = 3 and min(t.rank) < 3 then 'ask'
           else coalesce((array['order', 'ask', 'hide'])[coalesce(min(t.rank) filter (where t.open), min(t.rank))], 'order')
         end
  from (
    select array_position(array['order', 'ask', 'hide'], i.order_state) as rank,
           i.status = 'pre_order' and (i.foc_date is null or i.foc_date > (select public.reservations_close_through())) as open
    from public.items i
    where i.series_key = public._series_resolve(p_key) and not i.hidden
  ) t;
$$;
revoke execute on function public.series_order_state(text) from public;
grant execute on function public.series_order_state(text) to anon, authenticated;

-- Issues, the next one, the rest and its covers count only what the shop can order; "ask" is how many open issues it can't
-- (by their main cover, the one a follow adds).
create or replace function public.series_follow_preview(p_key text)
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  with k as (select public._series_resolve(p_key) as key),
  open_issues as (
    select i.*,
           row_number() over (
             partition by lower(trim(i.title)), i.issue_number, i.publisher
             order by (i.variant is null) desc, (i.variant ~* '^(cvr|cover)\s*a\M') desc, i.id
           ) as rn,
           count(*) filter (where i.order_state = 'order') over (partition by lower(trim(i.title)), i.issue_number, i.publisher) as covers
    from public.items i, k
    where i.series_key = k.key and i.status = 'pre_order' and not i.hidden
      and not public.is_incentive_variant(i.variant)
      and not public.is_reprint(i.title, i.variant, i.badges)
      and (i.foc_date is null or i.foc_date > public.reservations_close_through())
  ),
  mains as (
    select m.*, row_number() over (order by m.foc_date nulls last, m.release_date nulls last, m.id) as pos
    from open_issues m where m.rn = 1 and m.order_state = 'order'
  )
  select jsonb_build_object(
    'label', coalesce(public._series_label((select key from k)), (select key from k)),
    'issues', (select count(*) from mains),
    'ask', (select count(*) from open_issues m where m.rn = 1 and m.order_state <> 'order'),
    'next', (select jsonb_build_object('id', m.id, 'title', m.title, 'issue_number', m.issue_number, 'variant', m.variant,
                                       'foc_date', m.foc_date, 'release_date', m.release_date,
                                       'cover_url', m.cover_url, 'cover_thumb_url', m.cover_thumb_url, 'covers', m.covers)
             from mains m where m.pos = 1),
    'more', coalesce((select jsonb_agg(jsonb_build_object('issue_number', m.issue_number, 'foc_date', m.foc_date) order by m.pos)
                      from mains m where m.pos between 2 and 7), '[]'::jsonb));
$$;
revoke execute on function public.series_follow_preview(text) from public, anon;
grant execute on function public.series_follow_preview(text) to authenticated;

-- Also returns order_state, so it is dropped and made again. 'hide' titles are left out for staff and for customers who
-- have one on their list too, and so is a series that is 'hide' (the Series list would otherwise still name it).
drop function public.search_series(text);
create function public.search_series(p_q text)
returns table(key text, label text, issues bigint, cover_url text, order_state text)
language sql
stable
set search_path = public
as $$
  with q as (
    select coalesce(nullif(array(select t from unnest(public._search_tokens(p_q)) t where t !~ '^[0-9]+$'), '{}'), public._search_tokens(p_q)) as toks,
           length(public._squash(p_q)) as n
  ),
  longest as (select '%' || t || '%' as pat from q, unnest(q.toks) t order by length(t) desc, t limit 1),
  s as (
    select i.series_key as k, (array_agg(i.title order by length(i.title), i.created_at desc))[1] as l, count(distinct i.issue_number) as n
    from public.items i
    left join public.categories cat on cat.id = i.category_id, q
    where i.issue_number is not null and i.series_key is not null and not i.hidden and i.order_state <> 'hide'
      and coalesce(cat.slug, 'comics') in ('comics', 'trades', 'omnibuses')
      and q.n >= 2 and cardinality(q.toks) > 0
      and i.title_squash like (select pat from longest)
      and not exists (select 1 from unnest(q.toks) t where i.title_squash not like '%' || t || '%')
    group by i.series_key
  ),
  c as (
    select sc.key as k, sc.title as l, 0::bigint as n
    from public.series_catalog sc, q
    where q.n >= 2 and cardinality(q.toks) > 0
      and sc.title_squash like (select pat from longest)
      and not exists (select 1 from unnest(q.toks) t where sc.title_squash not like '%' || t || '%')
      and not exists (select 1 from s where s.k = sc.key)
  ),
  -- "offset 0" keeps the planner from merging these steps: the matches are sorted first, then the state is worked out one
  -- series at a time, only until 20 are found.
  top as (
    select u.k, u.l, u.n, st.state
    from (select * from (select * from s union all select * from c) a order by a.n desc, a.l offset 0) u
    cross join lateral (select public.series_order_state(u.k) as state offset 0) st
    where st.state <> 'hide'
    order by u.n desc, u.l
    limit 20
  )
  -- The series' own cover, else the main cover of its newest issue.
  select t.k, t.l, t.n,
         coalesce(sc.cover_url,
                  (select i.cover_url from public.items i
                   where i.series_key = t.k and not i.hidden and i.order_state <> 'hide' and i.cover_url is not null
                   order by i.release_date desc nulls last, (i.variant is null) desc, i.id desc limit 1)),
         t.state
  from top t
  left join public.series_catalog sc on sc.key = t.k
  order by t.n desc, t.l;
$$;
grant execute on function public.search_series(text) to anon, authenticated;
