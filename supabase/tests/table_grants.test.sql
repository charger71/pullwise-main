-- Every table says who may use it. Supabase no longer lets the Data API roles into a new public table by itself
-- (https://supabase.com/changelog/45329), and the scratch database here never did (stubs.sql), so a table whose migration
-- forgets its grants fails here instead of in the next shop. What each role needs is listed in SETUP.md, "A new table".

-- The service key (tools/, supabase/functions/) works with every table.
do $$
declare
  v_missing text;
begin
  select string_agg(c.relname || ' (' || p.privilege || ')', ', ' order by c.relname, p.privilege) into v_missing
  from pg_class c cross join unnest(array['select', 'insert', 'update', 'delete']) as p (privilege)
  where c.relnamespace = 'public'::regnamespace and (c.relkind in ('r', 'p') or (c.relkind in ('v', 'm') and p.privilege = 'select'))
    and not has_table_privilege('service_role', c.oid, p.privilege);
  assert v_missing is null, 'grant these to service_role: ' || v_missing;

  select string_agg(c.relname, ', ' order by c.relname) into v_missing
  from pg_class c where c.relnamespace = 'public'::regnamespace and case when c.relkind = 'S' then not has_sequence_privilege('service_role', c.oid, 'usage') end;
  assert v_missing is null, 'grant usage on these sequences to service_role: ' || v_missing;
end $$;

-- A policy lets signed-in people do something with a table's rows: they need the same on the table, or it is a dead letter.
-- Those kept from them on purpose, as these changes go through functions or single columns only:
create temp table kept_back (tbl text, privilege text);
insert into kept_back values
  ('customers', 'insert'), ('customers', 'update'), ('customers', 'delete'),
  ('subscriptions', 'insert'), ('subscriptions', 'update'),
  ('stock_reorders', 'delete'),
  ('trust_settings', 'update');
do $$
declare
  v_wrong text;
begin
  with needed as materialized (
    select distinct p.tablename as tbl, x.privilege
    from pg_policies p cross join unnest(array['select', 'insert', 'update', 'delete']) as x (privilege)
    where p.schemaname = 'public' and lower(p.cmd) in ('all', x.privilege) and p.roles && array['public', 'authenticated']::name[]
  )
  select string_agg(n.tbl || ' (' || n.privilege || ')', ', ' order by n.tbl, n.privilege) into v_wrong
  from needed n
  where not has_table_privilege('authenticated', format('public.%I', n.tbl), n.privilege)
    and not exists (select 1 from kept_back k where k.tbl = n.tbl and k.privilege = n.privilege);
  assert v_wrong is null, 'a policy allows these, but authenticated has no grant: ' || v_wrong;

  select string_agg(k.tbl || ' (' || k.privilege || ')', ', ' order by k.tbl, k.privilege) into v_wrong
  from kept_back k where has_table_privilege('authenticated', format('public.%I', k.tbl), k.privilege);
  assert v_wrong is null, 'signed-in people must not have these: ' || v_wrong;
  assert has_column_privilege('authenticated', 'public.customers', 'phone', 'update')
     and has_column_privilege('authenticated', 'public.trust_settings', 'warning_days', 'update'), 'some columns are theirs to change';

  -- A new row's number, where the column is a serial (the others are identity columns, which need no grant).
  select string_agg(s.relname, ', ') into v_wrong
  from pg_class s join pg_depend d on d.objid = s.oid and d.deptype = 'a' join pg_class c on c.oid = d.refobjid
  where s.relnamespace = 'public'::regnamespace
    and case when s.relkind = 'S' then has_table_privilege('authenticated', c.oid, 'insert') and not has_sequence_privilege('authenticated', s.oid, 'usage') end;
  assert v_wrong is null, 'grant usage on these sequences to authenticated: ' || v_wrong;
end $$;

-- Visitors who aren't signed in read what the shop's site shows and change nothing. Both ways: a table missing here breaks the
-- site, one too many may show what it shouldn't.
create temp table visitors_read (tbl text);
insert into visitors_read values
  ('categories'), ('creator_aliases'), ('creator_aliases_named'), ('creator_catalog'), ('default_changes'),
  ('distributor_publisher_defaults'), ('distributor_rule'), ('distributors'), ('events'), ('faqs'), ('item_creators'),
  ('item_listings'), ('items'), ('locations'), ('pages'), ('posts'), ('series_aliases'), ('series_catalog'), ('settings'),
  ('shop_distributors'), ('shop_publisher_choices'), ('surveys');
do $$
declare
  v_wrong text;
begin
  select string_agg(v.tbl, ', ' order by v.tbl) into v_wrong from visitors_read v where not has_table_privilege('anon', format('public.%I', v.tbl), 'select');
  assert v_wrong is null, 'grant select on these to anon: ' || v_wrong;
  select string_agg(c.relname, ', ' order by c.relname) into v_wrong
  from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p', 'v', 'm') and has_table_privilege('anon', c.oid, 'select')
    and not exists (select 1 from visitors_read v where v.tbl = c.relname);
  assert v_wrong is null, 'visitors can read these, and the list here doesn''t say so: ' || v_wrong;
  select string_agg(c.relname, ', ' order by c.relname) into v_wrong
  from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p', 'v', 'm') and has_table_privilege('anon', c.oid, 'insert, update, delete');
  assert v_wrong is null, 'visitors can change these: ' || v_wrong;
end $$;

-- Every table and view the admin and the storefront name in their code can be read by someone signed in.
\set used `cd "$PULLWISE_ROOT" && find admin js -name '*.js' ! -name '*.test.js' ! -path '*/vendor/*' -exec grep -ohE "(^|[^e])\.from\('[a-z_]+'\)" {} + | sed -E "s/.*from\('([a-z_]+)'\).*/\1/" | sort -u | tr '\n' ' '`
select set_config('test.used', :'used', false);
do $$
declare
  v_used text[] := string_to_array(trim(current_setting('test.used')), ' ');
  v_wrong text;
begin
  assert 'settings' = any (v_used) and cardinality(v_used) > 40, 'the code''s tables were not found: ' || cardinality(v_used);
  select string_agg(u, ', ' order by u) into v_wrong from unnest(v_used) u
  where to_regclass('public.' || u) is null or not has_table_privilege('authenticated', 'public.' || u, 'select');
  assert v_wrong is null, 'the code uses these, but authenticated can''t read them: ' || v_wrong;
end $$;
