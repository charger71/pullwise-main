-- Distributor rule, step 2b, task 3 (20270510000000_follows_skip_unorderable.sql): follows add only titles the shop can
-- order (order_state 'order'), my_follow_notes() says which follows have issues to ask for in store, and the follow
-- preview, series_order_state() and search_series() say so before anyone follows. Run with tools/test-db.sh.
-- One transaction, rolled back. A failed check raises an exception.
\set ON_ERROR_STOP on
set client_min_messages = warning;
begin;

insert into auth.users (id, email)
select ('00000000-0000-0000-0000-0000000000' || u)::uuid, u || '@example.com'
from unnest(array['a1', 'a2', 'a3', 'a4', 'a5', 'a6', 'a7', 'a8', 'a9', 'b1', 'b2']) u;
insert into public.staff (user_id, name) values ('00000000-0000-0000-0000-0000000000a1', 'Sam Staff');
update public.trust_settings set verification_enabled = false;
-- hosted Supabase grants these by default; the local stand-in doesn't
grant select on public.items, public.item_creators, public.categories, public.series_catalog to anon, authenticated;

insert into public.items (title, issue_number, variant, status, publisher, foc_date, order_state, mature, hidden)
select v.title, v.issue, v.variant, v.status::public.item_status, 'Pub',
       case when v.status = 'pre_order' then public.reservations_close_through() + 14 else public.shop_today() - 30 end,
       v.state, v.mature, v.hidden
from (values
  ('ALPHA', '1', null, 'pre_order', 'order', false, false),
  ('ALPHA', '2', null, 'pre_order', 'ask',   false, false),
  ('ALPHA', '3', null, 'pre_order', 'hide',  false, false),
  ('BETA',  '4', null,          'pre_order', 'ask',   false, false),
  ('BETA',  '4', 'CVR B OTHER', 'pre_order', 'order', false, false),
  ('BETA',  '4', 'CVR C OTHER', 'pre_order', 'order', false, false),
  ('BETA',  '5', null,          'pre_order', 'order', false, false),
  ('BETA',  '5', 'CVR B OTHER', 'pre_order', 'ask',   false, false),
  ('GAMMA', '1', null, 'pre_order', 'ask', false, false),
  ('GAMMA', '2', null, 'pre_order', 'ask', false, false),
  ('GAMMA', '3', null, 'pre_order', 'hide', false, false),
  ('GAMMA', '4', null, 'pre_order', 'order', false, true),   -- hidden by staff: never counts
  ('GAMMA', '0', null, 'available', 'order', false, false),  -- a back issue doesn't make the open ones orderable
  ('DELTA', '1', null, 'pre_order', 'ask', false, false),    -- will be on the list
  ('DELTA', '2', null, 'pre_order', 'ask', false, false),    -- will be removed by the customer
  ('DELTA', '3', null, 'pre_order', 'ask', true,  false),    -- mature
  ('EPSILON', '1', null, 'pre_order', 'hide', false, false),
  ('ZETA', '1', null, 'available', 'ask',  false, false),    -- none open
  ('ZETA', '2', null, 'available', 'hide', false, false),
  ('ETA', '1', null, 'available', 'hide', false, false),     -- none open
  ('LAMBDA', '1', null, 'available', 'order', false, false), -- a back issue still shows
  ('LAMBDA', '2', null, 'pre_order', 'hide',  false, false),
  ('THETA', '1', null, 'pre_order', 'order', false, false),
  ('THETA', '2', null, 'pre_order', 'ask',   false, false),
  ('THETA', '1', 'CVR B PAT INKER', 'pre_order', 'order', false, false),
  ('THETA', '2', 'CVR B PAT INKER', 'pre_order', 'ask',   false, false),
  ('IOTA',  '1', null, 'pre_order', 'order', false, false),
  ('IOTA',  '1', 'CVR B PAT INKER', 'pre_order', 'order', false, false)
) v(title, issue, variant, status, state, mature, hidden);

insert into public.series_catalog (key, title, publisher) values
  ('epsilon', 'EPSILON', 'Pub'), ('epsilon quiet', 'EPSILON QUIET', 'Pub') on conflict (key) do nothing;
insert into public.series_aliases (from_key, to_key) values ('gamma rays', 'gamma');

-- Credits: a cover artist on THETA and IOTA, and a writer on THETA. PAT INKER is named in the cover text only.
delete from public.item_creators where item_id in (select id from public.items where title in ('THETA', 'IOTA'));
insert into public.item_creators (item_id, key, name, role)
select id, 'cora cover', 'Cora Cover', 'cover' from public.items where title in ('THETA', 'IOTA') and variant is not null
union all
select id, 'wes writer', 'Wes Writer', 'creator' from public.items where title = 'THETA' and variant is null;

insert into public.customers (user_id, first_name, last_name, email, phone)
select ('00000000-0000-0000-0000-0000000000' || u.id)::uuid, u.name, 'Reader', u.id || '@example.com', '(555) 300-10' || lpad(u.n::text, 2, '0')
from unnest(array['a2', 'a3', 'a4', 'a5', 'a6', 'a7', 'a8', 'a9', 'b1', 'b2'],
            array['Ann', 'Bo', 'Cy', 'Di', 'Ed', 'Flo', 'Gus', 'Hal', 'Ivy', 'Jo']) with ordinality u(id, name, n);
update public.customer_standing set account_state = 'proven', unapproved_reason = null;

-- What a customer's list holds, such as {"ALPHA 1","BETA 4 CVR B OTHER"}.
create function pg_temp.list(p_name text) returns text[] language sql as $$
  select coalesce(array_agg(i.title || ' ' || i.issue_number || coalesce(' ' || i.variant, '') order by i.title, i.issue_number, i.variant nulls first), '{}')
  from public.reservations r
  join public.reservation_orders o on o.id = r.order_id
  join public.items i on i.id = r.item_id
  join public.customers c on c.id = o.customer_id
  where c.first_name = p_name
$$;
create function pg_temp.sign_in(p_name text) returns void language sql as $$
  select set_config('request.jwt.claim.sub', coalesce((select user_id::text from public.customers where first_name = p_name), ''), true)
$$;
-- The signed-in customer's notes, such as {"alpha: some"}.
create function pg_temp.notes() returns text[] language sql as $$
  select coalesce(array_agg(s.key || ': ' || n.state order by s.key), '{}')
  from public.my_follow_notes() n join public.subscriptions s on s.id = n.id
$$;

-- One issue the shop can order, one to ask for, one it doesn't show.
do $$
declare p jsonb; r jsonb;
begin
  perform pg_temp.sign_in('Ann');
  p := public.series_follow_preview('alpha');
  assert (p->>'issues')::int = 1 and (p->>'ask')::int = 2, format('preview counts: %s', p);
  assert p->'next'->>'issue_number' = '1' and p->'more' = '[]'::jsonb, format('preview names #1 only: %s', p);
  r := public.follow_series('alpha');
  assert (r->>'added')::int = 1, format('follow: %s', r);
  assert pg_temp.list('Ann') = array['ALPHA 1'], format('only #1: %s', pg_temp.list('Ann'));
  assert pg_temp.notes() = array['alpha: some'], format('some, with #1 already on the list: %s', pg_temp.notes());

  update public.items set order_state = 'order' where title = 'ALPHA' and issue_number = '2';
  assert public.apply_subscriptions() = 1, 'the next sweep adds one';
  assert pg_temp.list('Ann') = array['ALPHA 1', 'ALPHA 2'], format('#2 added once it can be ordered: %s', pg_temp.list('Ann'));
end $$;

-- The main cover can't be ordered: no other cover takes its place, and all covers adds the ones that can.
do $$
declare p jsonb;
begin
  p := public.series_follow_preview('beta');
  assert (p->>'issues')::int = 1 and (p->>'ask')::int = 1, format('#4 counts as ask: %s', p);
  assert p->'next'->>'issue_number' = '5' and (p->'next'->>'covers')::int = 1, format('#5 has one cover to order: %s', p);
  perform pg_temp.sign_in('Bo');
  perform public.follow_series('beta');
  assert pg_temp.list('Bo') = array['BETA 5'], format('main covers: %s', pg_temp.list('Bo'));
  assert pg_temp.notes() = array['beta: some'], format('main covers note: %s', pg_temp.notes());
  perform pg_temp.sign_in('Cy');
  perform public.follow_series('beta', 1, true);
  assert pg_temp.list('Cy') = array['BETA 4 CVR B OTHER', 'BETA 4 CVR C OTHER', 'BETA 5'], format('all covers: %s', pg_temp.list('Cy'));
end $$;

-- Every open issue is to ask for.
do $$
declare p jsonb; r jsonb;
begin
  perform pg_temp.sign_in('Di');
  p := public.series_follow_preview('gamma');
  assert (p->>'issues')::int = 0 and (p->>'ask')::int = 3 and p->'next' = 'null'::jsonb, format('preview with none to order: %s', p);
  r := public.follow_series('gamma');
  assert (r->>'id') is not null and (r->>'added')::int = 0, format('the follow saves and adds nothing: %s', r);
  assert pg_temp.list('Di') = '{}', 'nothing on the list';
  assert pg_temp.notes() = array['gamma: all'], format('note all: %s', pg_temp.notes());
end $$;

-- ask counts issues by their main cover; ask_covers counts every open cover the shop can't order, for an all-covers follow.
-- Ratio covers and reprints are left out, as a follow never adds them.
do $$
declare p jsonb;
begin
  insert into public.items (title, issue_number, variant, status, publisher, foc_date, order_state)
  select 'KAPPA', v.issue, v.variant, 'pre_order', 'Pub', public.reservations_close_through() + 14, v.state
  from (values
    ('1', null, 'order'),
    ('1', 'CVR B OTHER', 'ask'),
    ('1', 'CVR C OTHER', 'ask'),
    ('1', '1:25 RATIO VAR', 'ask'),
    ('1', '2ND PTG', 'ask'),
    ('2', null, 'hide')
  ) v(issue, variant, state);
  p := public.series_follow_preview('kappa');
  assert (p->>'issues')::int = 1 and (p->>'ask')::int = 1 and (p->>'ask_covers')::int = 3, format('ask by issue, ask_covers by cover: %s', p);
  delete from public.items where title = 'KAPPA';
end $$;

-- No note for a title on the list, one the customer removed, or a mature one they can't have.
do $$
declare c public.customers := (select c from public.customers c where first_name = 'Ed');
begin
  perform pg_temp.sign_in('Ed');
  update public.customers set mature_ok = true where id = c.id;
  insert into public.subscriptions (customer_id, kind, key, label) values (c.id, 'series', 'delta', 'DELTA');
  insert into public.reservations (order_id, item_id, quantity, source)
  select public._pull_list_order(c), id, 1, 'staff' from public.items where title = 'DELTA' and issue_number = '1';
  insert into public.pull_list_exclusions (customer_id, item_id)
  select c.id, id from public.items where title = 'DELTA' and issue_number = '2';
  assert pg_temp.notes() = array['delta: all'], format('the mature title alone causes a note when allowed: %s', pg_temp.notes());
  update public.customers set mature_ok = false where id = c.id;
  assert pg_temp.notes() = '{}', format('no note: %s', pg_temp.notes());
  delete from public.pull_list_exclusions where customer_id = c.id;
  assert pg_temp.notes() = array['delta: all'], format('no longer removed: %s', pg_temp.notes());
  insert into public.pull_list_exclusions (customer_id, item_id)
  select c.id, id from public.items where title = 'DELTA' and issue_number = '2';
  delete from public.reservations r using public.items i where i.id = r.item_id and i.title = 'DELTA';
  assert pg_temp.notes() = array['delta: all'], format('no longer on the list: %s', pg_temp.notes());

  -- Somebody else's follows, and nobody signed in.
  perform pg_temp.sign_in('Jo');
  assert pg_temp.notes() = '{}', 'a customer with no follows has no notes';
  perform pg_temp.sign_in('nobody');
  assert pg_temp.notes() = '{}', 'nobody signed in: no notes';
end $$;

-- Artist follows: credited covers, a writer, a name in the cover text only, and an artist in one series.
do $$
declare v_name text;
begin
  insert into public.subscriptions (customer_id, kind, key, label, role, in_series, in_series_label)
  select c.id, 'artist', f.key, f.key, f.role, f.in_series, f.in_series
  from (values ('Flo', 'cora cover', 'cover', null), ('Gus', 'wes writer', 'creator', null),
               ('Hal', 'pat inker', 'cover', null), ('Ivy', 'cora cover', 'cover', 'theta')) f(name, key, role, in_series)
  join public.customers c on c.first_name = f.name;
  assert not exists (select 1 from public.item_creators where key = 'pat inker'), 'pat inker is in the cover text only';
  perform public.apply_subscriptions();
  assert pg_temp.list('Flo') = array['IOTA 1 CVR B PAT INKER', 'THETA 1 CVR B PAT INKER'], format('cover artist: %s', pg_temp.list('Flo'));
  assert pg_temp.list('Gus') = array['THETA 1'], format('writer: %s', pg_temp.list('Gus'));
  assert pg_temp.list('Hal') = array['IOTA 1 CVR B PAT INKER', 'THETA 1 CVR B PAT INKER'], format('cover text: %s', pg_temp.list('Hal'));
  assert pg_temp.list('Ivy') = array['THETA 1 CVR B PAT INKER'], format('artist in one series: %s', pg_temp.list('Ivy'));
  foreach v_name in array array['Flo', 'Gus', 'Hal', 'Ivy'] loop
    perform pg_temp.sign_in(v_name);
    assert pg_temp.notes()::text like '%: some%', format('%s''s note: %s', v_name, pg_temp.notes());
  end loop;
end $$;

-- A series' state.
do $$
begin
  assert public.series_order_state('no such series') = 'order' and public.series_order_state(null) = 'order', 'unknown key';
  assert public.series_order_state('alpha') = 'order', 'the best of its open issues';
  assert public.series_order_state('gamma') = 'ask', 'ask: not the hidden or the back issue';
  assert public.series_order_state('gamma rays') = 'ask', 'a merged series answers for the one it joined';
  assert public.series_order_state('epsilon') = 'hide', 'every title hide';
  assert public.series_order_state('zeta') = 'ask', 'none open: the best of all its titles';
  assert public.series_order_state('eta') = 'hide', 'none open and all hide';
  assert public.series_order_state('lambda') = 'ask', format('open ones all hide, a back issue still shows: %s', public.series_order_state('lambda'));
  -- a pre-order past its cutoff isn't open, so its 'order' doesn't count; the titles still showing make it ask, not hide
  update public.items set foc_date = public.reservations_close_through() where title = 'IOTA';
  update public.items set order_state = 'ask' where title = 'IOTA' and variant is null;
  insert into public.items (title, issue_number, status, publisher, foc_date, order_state)
  values ('IOTA', '2', 'pre_order', 'Pub', null, 'hide');
  assert public.series_order_state('iota') = 'ask', format('only the pre-order with no cutoff is open: %s', public.series_order_state('iota'));
end $$;

-- Series search, as a customer, a visitor and staff.
create function pg_temp.found(p_q text) returns text[] language sql as $$
  select coalesce(array_agg(key || ': ' || order_state || ' ' || issues order by key), '{}') from public.search_series(p_q)
$$;
do $$ begin perform pg_temp.sign_in('Di'); end $$;
set local role authenticated;
do $$
begin
  assert pg_temp.found('gamma') = array['gamma: ask 3'], format('an ask series, its hide issue not counted: %s', pg_temp.found('gamma'));
  assert pg_temp.found('epsilon') = array['epsilon quiet: order 0'], format('an all-hide series on the Series list is left out: %s', pg_temp.found('epsilon'));
  assert pg_temp.found('lambda') = array['lambda: ask 1'], format('open ones all hide, a back issue still shows: %s', pg_temp.found('lambda'));
  assert pg_temp.found('alpha') = array['alpha: order 2'], format('an order series: %s', pg_temp.found('alpha'));
end $$;
set local role anon;
do $$
begin
  assert pg_temp.found('gamma') = array['gamma: ask 3'], format('a visitor: %s', pg_temp.found('gamma'));
end $$;
reset role;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000a1';
set local role authenticated;
do $$
begin
  assert pg_temp.found('eta') = array['beta: order 2', 'theta: order 2', 'zeta: ask 1'], format('staff see the same: %s', pg_temp.found('eta'));
  assert pg_temp.found('epsilon') = array['epsilon quiet: order 0'], format('staff, the Series list: %s', pg_temp.found('epsilon'));
end $$;
reset role;

-- hide series are left out before the limit of 20, not after it.
do $$
begin
  insert into public.series_catalog (key, title, publisher)
  select 'kappa ' || n, 'KAPPA ' || chr(96 + n), 'Pub' from generate_series(1, 25) n;
  insert into public.items (title, issue_number, status, publisher, order_state, series_key)
  select 'ZZ', n::text, 'available', 'Pub', 'hide', 'kappa ' || n from generate_series(1, 5) n;
  assert (select count(*) from public.search_series('kappa')) = 20, 'still 20 series';
  assert not exists (select 1 from public.search_series('kappa') where order_state = 'hide'), 'none of them hide';
end $$;

-- A follow's quantity on an open title that became ask: it can go down, not up.
do $$
declare v_follow bigint; r jsonb;
begin
  perform pg_temp.sign_in('Ann');
  select s.id into v_follow from public.subscriptions s join public.customers c on c.id = s.customer_id where c.first_name = 'Ann' and s.key = 'alpha';
  perform public.set_follow_quantity(v_follow, 2);
  update public.items set order_state = 'ask' where title = 'ALPHA' and issue_number = '2';
  r := public.set_follow_quantity(v_follow, 3);
  assert r = '{"updated": 1, "skipped": 1}'::jsonb, format('raising: %s', r);
  assert (select array_agg(r2.quantity::int order by i.issue_number) from public.reservations r2 join public.items i on i.id = r2.item_id
          where i.title = 'ALPHA') = array[3, 2], 'the ask title keeps its 2 copies';
  r := public.set_follow_quantity(v_follow, 1);
  assert r = '{"updated": 2, "skipped": 0}'::jsonb, format('lowering: %s', r);
  assert (select array_agg(r2.quantity::int order by i.issue_number) from public.reservations r2 join public.items i on i.id = r2.item_id
          where i.title = 'ALPHA') = array[1, 1], 'both go down';
end $$;

-- Every title on order: the sweep adds the same list as before this change, and there are no notes.
do $$
begin
  update public.items set order_state = 'order';
  delete from public.reservations;
  delete from public.pull_list_exclusions;
  assert public.apply_subscriptions() = 23, 'twenty-three lines';
  assert pg_temp.list('Ann') = array['ALPHA 1', 'ALPHA 2', 'ALPHA 3'], format('Ann: %s', pg_temp.list('Ann'));
  assert pg_temp.list('Bo') = array['BETA 4', 'BETA 5'], format('Bo: %s', pg_temp.list('Bo'));
  assert pg_temp.list('Cy') = array['BETA 4', 'BETA 4 CVR B OTHER', 'BETA 4 CVR C OTHER', 'BETA 5', 'BETA 5 CVR B OTHER'], format('Cy: %s', pg_temp.list('Cy'));
  assert pg_temp.list('Di') = array['GAMMA 1', 'GAMMA 2', 'GAMMA 3'], format('Di: %s', pg_temp.list('Di'));
  assert pg_temp.list('Ed') = array['DELTA 1', 'DELTA 2'], format('Ed, without the mature one: %s', pg_temp.list('Ed'));
  assert pg_temp.list('Flo') = array['THETA 1 CVR B PAT INKER', 'THETA 2 CVR B PAT INKER'], format('Flo: %s', pg_temp.list('Flo'));
  assert pg_temp.list('Gus') = array['THETA 1', 'THETA 2'], format('Gus: %s', pg_temp.list('Gus'));
  assert pg_temp.list('Hal') = pg_temp.list('Flo') and pg_temp.list('Ivy') = pg_temp.list('Flo'), 'Hal and Ivy';
  perform pg_temp.sign_in('Ann');
  assert pg_temp.notes() = '{}', 'no notes when every title can be ordered';
  assert (public.series_follow_preview('alpha')->>'issues')::int = 3 and (public.series_follow_preview('alpha')->>'ask')::int = 0
     and (public.series_follow_preview('alpha')->>'ask_covers')::int = 0, 'the preview counts all three';
end $$;

-- Who may call what.
do $$
begin
  assert has_function_privilege('authenticated', 'public.my_follow_notes()', 'execute')
     and not has_function_privilege('anon', 'public.my_follow_notes()', 'execute'), 'my_follow_notes: signed-in customers only';
  assert has_function_privilege('authenticated', 'public.series_order_state(text)', 'execute')
     and has_function_privilege('anon', 'public.series_order_state(text)', 'execute'), 'series_order_state: everyone';
  assert has_function_privilege('authenticated', 'public.search_series(text)', 'execute')
     and has_function_privilege('anon', 'public.search_series(text)', 'execute'), 'search_series: everyone';
  assert not has_function_privilege('authenticated', 'public._follow_matches(bigint)', 'execute')
     and not has_function_privilege('anon', 'public._follow_matches(bigint)', 'execute'), '_follow_matches: internal';
  assert not has_function_privilege('authenticated', 'public.apply_subscriptions(bigint, int)', 'execute')
     and not has_function_privilege('anon', 'public.apply_subscriptions(bigint, int)', 'execute'), 'apply_subscriptions: internal';
  assert has_function_privilege('authenticated', 'public.series_follow_preview(text)', 'execute')
     and not has_function_privilege('anon', 'public.series_follow_preview(text)', 'execute'), 'series_follow_preview: signed in';
end $$;

rollback;
