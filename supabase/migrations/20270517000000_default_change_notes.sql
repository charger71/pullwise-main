-- Catalog distributor defaults, step 2d, task 2 (docs/superpowers/plans/2026-12-15-catalog-distributor-defaults-step-2d.md):
-- what a change to the catalog's defaults does in one shop, and the note the shop keeps of it. Runs in every database.
--  * Effective choices: what the shop actually uses for the order and for a publisher's issues or trades, read exactly as
--    order_choices() reads them. A change reaches a shop when its rule is on and the effective value of the setting it
--    changes differs between the change's "from" and "to" defaults.
--  * default_change_preview(): the reach job (step 2d, task 3) asks each shop what a change would do there. The shop tries
--    the new defaults in a block it rolls back and asks _order_moves(), which moves titles, so the count can't disagree with
--    what the hourly run would do. It waits at most 5 s for a defaults row the hourly copy is writing, then gives up.
--  * The hourly copy carries the catalog's default_changes rows here (catalog_apply_default_changes()). Once a change's new
--    defaults have all arrived, settle_default_changes() works out what it changed for this shop and keeps a note; staff see
--    the notes with something in them until they dismiss them (admin_startup().default_notes).
-- Nothing here moves a title or holds the distributor_rule row: titles move only by the hourly copy and refresh_order_choices().

-- What the shop uses: { order: [keys], "<publisher>:issues": distributor | ranked, "<publisher>:trades": distributor | ranked
-- | issues }, for the publisher keys given. order is the distributors the shop orders from, first choice first, ranked as
-- order_choices() ranks them; a publisher format is read as order_choices()'s pc and picked steps read it.
create function public._effective_choices(p_keys text[])
returns jsonb
language sql stable set search_path = public
as $$
  with pc as ( -- as in order_choices()
    select coalesce(s.publisher_key, p.publisher_key) as publisher_key, coalesce(s.format, p.format) as format,
           case when s.publisher_key is not null then s.distributor else p.distributor end as distributor,
           s.publisher_key is not null or p.distributor is not null as set_here
    from public.shop_publisher_choices s
    full join public.distributor_publisher_defaults p on p.publisher_key = s.publisher_key and p.format = s.format
  ), k as (
    select distinct k.key, regexp_replace(k.key, ':[^:]*$', '') as publisher, substring(k.key from ':([^:]*)$') as format
    from unnest(p_keys) k (key) where k.key ~ '^.+:(issues|trades)$'
  )
  select jsonb_build_object('order', (
           select coalesce(jsonb_agg(d.key order by coalesce(s.rank, d.default_rank) nulls last, d.default_rank nulls last, d.key), '[]')
           from public.distributors d left join public.shop_distributors s on s.distributor = d.key
           where d.key <> 'other' and d.status = 'active' and coalesce(s.mode, 'order') = 'order'))
      || coalesce((
           select jsonb_object_agg(k.key, case
                    when k.format = 'issues' then coalesce(n.distributor, 'ranked')
                    when t.set_here then coalesce(t.distributor, 'ranked') -- trades use their own row when there is one
                    else 'issues' end)
           from k
           left join pc n on n.publisher_key = k.publisher and n.format = 'issues'
           left join pc t on t.publisher_key = k.publisher and t.format = 'trades'), '{}');
$$;
revoke execute on function public._effective_choices(text[]) from public, anon, authenticated;

-- The keys of the settings some changes touch: order, or "<publisher>:<issues|trades>".
create function public._change_key(p_change jsonb)
returns text
language sql immutable set search_path = public
as $$
  select case when p_change ->> 'what' = 'order' then 'order' else (p_change ->> 'publisher') || ':' || (p_change ->> 'what') end;
$$;
revoke execute on function public._change_key(jsonb) from public, anon, authenticated;

-- Writes the from or to side of each change into the defaults. Only ever called inside a block that is then rolled back.
-- The order sets each listed distributor's default_rank to its place in the list. A publisher row is updated where there is
-- one, so no identity value is used up; inserted where there is none.
create function public._with_defaults(p_changes jsonb, p_side text)
returns void
language plpgsql set search_path = public
as $$
declare
  c jsonb;
begin
  if p_side is null or p_side not in ('from', 'to') then
    raise exception 'Pick from or to.' using errcode = 'P0001';
  end if;
  for c in select t.ch from jsonb_array_elements(p_changes) as t (ch) loop
    if c ->> 'what' = 'order' then
      update public.distributors d set default_rank = t.n
      from jsonb_array_elements_text(c -> p_side) with ordinality as t (key, n)
      where d.key = t.key and d.default_rank is distinct from t.n;
    else
      update public.distributor_publisher_defaults p set distributor = c ->> p_side
      where p.publisher_key = c ->> 'publisher' and p.format = c ->> 'what' and p.distributor is distinct from c ->> p_side;
      if not found and not exists (select 1 from public.distributor_publisher_defaults p
                                   where p.publisher_key = c ->> 'publisher' and p.format = c ->> 'what') then
        insert into public.distributor_publisher_defaults (publisher_key, format, distributor)
        values (c ->> 'publisher', c ->> 'what', c ->> p_side);
      end if;
    end if;
  end loop;
end;
$$;
revoke execute on function public._with_defaults(jsonb, text) from public, anon, authenticated;

-- What a change would do here: { rule_on, reached: [the changes that reach this shop], titles, customers, copies }. titles
-- counts the titles the change itself would move (those the rule would move after it and not before: a title already waiting
-- to move, held or locked isn't the change's doing); customers and copies count the open lines on them, as
-- distributor_off_preview() counts them. Writes nothing: the new defaults are tried in a block that is rolled back. A defaults
-- row another transaction is writing (the hourly copy) is waited for at most 5 s, then the call fails with lock_not_available.
-- It runs the whole rule twice, and the job calls it through the Data API, which would stop it after 8 s. The API applies a
-- statement_timeout from the function's header before it makes the call; one set in the body would come too late.
create function public.default_change_preview(p_changes jsonb)
returns jsonb
language plpgsql security definer set search_path = public set statement_timeout = '60s'
as $$
declare
  v_keys    text[];
  v_before  jsonb;
  v_after   jsonb;
  v_moving  bigint[];
  v_moves   bigint[];
  v_reached jsonb;
  v_lines   record;
begin
  if jsonb_typeof(p_changes) is distinct from 'array' then
    raise exception 'Send the changes as a list.' using errcode = 'P0001';
  end if;
  if not coalesce((select r.enabled from public.distributor_rule r where r.id = 1), false) then
    return jsonb_build_object('rule_on', false, 'reached', '[]'::jsonb, 'titles', 0, 'customers', 0, 'copies', 0);
  end if;
  select array_agg(public._change_key(t.ch)) into v_keys from jsonb_array_elements(p_changes) as t (ch);

  begin
    perform set_config('lock_timeout', '5s', true); -- undone with the block
    v_before := public._effective_choices(v_keys);
    select coalesce(array_agg(m.item_id), '{}') into v_moving from public._order_moves(null) m where m.differs and not m.locked;
    perform public._with_defaults(p_changes, 'to');
    v_after := public._effective_choices(v_keys);
    select coalesce(array_agg(x.item_id), '{}') into v_moves
    from (select m.item_id from public._order_moves(null) m where m.differs and not m.locked
          except
          select unnest(v_moving)) x;
    raise exception 'rolled back' using errcode = 'PWDC1';
  exception when sqlstate 'PWDC1' then
    null; -- the defaults are back as they were; the values read above stay
  end;

  select coalesce(jsonb_agg(t.ch order by t.n), '[]') into v_reached
  from jsonb_array_elements(p_changes) with ordinality as t (ch, n)
  where v_before -> public._change_key(t.ch) is distinct from v_after -> public._change_key(t.ch);

  with sent as ( -- _title_sent for these titles, as distributor_off_preview() works it out
    select distinct x.item_id
    from (
      select distinct on (sl.item_id, o.location_id) sl.item_id, sl.quantity
      from public.order_submission_lines sl join public.order_submissions o on o.id = sl.submission_id
      where sl.item_id = any (v_moves)
      order by sl.item_id, o.location_id, o.submitted_at desc, o.id desc
    ) x join public.items i on i.id = x.item_id and i.status in ('pre_order', 'coming_soon', 'new_this_wednesday')
    where x.quantity > 0
  ), lines as (
    select r.item_id, r.quantity, r.reorder, o.id as order_id, o.customer_id
    from public.reservations r join public.reservation_orders o on o.id = r.order_id
    where r.status = 'open' and r.item_id = any (v_moves)
  )
  select count(distinct lines.customer_id) + count(distinct lines.order_id) filter (where lines.customer_id is null) as customers,
         coalesce(sum(lines.quantity), 0) as copies
  into v_lines
  from lines
  where lines.reorder or not exists (select 1 from sent where sent.item_id = lines.item_id);

  return jsonb_build_object('rule_on', true, 'reached', v_reached, 'titles', cardinality(v_moves),
                            'customers', v_lines.customers, 'copies', v_lines.copies);
end;
$$;
revoke execute on function public.default_change_preview(jsonb) from public, anon, authenticated;
grant execute on function public.default_change_preview(jsonb) to service_role;

-- When this shop first copied a change row: a change that reaches the shop long after the catalog applied it (a new shop, or
-- one whose copy was stopped) settles with nothing, as it is old news there. Null in the catalog, which writes its own rows.
alter table public.default_changes add column copied_at timestamptz;
comment on column public.default_changes.copied_at is 'When this shop first copied the row (catalog_apply_default_changes()); never updated. Null in the catalog.';

-- The hourly copy of the catalog's default_changes rows: [{ id, changes, changed_at }], upserted by id (the catalog's id, so a
-- note keeps pointing at the same change). Shaped as the other catalog_apply_* answers.
create function public.catalog_apply_default_changes(p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  r       record;
  v_ins   int := 0;
  v_upd   int := 0;
  v_same  int := 0;
  v_fail  int := 0;
  v_error text;
begin
  for r in
    select * from jsonb_to_recordset(p_rows) as x(id bigint, changes jsonb, changed_at timestamptz)
  loop
    begin
      if exists (select 1 from public.default_changes c where c.id = r.id) then
        update public.default_changes c set changes = r.changes, changed_at = r.changed_at
        where c.id = r.id and (c.changes, c.changed_at) is distinct from (r.changes, r.changed_at);
        if found then v_upd := v_upd + 1; else v_same := v_same + 1; end if;
      else
        insert into public.default_changes (id, changes, changed_at, copied_at) overriding system value
        values (r.id, r.changes, coalesce(r.changed_at, now()), now());
        v_ins := v_ins + 1;
      end if;
    exception when others then
      v_fail := v_fail + 1;
      v_error := coalesce(v_error, format('default change %s: %s', r.id, sqlerrm));
    end;
  end loop;
  return jsonb_build_object('inserted', v_ins, 'updated', v_upd, 'unchanged', v_same, 'failed', v_fail, 'error', v_error);
end;
$$;
revoke execute on function public.catalog_apply_default_changes(jsonb) from public, anon, authenticated;
grant execute on function public.catalog_apply_default_changes(jsonb) to service_role;

-- One row per change this shop has settled: what it changed here (empty when nothing, or the rule was off), and whether staff
-- dismissed the note.
create table public.default_change_notes (
  change_id bigint primary key references public.default_changes (id) on delete cascade,
  settled_at timestamptz not null default now(),
  reached jsonb not null default '[]',
  publishers jsonb not null default '[]',
  dismissed_at timestamptz,
  dismissed_by uuid
);
comment on table public.default_change_notes is 'What each change to the catalog''s distributor defaults changed for this shop, written by settle_default_changes().';
comment on column public.default_change_notes.reached is 'The changes (as in default_changes.changes) whose setting this shop uses: [] when none, or the rule was off.';
comment on column public.default_change_notes.publishers is 'The publishers in reached, by name, as the note was written: [{ key, name }].';
comment on column public.default_change_notes.dismissed_at is 'When staff dismissed the note (dismiss_default_change()).';
alter table public.default_change_notes enable row level security;
create policy "staff read default change notes" on public.default_change_notes for select to authenticated using ((select public.is_staff()));
revoke all on public.default_change_notes from anon, authenticated;
grant select on public.default_change_notes to authenticated;

-- The publishers some changes are about, for a note: [{ key, name }], named as distributor_publishers() names them (both read
-- _publisher_names()); when the shop has none of their titles, by family name, then key, as distributor_settings() does. Saved with the note: distributor_publishers() is for
-- owners, every staff member sees the note, and reading the names goes through all titles. [] without reading them when no
-- change is about a publisher.
create function public._change_publishers(p_changes jsonb)
returns jsonb
language plpgsql stable set search_path = public
as $$
declare
  v_keys text[] := array(select distinct t.ch ->> 'publisher' from jsonb_array_elements(p_changes) as t (ch) where t.ch ->> 'publisher' is not null);
begin
  if cardinality(v_keys) = 0 then
    return '[]';
  end if;
  return (select jsonb_agg(jsonb_build_object('key', k.key, 'name', coalesce(n.name, public.publisher_family(k.key), k.key)) order by k.key)
          from unnest(v_keys) as k (key) left join public._publisher_names() n on n.key = k.key);
end;
$$;
revoke execute on function public._change_publishers(jsonb) from public, anon, authenticated;

-- After each copy: settles the changes that have arrived, oldest first, and returns how many. A change whose new defaults
-- have all arrived gets the changes that reach this shop: their effective value differs between the "from" defaults and the
-- ones the shop has now, worked out in a block that is rolled back; none with the rule off. One whose defaults haven't all
-- arrived waits for the next copy, unless a newer change exists or it is a week old: then nothing reached the shop. One the
-- shop first copied more than 24 hours after the catalog applied it settles with nothing too, so a late copy shows no note.
create function public.settle_default_changes()
returns int
language plpgsql security definer set search_path = public
as $$
declare
  c         public.default_changes;
  v_rule    boolean := coalesce((select r.enabled from public.distributor_rule r where r.id = 1), false);
  v_now     jsonb;
  v_order   jsonb;
  v_keys    text[];
  v_current jsonb;
  v_from    jsonb;
  v_reached jsonb;
  n         int := 0;
begin
  for c in
    select x.* from public.default_changes x
    where not exists (select 1 from public.default_change_notes d where d.change_id = x.id)
    order by x.id
  loop
    if c.copied_at is not null and c.changed_at < c.copied_at - interval '24 hours' then
      insert into public.default_change_notes (change_id, reached) values (c.id, '[]') on conflict (change_id) do nothing;
      if found then n := n + 1; end if;
      continue;
    end if;
    v_now := public._defaults_now();
    select coalesce(jsonb_agg(r.key order by r.value::int, r.key), '[]') into v_order
    from jsonb_each(v_now -> 'ranks') r where jsonb_typeof(r.value) = 'number';

    if not exists (select 1 from jsonb_array_elements(c.changes) as t (ch)
                   where case when t.ch ->> 'what' = 'order' then t.ch -> 'to' is distinct from v_order
                              else v_now -> 'publishers' ->> public._change_key(t.ch) is distinct from t.ch ->> 'to' end) then
      v_reached := '[]';
      if v_rule then
        select array_agg(public._change_key(t.ch)) into v_keys from jsonb_array_elements(c.changes) as t (ch);
        begin
          v_current := public._effective_choices(v_keys);
          perform public._with_defaults(c.changes, 'from');
          v_from := public._effective_choices(v_keys);
          raise exception 'rolled back' using errcode = 'PWDC1';
        exception when sqlstate 'PWDC1' then
          null;
        end;
        select coalesce(jsonb_agg(t.ch order by t.n), '[]') into v_reached
        from jsonb_array_elements(c.changes) with ordinality as t (ch, n)
        where v_from -> public._change_key(t.ch) is distinct from v_current -> public._change_key(t.ch);
      end if;
    elsif exists (select 1 from public.default_changes x where x.id > c.id) or c.changed_at < now() - interval '7 days' then
      v_reached := '[]';
    else
      continue;
    end if;

    insert into public.default_change_notes (change_id, reached, publishers)
    values (c.id, v_reached, public._change_publishers(v_reached)) on conflict (change_id) do nothing;
    if found then n := n + 1; end if;
  end loop;
  return n;
end;
$$;
revoke execute on function public.settle_default_changes() from public, anon, authenticated;
grant execute on function public.settle_default_changes() to service_role;

create function public.dismiss_default_change(p_change bigint)
returns void
language plpgsql security definer set search_path = public
as $$
begin
  if not public.is_staff() then
    raise exception 'Staff only.' using errcode = '42501';
  end if;
  update public.default_change_notes set dismissed_at = now(), dismissed_by = auth.uid()
  where change_id = p_change and dismissed_at is null;
end;
$$;
revoke execute on function public.dismiss_default_change(bigint) from public, anon;
grant execute on function public.dismiss_default_change(bigint) to authenticated;

-- Is what a change did still so, given what the shop uses now (_effective_choices())? A publisher's setting is still the one the
-- change set (no default: ranked for issues, issues for trades) and, for a distributor, the shop orders from it. The order is
-- still the change's, leaving out the distributors the shop doesn't order from; not when it orders from none.
create function public._change_holds(p_change jsonb, p_effective jsonb)
returns boolean
language sql immutable set search_path = public
as $$
  select coalesce(case
    when p_change ->> 'what' = 'order' then
      (select jsonb_agg(t.key order by t.n) from jsonb_array_elements_text(p_change -> 'to') with ordinality as t (key, n)
       where p_effective -> 'order' ? t.key) = p_effective -> 'order'
    else
      p_effective ->> public._change_key(p_change)
        = coalesce(p_change ->> 'to', case when p_change ->> 'what' = 'issues' then 'ranked' else 'issues' end)
      and (p_change ->> 'to' is null or p_effective -> 'order' ? (p_change ->> 'to'))
  end, false);
$$;
revoke execute on function public._change_holds(jsonb, jsonb) from public, anon, authenticated;

-- The notes staff see: [{ id, changed_at, reached, publishers, effective }], undismissed, newest first, at most 3. reached has
-- only the changes that still hold (_change_holds()), so a note never says what the shop, a newer change or the rule's switch
-- has since undone; one with none left is not listed, and comes back if the shop goes back to the default. publishers are the
-- names saved with the note, so nothing here reads the titles. effective is what the shop uses now for the note's settings.
-- security definer, as _effective_choices() is internal and admin_startup() runs as the signed-in user; [] for anyone not staff.
create function public.default_notes()
returns jsonb
language sql stable security definer set search_path = public
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'changed_at', x.changed_at, 'reached', x.reached, 'publishers', x.publishers,
                                               'effective', x.effective)
                            order by x.changed_at desc, x.id desc), '[]')
  from (
    select c.id, c.changed_at, h.reached, d.publishers, e.effective
    from public.default_change_notes d join public.default_changes c on c.id = d.change_id
    cross join lateral (select public._effective_choices(array(
      select public._change_key(t.ch) from jsonb_array_elements(d.reached) as t (ch))) as effective) e
    cross join lateral (
      select jsonb_agg(t.ch order by t.n) as reached from jsonb_array_elements(d.reached) with ordinality as t (ch, n)
      where public._change_holds(t.ch, e.effective)) h
    where d.dismissed_at is null and d.reached <> '[]' and h.reached is not null and public.is_staff()
      and exists (select 1 from public.distributor_rule r where r.id = 1 and r.enabled)
    order by c.changed_at desc, c.id desc
    limit 3
  ) x;
$$;
revoke execute on function public.default_notes() from public, anon;
grant execute on function public.default_notes() to authenticated;

-- admin_startup() as in 20270425000000_admin_startup.sql, plus default_notes.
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
    'new_event_signups', (select count(*) from public.event_signups e where not e.seen),
    'default_notes', (select public.default_notes())
  );
$$;
revoke execute on function public.admin_startup() from public, anon;
grant execute on function public.admin_startup() to authenticated;
