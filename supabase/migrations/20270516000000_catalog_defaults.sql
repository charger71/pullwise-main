-- Catalog distributor defaults, step 2d, task 1 (docs/superpowers/plans/2026-12-15-catalog-distributor-defaults-step-2d.md):
-- the master catalog's owners change the distributor defaults every shop copies, through one shared draft.
--  * catalog_marker says which database is the master catalog: the deploy marks it (mark_catalog()) after its migrations.
--    The functions below refuse everywhere else, as shops copy their defaults from the catalog and never edit them.
--  * The defaults keep today's storage: distributors.default_rank, and distributor_publisher_defaults rows whose null
--    distributor is a removed default. Rows are never deleted, so the hourly copy carries a removal.
--  * Defaults as jsonb: { ranks: { prh: 1, lunar: 2 }, publishers: { "dc:issues": "lunar", "dc:trades": null } }. ranks holds
--    every distributor except Other and coming-soon ones; publishers every distributor_publisher_defaults row.
--  * default_draft is the one pending change: the defaults it started from (base), the ones it would set (target), and the
--    reach a GitHub job worked out for one version of it. Every save names the version it started from, so two owners or two
--    tabs can't overwrite each other. Apply needs a reach for exactly this version, no older than an hour.
--  * Apply writes the defaults, one staff_audit row (table distributor_defaults) and one default_changes row, which the hourly
--    copy carries to shops (step 2d, task 2), all in one transaction.
-- The same migration runs in every shop; there the tables stay empty.

create table public.catalog_marker (
  id int primary key check (id = 1)
);
comment on table public.catalog_marker is 'One row in the master catalog, none in a shop. Written by the deploy (mark_catalog()).';
alter table public.catalog_marker enable row level security;
revoke all on public.catalog_marker from anon, authenticated;

-- This database is the master catalog.
create function public._is_catalog()
returns boolean
language sql stable set search_path = public
as $$
  select exists (select 1 from public.catalog_marker);
$$;
revoke execute on function public._is_catalog() from public, anon, authenticated;

-- Called by the deploy for the catalog only. Running it again changes nothing.
create function public.mark_catalog()
returns void
language sql security definer set search_path = public
as $$
  insert into public.catalog_marker (id) values (1) on conflict (id) do nothing;
$$;
revoke execute on function public.mark_catalog() from public, anon, authenticated;
grant execute on function public.mark_catalog() to service_role;

-- The start of every owner function here.
create function public._catalog_owner_check()
returns void
language plpgsql stable set search_path = public
as $$
begin
  if not public._is_catalog() then
    raise exception 'Only the master catalog has these defaults.' using errcode = 'P0001';
  end if;
  if not public.is_owner() then
    raise exception 'Owners only.' using errcode = '42501';
  end if;
end;
$$;
revoke execute on function public._catalog_owner_check() from public, anon, authenticated;

-- The defaults as they are now.
create function public._defaults_now()
returns jsonb
language sql stable set search_path = public
as $$
  select jsonb_build_object(
    'ranks', (select coalesce(jsonb_object_agg(d.key, d.default_rank), '{}') from public.distributors d
              where d.key <> 'other' and d.status <> 'coming_soon'),
    'publishers', (select coalesce(jsonb_object_agg(p.publisher_key || ':' || p.format, p.distributor), '{}')
                   from public.distributor_publisher_defaults p));
$$;
revoke execute on function public._defaults_now() from public, anon, authenticated;

-- What changes between two defaults: the order first, then publishers by key, issues before trades.
--   { what: order, from: [keys], to: [keys] }  the ranked distributors, first choice first
--   { what: issues | trades, publisher, from, to }  a distributor or null (no default); a missing key is null
create function public._defaults_changes(p_from jsonb, p_to jsonb)
returns jsonb
language sql immutable set search_path = public
as $$
  with o as (
    select (select coalesce(jsonb_agg(r.key order by r.value::int, r.key), '[]')
            from jsonb_each(coalesce(p_from -> 'ranks', '{}')) r where jsonb_typeof(r.value) = 'number') as f,
           (select coalesce(jsonb_agg(r.key order by r.value::int, r.key), '[]')
            from jsonb_each(coalesce(p_to -> 'ranks', '{}')) r where jsonb_typeof(r.value) = 'number') as t
  ), k as (
    select k.key, regexp_replace(k.key, ':[^:]*$', '') as publisher, substring(k.key from ':([^:]*)$') as format,
           p_from -> 'publishers' ->> k.key as f, p_to -> 'publishers' ->> k.key as t
    from (select jsonb_object_keys(coalesce(p_from -> 'publishers', '{}')) as key
          union
          select jsonb_object_keys(coalesce(p_to -> 'publishers', '{}'))) k
  )
  select coalesce(jsonb_agg(c.change order by c.n, c.publisher, c.format), '[]')
  from (
    select 0 as n, '' as publisher, '' as format, jsonb_build_object('what', 'order', 'from', o.f, 'to', o.t) as change
    from o where o.f is distinct from o.t
    union all
    select 1, k.publisher, k.format, jsonb_build_object('what', k.format, 'publisher', k.publisher, 'from', k.f, 'to', k.t)
    from k where k.f is distinct from k.t
  ) c;
$$;
revoke execute on function public._defaults_changes(jsonb, jsonb) from public, anon, authenticated;

-- Every change Apply made, for the hourly copy to carry to shops (as the defaults are copied, by updated_at).
create table public.default_changes (
  id bigint generated always as identity primary key,
  changes jsonb not null,
  changed_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
comment on table public.default_changes is 'A change to the catalog''s distributor defaults, written by apply_default_draft() in the catalog and copied to shops.';
comment on column public.default_changes.changes is 'What changed: [{ what: order, from, to } | { what: issues | trades, publisher, from, to }], as _defaults_changes() gives it.';
comment on column public.default_changes.changed_at is 'When the catalog applied it.';
comment on column public.default_changes.updated_at is 'Moves only when another column changes. Shops copy change rows by it.';
create index default_changes_updated_idx on public.default_changes (updated_at, id);
create trigger default_changes_touch before update on public.default_changes
  for each row execute function public.distributor_defaults_touch();
alter table public.default_changes enable row level security;
create policy "everyone reads default changes" on public.default_changes for select using (true);
revoke all on public.default_changes from anon, authenticated;
grant select on public.default_changes to anon, authenticated;

-- The catalog's one pending change. Read and written only through the functions below.
create table public.default_draft (
  id int primary key default 1 check (id = 1),
  version int not null default 1,
  base jsonb not null,
  target jsonb not null,
  updated_by uuid,
  updated_at timestamptz not null default now(),
  reach jsonb,
  reach_version int,
  reach_at timestamptz,
  reach_started_at timestamptz
);
comment on table public.default_draft is 'The master catalog''s pending change to the distributor defaults, shared by its owners. Deleted by Apply and Discard.';
comment on column public.default_draft.version is 'Goes up by one with every save. A save or Apply names the version it started from.';
comment on column public.default_draft.base is 'The defaults when the draft was started. Apply is refused once they no longer match.';
comment on column public.default_draft.target is 'The defaults Apply would set.';
comment on column public.default_draft.reach is 'What the change would do in each shop: [{ ok, ... }], written by the reach job (catalog_save_reach()).';
comment on column public.default_draft.reach_version is 'The draft version the reach was worked out for.';
comment on column public.default_draft.reach_at is 'When the reach was stored.';
comment on column public.default_draft.reach_started_at is 'When the last Check Reach started.';
alter table public.default_draft enable row level security;
revoke all on public.default_draft from anon, authenticated;
-- The reach job reads the draft with the service key. Said here because Supabase no longer grants new tables to it by itself.
grant select on public.default_draft to service_role;

-- Everything the catalog's Distributors tab shows.
create function public.catalog_defaults()
returns jsonb
language plpgsql stable security definer set search_path = public
as $$
declare
  v_now jsonb;
  d     public.default_draft;
begin
  perform public._catalog_owner_check();
  v_now := public._defaults_now();
  select * into d from public.default_draft where id = 1;
  return jsonb_build_object(
    'distributors', (
      select coalesce(jsonb_agg(jsonb_build_object('key', x.key, 'name', x.name, 'status', x.status, 'titles', coalesce(t.titles, 0),
                                                   'default_rank', x.default_rank)
                                order by x.default_rank nulls last, x.key), '[]')
      from public.distributors x
      left join (select l.distributor, count(distinct l.item_id) as titles from public.item_listings l
                 where l.withdrawn_on is null group by l.distributor) t on t.distributor = x.key
      where x.key <> 'other'),
    'defaults', v_now,
    'draft', case when d.id is null then null else jsonb_build_object(
      'version', d.version, 'target', d.target, 'changes', public._defaults_changes(d.base, d.target),
      'by', (select s.name from public.staff s where s.user_id = d.updated_by), 'at', d.updated_at,
      'stale', d.base is distinct from v_now) end,
    'reach', case when d.id is null or (d.reach_started_at is null and d.reach_at is null) then null else jsonb_build_object(
      'version', d.reach_version, 'at', d.reach_at, 'started_at', d.reach_started_at, 'shops', d.reach) end,
    'last', (
      select jsonb_build_object('at', a.created_at, 'by', a.staff_name)
      from public.staff_audit a where a.table_name = 'distributor_defaults' order by a.created_at desc, a.id desc limit 1));
end;
$$;
revoke execute on function public.catalog_defaults() from public, anon;
grant execute on function public.catalog_defaults() to authenticated;

-- A target checked and put in one form, so the same defaults are always the same jsonb:
--  * ranks: exactly the active distributors, each a positive whole number of its own. A new order is stored as the places 1 to
--    n, the closed distributors that have a rank after the active ones, in the order they had: a shop's own ranks are compared
--    with these numbers, so they must be the ones default_change_preview() tries. The same order keeps the base's ranks as
--    they are, so a change to a publisher never renumbers them.
--  * publishers: "<publisher key>:<issues|trades>" to a distributor (not Other, not coming soon) or null. A key in the defaults
--    that the target leaves out is a removed default (null); a new key set to null is no default, so it is left out.
-- p_base is the draft's base: a publisher already in it may stay even if no title has it any more.
create function public._default_target(p_target jsonb, p_base jsonb)
returns jsonb
language plpgsql stable set search_path = public
as $$
declare
  v_ranks jsonb;
  v_pubs  jsonb;
begin
  if jsonb_typeof(p_target) is distinct from 'object' or jsonb_typeof(p_target -> 'ranks') is distinct from 'object'
     or jsonb_typeof(p_target -> 'publishers') is distinct from 'object' then
    raise exception 'Send the defaults as { ranks, publishers }.' using errcode = 'P0001';
  end if;

  if (select array_agg(d.key order by d.key) from public.distributors d where d.key <> 'other' and d.status = 'active')
     is distinct from (select array_agg(k order by k) from jsonb_object_keys(p_target -> 'ranks') k) then
    raise exception 'The list of distributors changed. Refresh and try again.' using errcode = 'P0001';
  end if;
  if exists (select 1 from jsonb_each(p_target -> 'ranks') r
             where jsonb_typeof(r.value) <> 'number' or r.value::numeric <> trunc(r.value::numeric) or r.value::numeric < 1)
     or (select count(distinct r.value) <> count(*) from jsonb_each(p_target -> 'ranks') r) then
    raise exception 'Give each distributor its own place in the order.' using errcode = 'P0001';
  end if;
  if (select array_agg(r.key order by r.value::int, r.key) from jsonb_each(p_target -> 'ranks') r)
     is not distinct from (select array_agg(r.key order by r.value::int, r.key) from jsonb_each(p_base -> 'ranks') r
                           where jsonb_typeof(r.value) = 'number' and p_target -> 'ranks' ? r.key) then
    v_ranks := p_base -> 'ranks';
  else
    select jsonb_object_agg(x.key, case when x.rank is not null then x.n end) into v_ranks
    from (
      select d.key, coalesce((p_target -> 'ranks' ->> d.key)::int, d.default_rank) as rank,
             row_number() over (order by d.status = 'closed', coalesce((p_target -> 'ranks' ->> d.key)::int, d.default_rank) nulls last, d.key) as n
      from public.distributors d where d.key <> 'other' and d.status in ('active', 'closed')
    ) x;
  end if;

  if exists (select 1 from jsonb_object_keys(p_target -> 'publishers') k where k !~ '^.+:(issues|trades)$') then
    raise exception 'Pick issues or trades.' using errcode = 'P0001';
  end if;
  if exists (select 1 from jsonb_each(p_target -> 'publishers') p
             where jsonb_typeof(p.value) not in ('string', 'null')
                or (jsonb_typeof(p.value) = 'string' and not exists (
                      select 1 from public.distributors d where d.key = p.value #>> '{}' and d.key <> 'other' and d.status <> 'coming_soon'))) then
    raise exception 'Pick a distributor.' using errcode = 'P0001';
  end if;
  -- Only a publisher that is new to the defaults needs looking up in the titles, which reads them all.
  if exists (
    select 1 from (select distinct regexp_replace(k, ':[^:]*$', '') as publisher from jsonb_object_keys(p_target -> 'publishers') k) n
    where not exists (select 1 from jsonb_object_keys(coalesce(p_base -> 'publishers', '{}')) b where regexp_replace(b, ':[^:]*$', '') = n.publisher)
      and not exists (select 1 from public.distributor_publisher_defaults p where p.publisher_key = n.publisher)
      and not exists (select 1 from public._publisher_names() x where x.key = n.publisher)) then
    raise exception 'Pick a publisher.' using errcode = 'P0001';
  end if;
  select coalesce(jsonb_object_agg(k.key, p_target -> 'publishers' -> k.key), '{}') into v_pubs
  from (select jsonb_object_keys(p_target -> 'publishers') as key
        union
        select jsonb_object_keys(coalesce(p_base -> 'publishers', '{}'))) k
  where (p_base -> 'publishers') ? k.key or jsonb_typeof(p_target -> 'publishers' -> k.key) = 'string';

  return jsonb_build_object('ranks', v_ranks, 'publishers', v_pubs);
end;
$$;
revoke execute on function public._default_target(jsonb, jsonb) from public, anon, authenticated;

-- Saves the draft. p_version: the version the screen started from, null when there was no draft. A target with nothing to
-- change deletes the draft. Any save clears the reach.
create function public.save_default_draft(p_target jsonb, p_version int)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  d        public.default_draft;
  v_target jsonb;
begin
  perform public._catalog_owner_check();
  if p_version is null then
    insert into public.default_draft (id, version, base, target, updated_by)
    values (1, 0, public._defaults_now(), public._defaults_now(), auth.uid())
    on conflict (id) do nothing
    returning * into d;
  else
    select * into d from public.default_draft where id = 1 for update;
  end if;
  if d.id is null or d.version is distinct from coalesce(p_version, 0) then
    raise exception 'Someone else changed this draft. Refresh and try again.' using errcode = 'P0001';
  end if;
  v_target := public._default_target(p_target, d.base);
  if public._defaults_changes(d.base, v_target) = '[]' then
    delete from public.default_draft where id = 1;
  else
    update public.default_draft
    set version = d.version + 1, target = v_target, updated_by = auth.uid(), updated_at = now(),
        reach = null, reach_version = null, reach_at = null, reach_started_at = null
    where id = 1;
  end if;
  return public.catalog_defaults();
end;
$$;
revoke execute on function public.save_default_draft(jsonb, int) from public, anon;
grant execute on function public.save_default_draft(jsonb, int) to authenticated;

create function public.discard_default_draft()
returns jsonb
language plpgsql security definer set search_path = public
as $$
begin
  perform public._catalog_owner_check();
  delete from public.default_draft where id = 1;
  return public.catalog_defaults();
end;
$$;
revoke execute on function public.discard_default_draft() from public, anon;
grant execute on function public.discard_default_draft() to authenticated;

-- Check Reach is starting for this version: returns it, for the job.
create function public.start_default_reach(p_version int)
returns int
language plpgsql security definer set search_path = public
as $$
declare
  d public.default_draft;
begin
  perform public._catalog_owner_check();
  select * into d from public.default_draft where id = 1 for update;
  if d.id is null or d.version is distinct from p_version then
    raise exception 'Someone else changed this draft. Refresh and try again.' using errcode = 'P0001';
  end if;
  if d.base is distinct from public._defaults_now() then
    raise exception 'The defaults changed since this draft was started. Discard it and start again.' using errcode = 'P0001';
  end if;
  update public.default_draft set reach_started_at = now() where id = 1;
  return d.version;
end;
$$;
revoke execute on function public.start_default_reach(int) from public, anon;
grant execute on function public.start_default_reach(int) to authenticated;

-- The reach job's answer: a list of shops, each with ok. Kept only for the draft's current version; false means it was for an
-- older one (or the draft is gone) and was thrown away.
create function public.catalog_save_reach(p_version int, p_reach jsonb)
returns boolean
language plpgsql security definer set search_path = public
as $$
begin
  if not public._is_catalog() then
    raise exception 'Only the master catalog has these defaults.' using errcode = 'P0001';
  end if;
  if jsonb_typeof(p_reach) is distinct from 'array' then
    raise exception 'Send the reach as a list of shops.' using errcode = 'P0001';
  end if;
  update public.default_draft set reach = p_reach, reach_version = p_version, reach_at = now()
  where id = 1 and version = p_version;
  return found;
end;
$$;
revoke execute on function public.catalog_save_reach(int, jsonb) from public, anon, authenticated;
grant execute on function public.catalog_save_reach(int, jsonb) to service_role;

-- A publisher choice in words, as distributor_settings writes it to the history: no default is ranked for issues and issues for
-- trades.
create function public._default_choice_text(p_format text, p_distributor text)
returns text
language sql immutable set search_path = public
as $$
  select coalesce(p_distributor, case p_format when 'issues' then 'ranked' else 'issues' end);
$$;
revoke execute on function public._default_choice_text(text, text) from public, anon, authenticated;

-- Applies the draft: every change at once, or none. p_unchecked_ok: the owner confirmed applying though some shops couldn't be
-- checked.
create function public.apply_default_draft(p_version int, p_unchecked_ok boolean default false)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  d         public.default_draft;
  v_changes jsonb;
  v_summary jsonb;
begin
  perform public._catalog_owner_check();
  select * into d from public.default_draft where id = 1 for update;
  if d.id is null or d.version is distinct from p_version then
    raise exception 'Someone else changed this draft. Refresh and try again.' using errcode = 'P0001';
  end if;
  if d.base is distinct from public._defaults_now() then
    raise exception 'The defaults changed since this draft was started. Discard it and start again.' using errcode = 'P0001';
  end if;
  if d.reach is null or d.reach_version is distinct from d.version then
    raise exception 'Check Reach first.' using errcode = 'P0001';
  end if;
  if d.reach_at < now() - interval '1 hour' then
    raise exception 'The reach is more than an hour old. Check Reach again.' using errcode = 'P0001';
  end if;
  if not coalesce(p_unchecked_ok, false)
     and exists (select 1 from jsonb_array_elements(d.reach) s where (s ->> 'ok')::boolean is not true) then
    raise exception 'Some shops couldn''t be checked. Confirm to apply anyway.' using errcode = 'P0001';
  end if;

  v_changes := public._defaults_changes(d.base, d.target);

  update public.distributors x set default_rank = (d.target -> 'ranks' ->> x.key)::int
  where d.target -> 'ranks' ? x.key and x.default_rank is distinct from (d.target -> 'ranks' ->> x.key)::int;
  insert into public.distributor_publisher_defaults (publisher_key, format, distributor)
  select regexp_replace(p.key, ':[^:]*$', ''), substring(p.key from ':([^:]*)$'), p.value #>> '{}'
  from jsonb_each(d.target -> 'publishers') p
  on conflict (publisher_key, format) do update set distributor = excluded.distributor
  where public.distributor_publisher_defaults.distributor is distinct from excluded.distributor;

  -- The history, one entry per setting the owner knows: the order, and each publisher with its issues and trades.
  with c as (
    select t.ch from jsonb_array_elements(v_changes) as t (ch)
  ), p as materialized ( -- names only for the publishers that changed: _publisher_names() reads every title
    select n.key, n.name from public._publisher_names() n
    where n.key in (select c.ch ->> 'publisher' from c where c.ch ->> 'what' <> 'order')
  )
  select coalesce(jsonb_agg(e.entry order by e.n, e.key), '[]') into v_summary
  from (
    select 0 as n, 'order' as key, jsonb_build_object('key', 'order', 'label', 'Order', 'changed', jsonb_build_object('rank', jsonb_build_object(
             'from', (select string_agg(k, ',' order by o) from jsonb_array_elements_text(c.ch -> 'from') with ordinality as t (k, o)),
             'to', (select string_agg(k, ',' order by o) from jsonb_array_elements_text(c.ch -> 'to') with ordinality as t (k, o))))) as entry
    from c where c.ch ->> 'what' = 'order'
    union all
    select 1, c.ch ->> 'publisher', jsonb_build_object(
             'key', c.ch ->> 'publisher',
             'label', coalesce(min(p.name), public.publisher_family(c.ch ->> 'publisher'), c.ch ->> 'publisher'),
             'changed', jsonb_object_agg(c.ch ->> 'what', jsonb_build_object(
               'from', public._default_choice_text(c.ch ->> 'what', c.ch ->> 'from'), 'to', public._default_choice_text(c.ch ->> 'what', c.ch ->> 'to'))))
    from c left join p on p.key = c.ch ->> 'publisher'
    where c.ch ->> 'what' <> 'order'
    group by c.ch ->> 'publisher'
  ) e;
  insert into public.staff_audit (user_id, staff_name, table_name, action, row_count, summary)
  values (auth.uid(), (select name from public.staff where user_id = auth.uid()), 'distributor_defaults', 'update',
          jsonb_array_length(v_summary), v_summary);
  insert into public.default_changes (changes) values (v_changes);
  delete from public.default_draft where id = 1;
  return public.catalog_defaults();
end;
$$;
revoke execute on function public.apply_default_draft(int, boolean) from public, anon;
grant execute on function public.apply_default_draft(int, boolean) to authenticated;

-- A backup never brings these back: the marker would make a shop the catalog, and an old draft means nothing. _restorable as in
-- 20270409000000_restore_resyncs_catalog.sql, plus catalog_marker and default_draft.
create or replace function public._restorable(p_table text)
returns boolean
language sql stable security definer set search_path = public
as $$
  select p_table = 'auth_users' or exists (
    select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relkind in ('r', 'p') and c.relname = p_table
      and c.relname not in ('staff', 'restore_stage', 'staff_audit', 'job_log', 'catalog_sync_state', 'catalog_marker', 'default_draft'));
$$;
revoke execute on function public._restorable(text) from public, anon, authenticated;
