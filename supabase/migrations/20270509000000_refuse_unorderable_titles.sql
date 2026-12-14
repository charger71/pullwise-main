-- Distributor rule, step 2b: no customer path adds a title the shop can't order (items.order_state 'ask' or 'hide').
-- Copies a customer already holds stay: they can lower the quantity or remove the line, not raise it. Staff can still
-- add any title they pick; All Covers from a cover the shop can order leaves out the ones it can't. With every title on
-- 'order' nothing changes. Follows are in the next migration.

-- Null when the shop can order the title. A missing order_state counts as 'order'.
create or replace function public._order_state_problem(item public.items)
returns text
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_title text := item.title || coalesce(' #' || item.issue_number, '') || coalesce(' (' || item.variant || ')', '');
begin
  if item.id is null or coalesce(item.order_state, 'order') = 'order' then
    return null;
  end if;
  if item.order_state = 'hide' then
    return v_title || ' is no longer open for pre-order.';
  end if;
  return 'We don''t order ' || v_title || ' online. Ask in store.';
end;
$$;
revoke execute on function public._order_state_problem(public.items) from public, anon, authenticated;

-- After the status, hidden, cutoff and quantity checks (so those messages stay as they are): a title the shop can't order is
-- refused for a new line, or when the quantity goes above what the line already holds.
create or replace function public._pull_list_problem(c public.customers, item public.items, qty integer, skip_line bigint default null)
returns text
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_title    text := item.title || coalesce(' #' || item.issue_number, '') || coalesce(' (' || item.variant || ')', '');
  v_max      int;
  v_existing int;
  v_email    text;
  v_digits   text;
  v_state    text;
begin
  if item.id is null or item.status <> 'pre_order' or item.hidden then
    return v_title || ' is no longer open for pre-order.';
  end if;
  if item.foc_date is not null and item.foc_date <= public.reservations_close_through() then
    return 'The order cutoff for ' || v_title || ' has passed.';
  end if;
  if qty is null or qty < 1 then
    return 'Quantity for ' || v_title || ' must be at least 1.';
  end if;
  if skip_line is null or qty > coalesce((select r.quantity from public.reservations r where r.id = skip_line), 0) then
    v_state := public._order_state_problem(item);
    if v_state is not null then
      return v_state;
    end if;
  end if;
  if c.user_id is not null then
    select nullif(lower(trim(u.email)), '') into v_email
    from auth.users u where u.id = c.user_id and u.email_confirmed_at is not null;
  else
    v_email := nullif(lower(trim(c.email)), '');
    v_digits := c.phone_digits;
  end if;
  select coalesce(max_copies_per_title, 10) into v_max from public.settings where id = 1;
  select coalesce(sum(r.quantity), 0) into v_existing
  from public.reservations r
  join public.reservation_orders o on o.id = r.order_id
  where r.item_id = item.id
    and r.status not in ('cancelled', 'released', 'not_ordered')
    and r.id is distinct from skip_line
    and (o.customer_id = c.id
      or (o.customer_id is null and v_email is not null and lower(o.email) = v_email)
      or (o.customer_id is null and v_digits is not null and o.phone_digits = v_digits));
  if v_existing + qty > v_max then
    return 'Limit is ' || v_max || ' copies per customer for ' || v_title
      || case when v_existing > 0 then ' (you already have ' || v_existing || ' on your list).' else '.' end;
  end if;
  -- Size cap (editing an existing line doesn't add one, so it is exempt).
  if skip_line is null and (
    select count(*) from public.reservations r join public.reservation_orders o on o.id = r.order_id
    where o.customer_id = c.id and r.status in ('open', 'ordered', 'reordered', 'arrived')
  ) >= 1000 then
    return 'Your pull list is full (1000 titles). Please call the shop.';
  end if;
  return null;
end;
$$;

-- Re-order lines use _reorder_problem(), which staff share, so the rule is here and not there.
create or replace function public.pull_list_set_quantity(p_line bigint, p_quantity integer)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  c    public.customers := public._pull_list_customer();
  r    public.reservations := public._pull_list_editable(c, p_line);
  item public.items;
  v_msg text;
begin
  select * into item from public.items where id = r.item_id;
  v_msg := case when r.reorder then
                  coalesce(case when p_quantity > r.quantity then public._order_state_problem(item) end,
                           public._reorder_problem(c, item, p_quantity, r.id))
                else public._pull_list_problem(c, item, p_quantity, r.id) end;
  if v_msg is not null then
    raise exception '%', v_msg using errcode = 'P0001';
  end if;
  update public.reservations set quantity = p_quantity where id = r.id;
end;
$$;

create or replace function public._reorderable(item public.items)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select item.id is not null and not item.hidden and item.status not in ('pre_order', 'canceled')
    and coalesce(item.order_state, 'order') = 'order'
    and exists (select 1 from public.categories k where k.id = item.category_id and k.slug in ('trades', 'omnibuses'));
$$;

-- A starting cover the shop can't order raises its own message; "Don't show" covers are left out, not counted as skipped.
create or replace function public.pull_list_add_variants(p_item_id bigint, p_quantity integer default 1)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  c       public.customers := public._pull_list_customer();
  base    public.items;
  item    public.items;
  v_added int := 0;
  v_skip  int := 0;
  v_msg   text;
begin
  perform public._require_order_details(c);
  select * into base from public.items where id = p_item_id;
  if base.id is null then
    raise exception 'That title isn''t available.' using errcode = 'P0001';
  end if;
  v_msg := public._order_state_problem(base);
  if v_msg is not null then
    raise exception '%', v_msg using errcode = 'P0001';
  end if;

  for item in
    select * from public.items i
    where lower(trim(i.title)) = lower(trim(base.title))
      and i.issue_number is not distinct from base.issue_number
      and i.publisher is not distinct from base.publisher
      and i.status = 'pre_order' and not i.hidden and i.order_state <> 'hide'
      and (i.variant is null or i.variant !~* '(\m1:\d+|\mINCV?\M|\mRI\M|\mRATIO\M|\mINCENTIVE\M|\m\d+\s*COPY\M)')
    order by i.variant nulls first, i.id
  loop
    -- Covers that can't be added (already listed, closed, over the copy limit, not ordered by the shop) are skipped, not errors.
    if public._pull_list_problem(c, item, p_quantity) is not null then
      v_skip := v_skip + 1;
    elsif public._pull_list_put(c, item, p_quantity, 'variant', true) is null then
      v_skip := v_skip + 1;
    else
      v_added := v_added + 1;
    end if;
  end loop;

  if v_added = 0 and v_skip = 0 then
    raise exception 'No other covers are open for that issue.' using errcode = 'P0001';
  end if;
  return jsonb_build_object('added', v_added, 'skipped', v_skip);
end;
$$;

-- A guest's reservation: the same cutoff messages as before, then the title the shop can't order.
create or replace function public.create_reservation_order(p_name text, p_phone text, p_email text, p_items jsonb, p_website text default null)
returns bigint
language plpgsql
security definer
set search_path = public
as $$
declare
  v_name     text := nullif(trim(p_name), '');
  v_phone    text := nullif(trim(p_phone), '');
  v_email    text := nullif(lower(trim(p_email)), '');
  v_digits   text;
  v_max      smallint;
  v_ip       inet := public._client_ip();
  v_order_id bigint;
  v_line     record;
  v_item     public.items;
  v_title    text;
  v_existing int;
begin
  -- Silently accept bots so they don't learn the field is a trap.
  if coalesce(p_website, '') <> '' then
    return 0;
  end if;

  if v_name is null then
    raise exception 'Please enter your name.' using errcode = 'P0001';
  end if;
  if length(v_name) > 100 then
    raise exception 'Please keep your name under 100 characters.' using errcode = 'P0001';
  end if;
  if v_phone is null then
    raise exception 'Please enter your phone number.' using errcode = 'P0001';
  end if;
  if length(v_phone) > 40 then
    raise exception 'That phone number looks too long.' using errcode = 'P0001';
  end if;
  if v_email is null then
    raise exception 'Please enter your email address.' using errcode = 'P0001';
  end if;
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or length(v_email) > 254 then
    raise exception 'That email address doesn''t look right.' using errcode = 'P0001';
  end if;
  if jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'Your reservation list is empty.' using errcode = 'P0001';
  end if;
  if jsonb_array_length(p_items) > 50 then
    raise exception 'That''s a lot of titles for one order — please call the shop.' using errcode = 'P0001';
  end if;

  if not public.form_rate_take('reservation', '', v_ip, 10, interval '10 minutes', 100, interval '1 hour') then
    raise exception 'Too many reservations in a short time — please try again later or call the shop.' using errcode = 'P0001';
  end if;

  select max_copies_per_title into v_max from public.settings where id = 1;
  v_max := coalesce(v_max, 10);
  v_digits := nullif(regexp_replace(coalesce(v_phone, ''), '\D', '', 'g'), '');

  insert into public.reservation_orders (name, phone, email, client_ip)
  values (v_name, v_phone, v_email, v_ip)
  returning id into v_order_id;

  for v_line in
    select (e ->> 'item_id')::bigint as item_id, sum((e ->> 'quantity')::int) as quantity
    from jsonb_array_elements(p_items) e
    group by 1
  loop
    select * into v_item from public.items where id = v_line.item_id;
    v_title := coalesce(v_item.title || coalesce(' #' || v_item.issue_number, ''), 'One of those titles');

    if v_item.id is null or v_item.status <> 'pre_order' or v_item.hidden then
      raise exception '% is no longer open for pre-order — please remove it from your list.', v_title using errcode = 'P0001';
    end if;
    -- Reservations close at midnight (shop time) on the Saturday before FOC (usually a
    -- Monday), so the shop has time to collect the reservations and place the order.
    if v_item.foc_date is not null and v_item.foc_date <= public.reservations_close_through() then
      raise exception 'Reservations for % have closed — please remove it from your list.', v_title using errcode = 'P0001';
    end if;
    -- A title the shop can't order ("Don't show" reads as no longer open; "Ask in store" says to ask).
    if v_item.order_state = 'hide' then
      raise exception '% is no longer open for pre-order — please remove it from your list.', v_title using errcode = 'P0001';
    elsif v_item.order_state = 'ask' then
      raise exception 'We don''t order % online. Please remove it from your list and ask in store.', v_title using errcode = 'P0001';
    end if;
    if v_line.quantity is null or v_line.quantity < 1 then
      raise exception 'Quantity for % must be at least 1.', v_title using errcode = 'P0001';
    end if;

    -- Per-customer, per-title copy limit (matched on phone digits or email), counting earlier orders.
    v_title := public._guest_copy_problem(v_item, v_line.quantity::int, v_digits, v_email, v_order_id);
    if v_title is not null then
      raise exception '%', v_title using errcode = 'P0001';
    end if;

    insert into public.reservations (order_id, item_id, quantity)
    values (v_order_id, v_item.id, v_line.quantity);
  end loop;

  return v_order_id;
end;
$$;

-- Staff can add a title the shop can't order: the screen asks first (admin/unorderable.js). All Covers from a cover the shop
-- can order leaves out the other covers it can't; from one it can't, staff said yes to the question, so every cover is added.
-- "unorderable" counts the covers the shop can't order either way: those left out, or those added.
create or replace function public.staff_pull_list_add(p_customer bigint, p_item_id bigint, p_quantity integer default 1, p_all_covers boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  c        public.customers;
  base     public.items;
  item     public.items;
  v_order  bigint;
  v_line   bigint;
  v_added  int := 0;
  v_skip   int := 0;
  v_closed int := 0;
  v_unorderable int := 0;
begin
  if not public.is_staff() then
    raise exception 'Staff only.' using errcode = '42501';
  end if;
  if p_quantity is null or p_quantity < 1 or p_quantity > 100 then
    raise exception 'Quantity must be between 1 and 100.' using errcode = 'P0001';
  end if;
  select * into c from public.customers where id = p_customer;
  if c.id is null then
    raise exception 'That customer no longer exists.' using errcode = 'P0001';
  end if;
  select * into base from public.items where id = p_item_id;
  if base.id is null then
    raise exception 'That title isn''t available.' using errcode = 'P0001';
  end if;

  for item in
    select * from public.items i
    where i.status in ('pre_order', 'coming_soon') and not i.hidden
      and case when p_all_covers then
            lower(trim(i.title)) = lower(trim(base.title))
            and i.issue_number is not distinct from base.issue_number
            and i.publisher is not distinct from base.publisher
            and (i.variant is null or i.id = base.id
                 or i.variant !~* '(\m1:\d+|\mINCV?\M|\mRI\M|\mRATIO\M|\mINCENTIVE\M|\m\d+\s*COPY\M)')
          else i.id = base.id end
    order by i.variant nulls first, i.id
  loop
    if exists (
      select 1 from public.reservations r join public.reservation_orders o on o.id = r.order_id
      where r.item_id = item.id and o.customer_id = c.id and r.status not in ('cancelled', 'released')
    ) then
      v_skip := v_skip + 1;
      continue;
    end if;
    if coalesce(item.order_state, 'order') <> 'order' then
      v_unorderable := v_unorderable + 1;
      if coalesce(base.order_state, 'order') = 'order' then
        continue; -- another cover of an issue whose picked cover can be ordered: left out
      end if;
    end if;

    v_order := public._pull_list_order(c);
    insert into public.reservations (order_id, item_id, quantity, source)
    values (v_order, item.id, p_quantity, 'staff')
    on conflict (order_id, item_id) do update
      set quantity = excluded.quantity, source = 'staff', status = 'open', arrived_on = null, created_at = now()
    returning id into v_line;
    delete from public.pull_list_exclusions where customer_id = c.id and item_id = item.id;

    insert into public.pull_list_log (customer_id, reservation_id, action, detail)
    values (c.id, v_line, 'added', item.title || coalesce(' #' || item.issue_number, '') || coalesce(' · ' || item.variant, '') || ' × ' || p_quantity);

    v_added := v_added + 1;
    if item.foc_date is not null and item.foc_date <= public.reservations_close_through() then
      v_closed := v_closed + 1;
    end if;
  end loop;

  if v_added = 0 and v_skip = 0 then
    raise exception 'That title isn''t open for pre-order.' using errcode = 'P0001';
  end if;
  return jsonb_build_object('added', v_added, 'skipped', v_skip, 'closed', v_closed, 'unorderable', v_unorderable);
end;
$$;
