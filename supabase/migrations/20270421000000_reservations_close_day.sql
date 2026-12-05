-- When customer reservations close is a shop setting: a day of the week and a time (shop time) before each title's
-- order cutoff (FOC). Settings → Pre-Orders & Stock → "Reservations close". Until a shop changes it, midnight
-- Saturday, as before.
--
-- reservations_close_day: 0 = Sunday … 6 = Saturday (Postgres extract(dow), JavaScript getDay()).
-- reservations_close_time: the time that day they close; null = midnight (the end of the day).
-- The last day to reserve a title is the last close day strictly before its FOC: a Monday FOC closing on Saturday
-- has its last day two days before, closing on Sunday the day before; a FOC that falls on the close day itself
-- closes a week earlier. Reservations stay open that day until the close time.
-- The site (js/dates.js lastReserveDay, cutoffPassed), the weekly email (weekly-pull-list/email.js) and push
-- reminders (push-notify/messages.js) apply the same rule from the same settings.

alter table public.settings
  add column reservations_close_day smallint not null default 6
    constraint settings_reservations_close_day_check check (reservations_close_day between 0 and 6),
  add column reservations_close_time time
    constraint settings_reservations_close_time_check check (reservations_close_time > '00:00');

comment on column public.settings.reservations_close_day is
  'Day of the week customer reservations close before each FOC: 0 = Sunday … 6 = Saturday.';
comment on column public.settings.reservations_close_time is
  'Time (shop time) reservations close on reservations_close_day; null = midnight, the end of that day.';

-- The latest FOC date that is already closed now: the next close day on or after today, or a week after it once
-- today is the close day and its close time has passed.
create or replace function public.reservations_close_through()
returns date
language plpgsql stable security definer set search_path = public
as $$
declare
  s   public.settings;
  now_local timestamp;
  d   date;
  c   int;
  k   int;
begin
  select * into s from public.settings where id = 1;
  now_local := now() at time zone coalesce(s.timezone, 'America/New_York');
  d := now_local::date;
  c := coalesce(s.reservations_close_day, 6);
  k := (c - extract(dow from d)::int + 7) % 7;
  if k = 0 and s.reservations_close_time is not null and now_local::time >= s.reservations_close_time then
    k := 7;
  end if;
  return d + k;
end;
$$;

-- The last day to change a title whose FOC is `foc` (js/dates.js lastReserveDay).
create or replace function public.last_change_day(foc date)
returns date
language plpgsql stable security definer set search_path = public
as $$
declare
  c int := coalesce((select reservations_close_day from public.settings where id = 1), 6);
  back int := (extract(dow from foc)::int - c + 7) % 7;
begin
  return foc - (case when back = 0 then 7 else back end);
end;
$$;

-- When the close day or time changes, titles near their cutoff get the status the new setting gives them at once
-- (Pre-Order or Coming Soon, _items_coming_soon), instead of waiting for the next write or the hourly job.
create or replace function public._settings_close_day_changed()
returns trigger
language plpgsql security definer set search_path = public
as $$
begin
  update public.items set status = status
  where status in ('pre_order', 'coming_soon')
    and foc_date between public.shop_today() - 1 and public.shop_today() + 14;
  return null;
end;
$$;

create trigger settings_close_day_changed after update of reservations_close_day, reservations_close_time on public.settings
  for each row when (old.reservations_close_day is distinct from new.reservations_close_day
                     or old.reservations_close_time is distinct from new.reservations_close_time)
  execute function public._settings_close_day_changed();

-- Page and FAQ text that named the cutoff now says {cutoff_time} and {cutoff_day}, which show the setting ("midnight"
-- and "Saturday" until a shop changes it), so the words follow it. Only these phrases change; what a shop sees stays
-- the same.
-- content-change-ok: every shop's cutoff wording becomes the {cutoff_time} / {cutoff_day} placeholders, which read the same
update public.pages set
  lede_html = replace(replace(replace(replace(replace(lede_html, 'midnight on the Saturday', '{cutoff_time} on the {cutoff_day}'), 'midnight the Saturday', '{cutoff_time} the {cutoff_day}'), 'midnight Saturday', '{cutoff_time} {cutoff_day}'), 'Saturday before', '{cutoff_day} before'), 'the Saturday</strong> before', 'the {cutoff_day}</strong> before'),
  body_html = replace(replace(replace(replace(replace(body_html, 'midnight on the Saturday', '{cutoff_time} on the {cutoff_day}'), 'midnight the Saturday', '{cutoff_time} the {cutoff_day}'), 'midnight Saturday', '{cutoff_time} {cutoff_day}'), 'Saturday before', '{cutoff_day} before'), 'the Saturday</strong> before', 'the {cutoff_day}</strong> before')
where lede_html ~ 'midnight Saturday|midnight (on )?the Saturday|Saturday before|the Saturday</strong> before' or body_html ~ 'midnight Saturday|midnight (on )?the Saturday|Saturday before|the Saturday</strong> before';
-- content-change-ok: as above, for FAQ answers
update public.faqs set
  answer_html = replace(replace(replace(replace(replace(answer_html, 'midnight on the Saturday', '{cutoff_time} on the {cutoff_day}'), 'midnight the Saturday', '{cutoff_time} the {cutoff_day}'), 'midnight Saturday', '{cutoff_time} {cutoff_day}'), 'Saturday before', '{cutoff_day} before'), 'the Saturday</strong> before', 'the {cutoff_day}</strong> before')
where answer_html ~ 'midnight Saturday|midnight (on )?the Saturday|Saturday before|the Saturday</strong> before';
