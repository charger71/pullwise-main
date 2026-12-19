-- Follows never add digital editions. A distributor's e-book or digital download (COMET PrimaryFormatType EL, DN, DG) has
-- an ISBN and a release date but no copy for the shop to order, so a series follow added it to pull lists and it was
-- marked "arrived" (Power Rangers Green #5 on a list, with no issue to hand over).
--
--  * is_digital_format(): the formats that are not on paper.
--  * _follow_matches() and series_follow_preview() leave them out, so apply_subscriptions() never adds one and the
--    Follow dialog never counts one. Otherwise as in 20270510000000_follows_skip_unorderable.sql and
--    20270515000000_follow_preview_ask_covers.sql.
--  * Lines a follow already added for one are cancelled, as when a customer removes a line, and remembered in
--    pull_list_exclusions so nothing adds them back. Lines staff added by hand are left alone, and so are lines already
--    cancelled, picked up or in any other state.

create function public.is_digital_format(p_format text)
returns boolean
language sql
immutable
parallel safe
as $$ select coalesce(p_format in ('EL', 'DN', 'DG'), false) $$;

create or replace function public._follow_matches(p_customer bigint)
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
      and not public.is_digital_format(i.primary_format_type)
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
      and not public.is_digital_format(i.primary_format_type)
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
    'ask_covers', (select count(*) from open_issues m where m.order_state <> 'order'),
    'next', (select jsonb_build_object('id', m.id, 'title', m.title, 'issue_number', m.issue_number, 'variant', m.variant,
                                       'foc_date', m.foc_date, 'release_date', m.release_date,
                                       'cover_url', m.cover_url, 'cover_thumb_url', m.cover_thumb_url, 'covers', m.covers)
             from mains m where m.pos = 1),
    'more', coalesce((select jsonb_agg(jsonb_build_object('issue_number', m.issue_number, 'foc_date', m.foc_date) order by m.pos)
                      from mains m where m.pos between 2 and 7), '[]'::jsonb));
$$;
revoke execute on function public.series_follow_preview(text) from public, anon;
grant execute on function public.series_follow_preview(text) to authenticated;

-- One-time cleanup: the lines follows already added for a digital edition (still open, or marked arrived).
with gone as (
  update public.reservations r
  set status = 'cancelled'
  from public.items i, public.reservation_orders o
  where i.id = r.item_id and o.id = r.order_id
    and public.is_digital_format(i.primary_format_type)
    and r.source in ('series', 'artist')
    and r.status in ('open', 'arrived')
  returning o.customer_id, r.item_id
)
insert into public.pull_list_exclusions (customer_id, item_id)
select customer_id, item_id from gone
on conflict do nothing;
