-- "New This Wednesday" is only for titles releasing this shop week (Sunday to Saturday). Until now a title kept the tag
-- when its release date moved later: the hourly status job (flip_item_statuses) only moves it forward, and the catalog
-- sync, sheet imports and staff edits change release_date without touching status. A title the distributor delayed
-- from this Wednesday to two weeks out showed "New This Wednesday" next to "Out Dec 23", sat on the homepage's New
-- This Week shelf and in the covers hero, and couldn't be reserved.
--
-- Any write that leaves a New This Wednesday title releasing after this week (or with no release date) makes it a
-- Pre-Order again, or Coming Soon once its order cutoff has passed (as _items_coming_soon,
-- 20270214000000_coming_soon_flip.sql), and clears the arrival date the job gave it. A date moved earlier needs
-- nothing here: the job's own steps already handle it. Just Arrived titles are out and on the shelf, so a later
-- date there is left for staff to look at rather than undone.
create or replace function public._items_new_this_week()
returns trigger
language plpgsql set search_path = public
as $$
declare
  v_today date;
begin
  if new.status = 'new_this_wednesday' then
    v_today := public.shop_today();
    if new.release_date is null or new.release_date >= v_today - extract(dow from v_today)::int + 7 then
      new.status := case when new.foc_date is not null and new.foc_date <= public.reservations_close_through()
                         then 'coming_soon' else 'pre_order' end::public.item_status;
      new.arrived_on := null;
    end if;
  end if;
  return new;
end;
$$;
-- Named to run after items_coming_soon (before-triggers fire in name order), so its result stands.
create trigger items_new_this_week before insert or update of status, release_date on public.items
  for each row execute function public._items_new_this_week();

-- Titles already stuck with the tag. The update runs the trigger above; the job log names them for staff.
do $$
declare
  v_names text;
  v_count int;
begin
  with fixed as (
    update public.items
    set status = status
    where status = 'new_this_wednesday'
      and (release_date is null
           or release_date >= public.shop_today() - extract(dow from public.shop_today())::int + 7)
    returning title, issue_number, release_date
  )
  select count(*), string_agg(concat_ws(' #', title, issue_number) || coalesce(' (out ' || to_char(release_date, 'Mon DD') || ')', ''), ', ')
    into v_count, v_names
  from fixed;
  if v_count > 0 then
    insert into public.job_log (job, ok, message)
    values ('status_flip', true, format('%s %s released later than this week lost New This Wednesday: %s',
                                        v_count, case when v_count = 1 then 'title' else 'titles' end, v_names));
  end if;
end;
$$;
