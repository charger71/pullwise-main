-- Distributor settings, step 2c, task 2 (docs/superpowers/plans/2026-12-14-distributor-settings-step-2c.md): what Shop Settings →
-- Distributors reads and saves. Owners only.
--  * distributor_settings() is everything the tab shows, distributor_publishers() the publishers to pick from, and
--    distributor_off_preview() what turning a distributor off would do. They work with the rule off too.
--  * set_shop_distributor(), set_shop_distributor_order() and set_shop_publisher_choice() save one change, write the history and put
--    the rule's new answers on the titles, all in one transaction: an error undoes everything. Refused while the rule is off.
--  * Only overrides are stored. Back to the default means the stored value is deleted, so the shop follows later changes to it.
--  * The history is in staff_audit, as table distributor_settings. The functions write it themselves: one row per change, with the
--    values as the owner knows them ("default", "ranked"), which table triggers couldn't give.
-- Every save takes the distributor_rule row first, before it reads a setting, and titles after it, as apply_order_choices does
-- (20270505000000_order_choices.sql). So saves, the run after the hourly copy and Mark ordered take turns.

-- Copies of a title were sent to a distributor and it isn't out yet: the latest order sent for some location has copies, read as
-- _title_locked reads it. Copies marked ordered by hand don't count.
create function public._title_sent(p_item bigint)
returns boolean
language sql stable set search_path = public
as $$
  select exists (select 1 from public.items i where i.id = p_item and i.status in ('pre_order', 'coming_soon', 'new_this_wednesday', 'canceled'))
     and exists (
       select 1 from (
         select distinct on (o.location_id) l.quantity
         from public.order_submission_lines l join public.order_submissions o on o.id = l.submission_id
         where l.item_id = p_item
         order by o.location_id, o.submitted_at desc, o.id desc
       ) t where t.quantity > 0);
$$;
revoke execute on function public._title_sent(bigint) from public, anon, authenticated;

-- The publishers of the shop's titles, one row per publisher_key: the name as analytics_publisher_demand picks it, every spelling
-- (most used first) and the titles. Titles without a publisher are left out. A key is worked out once per spelling, not per title.
create function public._publisher_names()
returns table (key text, name text, spellings text[], titles int)
language sql stable set search_path = public
as $$
  with s as materialized ( -- or the planner works out a key for every title
    select btrim(i.publisher) as spelling, count(*) as titles from public.items i where i.publisher is not null group by 1
  )
  select k.key,
         coalesce(public.publisher_family(k.key), (array_agg(s.spelling order by length(s.spelling), s.spelling = upper(s.spelling), s.spelling))[1]),
         array_agg(s.spelling order by s.titles desc, s.spelling), sum(s.titles)::int
  from s cross join lateral (select public.publisher_key(s.spelling) as key) k
  where k.key is not null
  group by k.key;
$$;
revoke execute on function public._publisher_names() from public, anon, authenticated;

-- Everything the Distributors tab shows. mode and rank are the ones in effect, set_mode and set_rank the shop's own or null. The
-- distributors are in the order the rule tries them (order_choices). mode comes from _distributor_state, so a closed distributor
-- is ask_in_store unless the shop hides it. A publisher's choice is a distributor, ranked (the order of preference decides) or,
-- for trades, issues (the same as its issues).
create function public.distributor_settings()
returns jsonb
language plpgsql stable security definer set search_path = public
as $$
begin
  if not public.is_owner() then
    raise exception 'Owners only.' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'enabled', coalesce((select enabled from public.distributor_rule where id = 1), false),
    'distributors', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'key', d.key, 'name', d.name, 'status', d.status, 'titles', coalesce(t.titles, 0),
               'mode', case public._distributor_state(d.key) when 'ask' then 'ask_in_store' else public._distributor_state(d.key) end, 'set_mode', s.mode,
               'rank', coalesce(s.rank, d.default_rank), 'set_rank', s.rank)
             order by coalesce(s.rank, d.default_rank) nulls last, d.default_rank nulls last, d.key), '[]')
      from public.distributors d
      left join public.shop_distributors s on s.distributor = d.key
      left join (
        select l.distributor, count(distinct l.item_id) as titles
        from public.item_listings l join public.items i on i.id = l.item_id
        where l.withdrawn_on is null and not i.hidden and i.status <> 'canceled'
        group by l.distributor
      ) t on t.distributor = d.key
      where d.key <> 'other'),
    'publishers', (
      with c as ( -- the shop's choice where it has one, else the catalog's default, which may have been taken back (null)
        select coalesce(s.publisher_key, p.publisher_key) as key, coalesce(s.format, p.format) as format, s.publisher_key is not null as set,
               coalesce(s.distributor, 'ranked') as chosen, p.distributor as fallback
        from public.shop_publisher_choices s
        full join public.distributor_publisher_defaults p on p.publisher_key = s.publisher_key and p.format = s.format
        where s.publisher_key is not null or p.distributor is not null
      ), p as (
        select f.key, jsonb_object_agg(f.format, jsonb_build_object(
                 'choice', case when c.set then c.chosen else coalesce(c.fallback, f.none) end,
                 'default', coalesce(c.fallback, f.none), 'set', coalesce(c.set, false))) as choices
        from (select k.key, v.format, v.none from (select distinct key from c) k, (values ('issues', 'ranked'), ('trades', 'issues')) v (format, none)) f
        left join c on c.key = f.key and c.format = f.format
        group by f.key
      )
      select coalesce(jsonb_agg(jsonb_build_object('key', p.key, 'name', x.name, 'spellings', coalesce(to_jsonb(n.spellings), '[]')) || p.choices
                                order by lower(x.name), p.key), '[]')
      from p
      left join public._publisher_names() n on n.key = p.key
      cross join lateral (select coalesce(n.name, public.publisher_family(p.key), p.key) as name) x),
    'last', (
      select jsonb_build_object('at', a.created_at, 'by', a.staff_name)
      from public.staff_audit a where a.table_name = 'distributor_settings' order by a.created_at desc, a.id desc limit 1));
end;
$$;
revoke execute on function public.distributor_settings() from public, anon;
grant execute on function public.distributor_settings() to authenticated;

-- Every publisher in the shop's titles, by name, for adding a choice.
create function public.distributor_publishers()
returns table (key text, name text, titles int)
language plpgsql stable security definer set search_path = public
as $$
begin
  if not public.is_owner() then
    raise exception 'Owners only.' using errcode = '42501';
  end if;
  return query select n.key, n.name, n.titles from public._publisher_names() n order by lower(n.name), n.key;
end;
$$;
revoke execute on function public.distributor_publishers() from public, anon;
grant execute on function public.distributor_publishers() to authenticated;

-- What stops being orderable if the shop stops ordering from a distributor. titles: the ones it lists; also: how many of them each
-- other distributor the shop orders from lists too, also_total together; only: nobody else. The reservations and store copies
-- are the open ones on those only titles, without titles already sent, whose copies are coming. A customer counts once, and each
-- guest order once. last_one: no other distributor is left to order from.
-- One pass over the listings, never a lookup per title.
create function public.distributor_off_preview(p_distributor text)
returns jsonb
language plpgsql stable security definer set search_path = public
as $$
begin
  if not public.is_owner() then
    raise exception 'Owners only.' using errcode = '42501';
  end if;
  if not exists (select 1 from public.distributors d where d.key = p_distributor and d.key <> 'other' and d.status <> 'coming_soon') then
    raise exception 'Pick a distributor.' using errcode = 'P0001';
  end if;
  return (
    with u as ( -- the others the shop orders from
      select d.key, d.name, row_number() over (order by coalesce(s.rank, d.default_rank) nulls last, d.default_rank nulls last, d.key) as n
      from public.distributors d left join public.shop_distributors s on s.distributor = d.key
      where d.key not in (p_distributor, 'other') and public._distributor_state(d.key) = 'order'
    ), l as materialized (
      select l.item_id, l.distributor, u.key is not null as usable, i.status
      from public.item_listings l
      join public.items i on i.id = l.item_id
      left join u on u.key = l.distributor
      where l.withdrawn_on is null and not i.hidden and i.status <> 'canceled'
    ), t as materialized (
      select l.item_id, bool_or(l.usable) as also, min(l.status) in ('pre_order', 'coming_soon', 'new_this_wednesday') as not_out
      from l group by l.item_id having bool_or(l.distributor = p_distributor)
    ), sent as ( -- _title_sent for all of them at once
      select distinct x.item_id
      from (
        select distinct on (sl.item_id, o.location_id) sl.item_id, sl.quantity
        from public.order_submission_lines sl join public.order_submissions o on o.id = sl.submission_id
        order by sl.item_id, o.location_id, o.submitted_at desc, o.id desc
      ) x where x.quantity > 0
    ), waits as materialized (
      select t.item_id from t where not t.also and not (t.not_out and exists (select 1 from sent where sent.item_id = t.item_id))
    ), r as (
      select count(distinct o.customer_id) + count(distinct o.id) filter (where o.customer_id is null) as customers, coalesce(sum(r.quantity), 0) as copies
      from waits join public.reservations r on r.item_id = waits.item_id and r.status = 'open'
      join public.reservation_orders o on o.id = r.order_id
    )
    select jsonb_build_object(
      'titles', (select count(*) from t),
      'also', (select coalesce(jsonb_agg(jsonb_build_object('name', a.name, 'titles', a.titles) order by a.n), '[]')
               from (select u.name, u.n, count(distinct l.item_id) as titles
                     from t join l on l.item_id = t.item_id join u on u.key = l.distributor
                     group by u.name, u.n) a),
      'also_total', (select count(*) from t where t.also),
      'only', (select count(*) from t where not t.also),
      'customers', r.customers,
      'copies', r.copies,
      'store_copies', (select coalesce(sum(s.quantity), 0) from waits join public.shop_order_lines s on s.item_id = waits.item_id and s.status = 'open'),
      'last_one', not exists (select 1 from u))
    from r);
end;
$$;
revoke execute on function public.distributor_off_preview(text) from public, anon;
grant execute on function public.distributor_off_preview(text) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------------
-- Saving
-- ---------------------------------------------------------------------------------------------------------------------

-- The start of every save: an owner, with the rule on and held until the save ends. What the save reads after this is what
-- whoever held the rule left.
create function public._distributor_settings_hold()
returns void
language plpgsql set search_path = public
as $$
begin
  if not public.is_owner() then
    raise exception 'Owners only.' using errcode = '42501';
  end if;
  perform 1 from public.distributor_rule where id = 1 and enabled for update;
  if not found then
    raise exception 'Distributor choices aren''t turned on for this shop yet.' using errcode = 'P0001';
  end if;
end;
$$;
revoke execute on function public._distributor_settings_hold() from public, anon, authenticated;

-- The end of every save: the history (nothing for a save that changed nothing), the titles, and the answer for the screen.
-- p_changes: [{ key, label, changed: { what: { from, to } } }], as staff_audit.summary has it.
create function public._distributor_settings_save(p_changes jsonb)
returns jsonb
language plpgsql set search_path = public
as $$
declare
  v_moved int;
begin
  if jsonb_array_length(p_changes) > 0 then
    insert into public.staff_audit (user_id, staff_name, table_name, action, row_count, summary)
    values (auth.uid(), (select name from public.staff where user_id = auth.uid()), 'distributor_settings', 'update', jsonb_array_length(p_changes), p_changes);
  end if;
  v_moved := public.apply_order_choices();
  return jsonb_build_object('moved', v_moved, 'settings', public.distributor_settings());
end;
$$;
revoke execute on function public._distributor_settings_save(jsonb) from public, anon, authenticated;

-- What the shop does with a distributor's titles: order, ask_in_store or hide; null for the default.
create function public.set_shop_distributor(p_distributor text, p_mode text)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  v_name text;
  v_old  text;
begin
  perform public._distributor_settings_hold();
  select d.name into v_name from public.distributors d where d.key = p_distributor and d.key <> 'other' and d.status <> 'coming_soon';
  if not found then
    raise exception 'Pick a distributor.' using errcode = 'P0001';
  end if;
  if p_mode not in ('order', 'ask_in_store', 'hide') then
    raise exception 'Pick order, ask_in_store or hide.' using errcode = 'P0001';
  end if;
  select s.mode into v_old from public.shop_distributors s where s.distributor = p_distributor;
  insert into public.shop_distributors (distributor, mode) values (p_distributor, p_mode)
  on conflict (distributor) do update set mode = excluded.mode;
  delete from public.shop_distributors where mode is null and rank is null;
  return public._distributor_settings_save(case when v_old is not distinct from p_mode then '[]' else
    jsonb_build_array(jsonb_build_object('key', p_distributor, 'label', v_name,
      'changed', jsonb_build_object('mode', jsonb_build_object('from', coalesce(v_old, 'default'), 'to', coalesce(p_mode, 'default'))))) end);
end;
$$;
revoke execute on function public.set_shop_distributor(text, text) from public, anon;
grant execute on function public.set_shop_distributor(text, text) to authenticated;

-- The order of preference: every distributor the shop orders from, once, the first choice first; null for the default order. One that
-- the shop doesn't order from keeps the rank it had, for when it is turned back on.
create function public.set_shop_distributor_order(p_keys text[])
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  v_changes jsonb;
begin
  perform public._distributor_settings_hold();
  if p_keys is not null and (
       select array_agg(d.key order by d.key) from public.distributors d where d.key <> 'other' and public._distributor_state(d.key) = 'order')
     is distinct from (select array_agg(k order by k) from unnest(p_keys) k) then
    raise exception 'The list of distributors changed. Refresh and try again.' using errcode = 'P0001';
  end if;
  with n as (
    select d.key, d.name, s.rank as was, case when p_keys is null then null else coalesce(array_position(p_keys, d.key), s.rank) end as rank
    from public.distributors d left join public.shop_distributors s on s.distributor = d.key
  ), saved as (
    insert into public.shop_distributors (distributor, rank) select n.key, n.rank from n where n.rank is distinct from n.was
    on conflict (distributor) do update set rank = excluded.rank
  )
  select coalesce(jsonb_agg(jsonb_build_object('key', n.key, 'label', n.name, 'changed', jsonb_build_object('rank', jsonb_build_object(
           'from', coalesce(to_jsonb(n.was), '"default"'), 'to', coalesce(to_jsonb(n.rank), '"default"')))) order by coalesce(n.rank, n.was), n.key), '[]')
  into v_changes from n where n.rank is distinct from n.was;
  delete from public.shop_distributors where mode is null and rank is null;
  return public._distributor_settings_save(v_changes);
end;
$$;
revoke execute on function public.set_shop_distributor_order(text[]) from public, anon;
grant execute on function public.set_shop_distributor_order(text[]) to authenticated;

-- Which distributor a publisher's issues or trades come from when more than one lists a title: a distributor, ranked (the order of
-- preference decides, whatever the default says) or default. p_publisher is a key from distributor_publishers() or
-- distributor_settings(); a choice for a publisher that is in neither any more can only be removed.
create function public.set_shop_publisher_choice(p_publisher text, p_format text, p_choice text)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  v_name text;
  v_old  text;
begin
  perform public._distributor_settings_hold();
  if p_format is null or p_format not in ('issues', 'trades') then
    raise exception 'Pick issues or trades.' using errcode = 'P0001';
  end if;
  select coalesce(c.distributor, 'ranked') into v_old from public.shop_publisher_choices c where c.publisher_key = p_publisher and c.format = p_format;
  select n.name into v_name from public._publisher_names() n where n.key = p_publisher;
  if p_publisher is null
     or (v_name is null and not (p_choice is not distinct from 'default' and v_old is not null)
         and not exists (select 1 from public.distributor_publisher_defaults p where p.publisher_key = p_publisher and p.distributor is not null)) then
    raise exception 'Pick a publisher.' using errcode = 'P0001';
  end if;
  if p_choice is null or (p_choice not in ('default', 'ranked')
     and not exists (select 1 from public.distributors d where d.key = p_choice and d.key <> 'other' and d.status <> 'coming_soon')) then
    raise exception 'Pick a distributor.' using errcode = 'P0001';
  end if;
  if p_choice = 'default' then
    delete from public.shop_publisher_choices where publisher_key = p_publisher and format = p_format;
  else
    insert into public.shop_publisher_choices (publisher_key, format, distributor) values (p_publisher, p_format, nullif(p_choice, 'ranked'))
    on conflict (publisher_key, format) do update set distributor = excluded.distributor;
  end if;
  return public._distributor_settings_save(case when coalesce(v_old, 'default') = p_choice then '[]' else
    jsonb_build_array(jsonb_build_object('key', p_publisher, 'label', coalesce(v_name, public.publisher_family(p_publisher), p_publisher),
      'changed', jsonb_build_object(p_format, jsonb_build_object('from', coalesce(v_old, 'default'), 'to', p_choice)))) end);
end;
$$;
revoke execute on function public.set_shop_publisher_choice(text, text, text) from public, anon;
grant execute on function public.set_shop_publisher_choice(text, text, text) to authenticated;

-- default and ranked mean something in a publisher choice, so no distributor may take them as its key. Last, so distributors is
-- locked as briefly as can be.
alter table public.distributors drop constraint distributors_key_reserved;
alter table public.distributors add constraint distributors_key_reserved check (key not in ('none', 'all', 'default', 'ranked'));
