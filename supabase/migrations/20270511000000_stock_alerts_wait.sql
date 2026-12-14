-- Distributor rule, step 2b: "Notify Me When It's In" waits while the shop can't order the title.
-- A request made earlier stays (nothing deletes it); it is announced only once the title is orderable again (order_state 'order').
-- The "last day to change it" reminder leaves out open lines on titles the shop can't order: it tells customers to act
-- before the shop places its order, and the shop isn't ordering those.
-- push_notify_tick() is unchanged except that its stock-alert and cutoff checks also need i.order_state = 'order'. The
-- push-notify function makes the same checks; without them here the tick would keep calling a function that finds nothing.

CREATE OR REPLACE FUNCTION public.push_notify_tick()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare
  s       public.settings;
  v_hr    int;
  v_today date;
  v_url   text;
  v_key   text;
begin
  select * into s from public.settings where id = 1;
  if s.id is null then
    return;
  end if;
  v_hr := extract(hour from (now() at time zone coalesce(s.timezone, 'America/New_York')))::int;
  if v_hr < s.arrival_email_after_hour or v_hr >= s.arrival_email_before_hour then
    return;
  end if;
  v_today := public.shop_today();
  if not exists (
    select 1
    from public.reservations r
    join public.reservation_orders o on o.id = r.order_id
    join public.customers c on c.id = o.customer_id
    left join public.items i on i.id = r.item_id
    where exists (select 1 from public.push_subscriptions p where p.customer_id = c.id)
      and (
        (c.push_arrivals and r.status = 'arrived' and r.arrival_pushed_at is null)
        or (c.push_arrivals and r.status = 'title_canceled' and r.cancel_pushed_at is null
            and r.canceled_at between now() - interval '14 days' and now() - interval '1 hour')
        or (c.push_new_titles and r.status = 'open' and r.source in ('series', 'artist')
            and r.created_at > coalesce(c.new_titles_pushed_at, now() - interval '1 day'))
        -- a week waiting, or two days of the hold left (messages.js pickupDue)
        or (c.push_reminders and r.status = 'arrived' and r.arrived_on is not null
            and r.arrived_on + s.hold_days >= v_today
            and ((r.pickup_reminders < 1 and r.arrived_on <= v_today - 7)
                 or (r.pickup_reminders < 2 and r.arrived_on + s.hold_days <= v_today + 2)))
        -- tomorrow is the last day to change it (not a title the shop can't order)
        or (c.push_reminders and r.status = 'open' and i.foc_date is not null and i.order_state = 'order'
            and public.last_change_day(i.foc_date) = v_today + 1
            and c.cutoff_pushed_on is distinct from v_today + 1)
      )
  ) and not exists (
    -- a title someone asked about is in the shop now
    select 1
    from public.stock_alerts a
    join public.items i on i.id = a.item_id
    where i.order_state = 'order'
      and i.status in ('new_this_wednesday', 'just_arrived', 'available', 'low_stock', 'sale', 'clearance')
      and exists (select 1 from public.push_subscriptions p where p.customer_id = a.customer_id)
  ) then
    return;
  end if;

  select decrypted_secret into v_url from vault.decrypted_secrets where name = 'weekly_email_url';
  select decrypted_secret into v_key from vault.decrypted_secrets where name = 'weekly_email_secret';
  if v_url is null or v_key is null then
    raise warning 'app notifications are waiting but the weekly_email_url / weekly_email_secret Vault secrets are missing';
    return;
  end if;

  perform net.http_post(
    url := regexp_replace(v_url, '/weekly-pull-list$', '/push-notify'),
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-secret', v_key),
    body := jsonb_build_object('mode', 'send'),
    timeout_milliseconds := 120000
  );
end;
$function$;
