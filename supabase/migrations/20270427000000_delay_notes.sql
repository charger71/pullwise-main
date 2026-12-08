-- Delayed titles in the weekly email. When a title's release date moves later (the catalog sync, a sheet import or a
-- staff edit), each open or ordered pull-list line for it remembers the date the customer was last told, so the next
-- weekly email can say "delayed from Wed Dec 9". Until now the title just moved to a later date with no word, and a
-- customer told it was coming this week came in for it on the old day.
--
-- Told once, like a canceled title (20270423000000_canceled_titles.sql): the email waits an hour after delayed_at, so
-- a date moved by mistake and put back tells nobody, and stamps delay_emailed_at when it goes out. A second delay
-- before the email keeps the first date ("delayed from" what they were told); one after it starts again from the date
-- in that email. A date moved back to (or before) the one they were told clears the note. Lines already ready, and
-- re-orders, which wait for copies rather than a date, are left alone.
alter table public.reservations
  add column delayed_from     date,
  add column delayed_at       timestamptz,
  add column delay_emailed_at timestamptz;

create or replace function public._items_note_delay()
returns trigger
language plpgsql security definer set search_path = public
as $$
begin
  if old.release_date is not null and new.release_date > old.release_date then
    update public.reservations r
    set delayed_from = case when r.delayed_from is not null and r.delay_emailed_at is null then r.delayed_from
                            else old.release_date end,
        delayed_at = now(),
        delay_emailed_at = null
    where r.item_id = new.id and r.status in ('open', 'ordered');
  end if;
  -- Back to (or before) the date they were told, or no date at all: nothing to tell.
  update public.reservations r
  set delayed_from = null, delayed_at = null
  where r.item_id = new.id and r.delayed_from is not null and r.delay_emailed_at is null
    and (new.release_date is null or new.release_date <= r.delayed_from);
  return null;
end;
$$;
revoke execute on function public._items_note_delay() from public, anon, authenticated;
create trigger items_note_delay after update of release_date on public.items
  for each row when (old.release_date is distinct from new.release_date)
  execute function public._items_note_delay();

-- Noting a delay, or that the email told it, isn't an edit to the line. As in 20270423000000_canceled_titles.sql.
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
        or new.cancel_pushed_at is distinct from old.cancel_pushed_at
        or new.delayed_from is distinct from old.delayed_from
        or new.delayed_at is distinct from old.delayed_at
        or new.delay_emailed_at is distinct from old.delay_emailed_at)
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
