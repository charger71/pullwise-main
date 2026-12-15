-- Distributor settings, step 2c, task 8 (docs/superpowers/plans/2026-12-14-distributor-settings-step-2c.md): the follow preview also
-- counts ask_covers, the open covers the shop can't order, so an all-covers follow says how many covers to ask for in store, not how
-- many issues. Ratio covers and reprints are left out, as a follow never adds them. Otherwise as in
-- 20270510000000_follows_skip_unorderable.sql. With every title on order, ask_covers is 0.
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
