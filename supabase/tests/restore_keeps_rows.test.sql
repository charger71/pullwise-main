-- A restore puts rows back as the backup has them: the rules for new rows don't run on them
-- (20270519000000_restore_keeps_rows.sql). Each check takes rows as they are, restores them with Replace, and
-- compares. Run with tools/test-db.sh. One transaction, rolled back.
\set ON_ERROR_STOP on
set client_min_messages = warning;
begin;

insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'owner@example.com'),
  ('00000000-0000-0000-0000-0000000000c1', 'dana@example.com');
insert into public.staff (user_id, name, is_owner) values ('00000000-0000-0000-0000-0000000000a1', 'Owner', true);

insert into public.items (id, title, issue_number, status, creators, foc_date) overriding system value values
  (9401, 'SAGA', '1', 'pre_order', 'Jane Writer, Joe Artist', current_date + 30),
  (9402, 'SAGA', '2', 'pre_order', null, current_date + 30);
-- A title staff unhid, although its name is one new titles are hidden for.
update public.items set title = 'SAGA EXCLUSIVE', hidden = false where id = 9402;

insert into public.locations (name) values ('Home shop'), ('Picked up here');
insert into public.customers (first_name, last_name, email, user_id, home_location_id)
select 'Dana', 'Reader', 'dana@example.com', '00000000-0000-0000-0000-0000000000c1', id from public.locations where name = 'Home shop';
update public.customer_standing set account_state = 'proven', unapproved_reason = null;

-- Dana has an open line from a follow and one added by hand, both last changed long ago and moved to the other shop;
-- then their list was paused.
do $$
declare
  d public.customers;
begin
  select * into d from public.customers where email = 'dana@example.com';
  insert into public.reservations (order_id, item_id, quantity, source) values
    (public._pull_list_order(d), 9401, 1, 'series'),
    (public._pull_list_order(d), 9402, 2, 'manual');
end $$;
set local session_replication_role = replica; -- set the old stamps without the triggers changing them again
update public.reservations set updated_at = '2026-01-02T03:04:05Z', updated_by = '00000000-0000-0000-0000-0000000000c1',
  updated_via = 'customer', location_id = (select id from public.locations where name = 'Picked up here');
set local session_replication_role = origin;
update public.customer_standing set paused_at = now(), paused_reason = 'manual';

create temp table before_items as select * from public.items;
create temp table before_lines as select * from public.reservations;
create temp table before_creators as select * from public.item_creators;

set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000a1';
set local request.jwt.claim.role = 'authenticated';

do $$
declare
  v_bad text;
begin
  assert (select count(*) from before_creators) = 2, 'the test needs creators built from the credits';
  -- Titles, their creators and the pull list lines, all ticked together, as "tick all" does.
  perform public.restore_stage_put('items', 0, (select jsonb_agg(to_jsonb(x)) from before_items x));
  perform public.restore_stage_put('item_creators', 0, (select jsonb_agg(to_jsonb(x)) from before_creators x));
  perform public.restore_stage_put('reservations', 0, (select jsonb_agg(to_jsonb(x)) from before_lines x));
  perform public.restore_apply_all(array['items', 'item_creators', 'reservations'], true);

  assert (select count(*) from public.item_creators) = 2, 'the creators are restored once';
  assert (select not hidden from public.items where id = 9402), 'a title staff unhid stays unhidden';
  assert (select count(*) from public.reservations) = 2,
    'a paused customer''s lines all come back, got ' || (select count(*) from public.reservations);
  select string_agg(b.id::text, ', ') into v_bad from before_lines b join public.reservations r using (id)
  where (r.updated_at, r.updated_by, r.updated_via, r.location_id) is distinct from (b.updated_at, b.updated_by, b.updated_via, b.location_id);
  assert v_bad is null, 'lines keep who changed them, when, and their location; changed: ' || v_bad;
end $$;

-- A restore of titles alone still builds their creators from the credits.
do $$
begin
  delete from public.reservations; -- or replacing titles alone is refused
  perform public.restore_stage_put('items', 0, (select jsonb_agg(to_jsonb(x)) from before_items x));
  perform public.restore_apply_all(array['items'], true);
  assert (select count(*) from public.item_creators) = 2, 'creators are rebuilt when they are not ticked';
end $$;

-- A full restore takes longer than the 8 s the API gives a signed-in request, so the function sets its own limit.
do $$
begin
  assert (select 'statement_timeout=60s' = any (proconfig) from pg_proc where oid = 'public.restore_apply_all(text[], boolean)'::regprocedure),
    'restore_apply_all has its own time limit';
end $$;

-- Outside a restore the rules still run.
select set_config('app.restoring', '', true);
do $$
declare
  d public.customers;
begin
  delete from public.reservations;
  select * into d from public.customers where email = 'dana@example.com';
  insert into public.reservations (order_id, item_id, quantity, source) values (public._pull_list_order(d), 9401, 1, 'series');
  assert not exists (select 1 from public.reservations), 'a follow still adds nothing for a paused customer';
  insert into public.items (title, issue_number, status) values ('SAGA EXCLUSIVE', '3', 'pre_order');
  assert (select hidden from public.items where issue_number = '3' and title = 'SAGA EXCLUSIVE'), 'a new exclusive cover is still hidden';
end $$;

rollback;
\echo 'restore_keeps_rows tests passed'
