-- admin_startup(): everything the staff admin reads before its first screen, in one request (admin/admin.js, showApp).
-- It replaces seven separate queries: the staff row of the signed-in account (with the name for the account menu), the
-- owner check, the shop settings the screens need first (timezone, order cutoff, whether chat is on), the staff notice,
-- and the three counts on the menu (unread chats, new survey responses, new event signups).
--
-- security invoker: it reads what those queries read, under the same row-level security, so it can show no more than
-- they could. An account that isn't staff gets staff = null and counts of 0, and the admin signs it out as before.

create or replace function public.admin_startup()
returns jsonb
language sql stable security invoker set search_path = public
as $$
  select jsonb_build_object(
    'staff', (select jsonb_build_object('user_id', s.user_id, 'name', s.name) from public.staff s where s.user_id = (select auth.uid())),
    'is_owner', (select public.is_owner()),
    'settings', (select jsonb_build_object(
                   'chat_available', st.chat_available,
                   'timezone', st.timezone,
                   'reservations_close_day', st.reservations_close_day,
                   'reservations_close_time', st.reservations_close_time)
                 from public.settings st where st.id = 1),
    'notice', (select n.notice from public.staff_notice n where n.id = 1),
    'unread_chats', (select count(*) from public.chat_conversations c where c.status = 'open' and c.unread_staff > 0),
    'new_survey_responses', (select count(*) from public.survey_responses r where not r.seen),
    'new_event_signups', (select count(*) from public.event_signups e where not e.seen)
  );
$$;
revoke execute on function public.admin_startup() from public, anon;
grant execute on function public.admin_startup() to authenticated;
