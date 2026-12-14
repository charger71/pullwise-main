-- Distributor rule, step 2a, task 1 (20270504000000_distributor_choices.sql): the catalog's defaults, a shop's own
-- choices, the per-shop switch, and the ordering checks that now accept any registered distributor.
-- Run with tools/test-db.sh. One transaction, rolled back. A failed check raises an exception.
\set ON_ERROR_STOP on
set client_min_messages = warning;
begin;

insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000000a1', 'owner@example.com');
insert into public.staff (user_id, name, is_owner) values ('00000000-0000-0000-0000-0000000000a1', 'Olive Owner', true);
update public.trust_settings set verification_enabled = false;
grant select on public.items to anon, authenticated; -- hosted Supabase grants these by default; the local stand-in doesn't

-- The seeds.
do $$
begin
  assert (select default_rank from public.distributors where key = 'prh') = 1, 'prh ranks first';
  assert (select default_rank from public.distributors where key = 'lunar') = 2, 'lunar ranks second';
  assert (select default_rank from public.distributors where key = 'other') is null, 'other has no rank';
  assert (select count(*) from public.distributor_publisher_defaults) = 4, 'four default choices';
  assert (select count(*) from public.distributor_publisher_defaults
          where publisher_key in ('dc', 'titan') and format in ('issues', 'trades') and distributor = 'lunar') = 4,
    'dc and titan, both formats, go to lunar';
  assert (select count(*) from public.distributor_rule) = 1, 'one rule row';
  assert (select enabled from public.distributor_rule) = false, 'the switch starts off';
  assert (select count(*) from public.shop_distributors) = 0 and (select count(*) from public.shop_publisher_choices) = 0,
    'no shop choices yet';
end $$;

-- updated_at moves only when something else changed, on the defaults and on the distributors.
do $$
declare
  old_ts timestamptz := timestamptz '2020-01-01 00:00:00+00';
begin
  alter table public.distributor_publisher_defaults disable trigger distributor_publisher_defaults_touch;
  update public.distributor_publisher_defaults set updated_at = old_ts;
  alter table public.distributor_publisher_defaults enable trigger distributor_publisher_defaults_touch;
  update public.distributor_publisher_defaults set distributor = 'lunar' where publisher_key = 'dc' and format = 'issues';
  assert (select updated_at from public.distributor_publisher_defaults where publisher_key = 'dc' and format = 'issues') = old_ts,
    'the same distributor leaves updated_at';
  update public.distributor_publisher_defaults set distributor = 'prh' where publisher_key = 'dc' and format = 'issues';
  assert (select updated_at from public.distributor_publisher_defaults where publisher_key = 'dc' and format = 'issues') > old_ts,
    'a new distributor moves updated_at';
  assert (select updated_at from public.distributor_publisher_defaults where publisher_key = 'dc' and format = 'trades') = old_ts,
    'other defaults are untouched';
  update public.distributor_publisher_defaults set distributor = null where publisher_key = 'titan' and format = 'trades';
  assert (select updated_at from public.distributor_publisher_defaults where publisher_key = 'titan' and format = 'trades') > old_ts,
    'removing a default is a change shops must see';

  alter table public.distributors disable trigger distributors_touch;
  update public.distributors set updated_at = old_ts;
  alter table public.distributors enable trigger distributors_touch;
  update public.distributors set default_rank = 1 where key = 'prh';
  assert (select updated_at from public.distributors where key = 'prh') = old_ts, 'the same rank leaves updated_at';
  update public.distributors set default_rank = 3 where key = 'prh';
  assert (select updated_at from public.distributors where key = 'prh') > old_ts, 'a new rank moves updated_at';
  update public.distributors set default_rank = 1 where key = 'prh';
end $$;

-- Any registered distributor is accepted on a title; an unknown one is not.
do $$
begin
  begin
    insert into public.items (title, issue_number, distributor, sku) values ('Nope', '1', 'nope', 'N1');
    assert false, 'an unregistered distributor must be refused';
  exception when foreign_key_violation then null;
  end;
  insert into public.distributors (key, name) values ('sns', 'Simon & Schuster');
  insert into public.items (title, issue_number, distributor, sku, foc_date)
  values ('Manga', '1', 'sns', 'S1', public.shop_today() + 7);
  begin
    insert into public.distributors (key, name) values ('all', 'All');
    assert false, 'all is reserved';
  exception when check_violation then null;
  end;
  begin
    insert into public.distributors (key, name) values ('none', 'None');
    assert false, 'none is reserved';
  exception when check_violation then null;
  end;
  assert exists (select 1 from public.items where sku = 'S1' and distributor = 'sns'), 'a registered distributor saves';
  insert into public.items (title, issue_number, foc_date) values ('Loose', '1', public.shop_today() + 7);
end $$;

-- The ordering checks follow the registry.
set local role authenticated;
set local request.jwt.claim.role = 'authenticated';
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000a1';
do $$
declare
  v_item bigint;
  v_sub text;
begin
  perform * from public.staff_order_cutoffs('sns');
  perform * from public.staff_order_cutoffs('lunar');
  perform * from public.staff_order_cutoffs('none');
  begin
    perform * from public.staff_order_cutoffs('nope');
    assert false, 'an unknown distributor must be refused';
  exception when sqlstate 'P0001' then
    assert sqlerrm = 'Pick a distributor.', 'message: ' || sqlerrm;
  end;
  begin
    perform * from public.staff_order_cutoffs(null);
    assert false, 'no distributor must be refused';
  exception when sqlstate 'P0001' then null;
  end;

  -- A title with no distributor still records a submission, under none.
  select id into v_item from public.items where title = 'Loose';
  perform * from public.staff_set_submitted(v_item, 2);
  select distributor into v_sub from public.order_submissions order by id desc limit 1;
  assert v_sub = 'none', 'recorded under none: ' || coalesce(v_sub, 'null');
end $$;
reset role;

-- Who can read what.
insert into public.shop_distributors (distributor, mode, rank) values ('lunar', 'order', 1);
set local role anon;
do $$
begin
  assert (select count(*) from public.distributor_publisher_defaults) = 4, 'anon reads the catalog defaults';
  assert (select count(*) from public.distributors) >= 4, 'anon reads distributors';
  assert (select count(*) from public.shop_distributors) = 0, 'anon sees none of the shop''s own settings';
  assert (select count(*) from public.distributor_rule) = 0, 'anon cannot see the switch';
end $$;
reset role;
set local role authenticated;
set local request.jwt.claim.role = 'authenticated';
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000a1';
do $$
begin
  assert (select count(*) from public.shop_distributors) = 1, 'staff read the shop''s settings';
  assert (select count(*) from public.distributor_rule) = 1, 'staff read the switch';
  assert (select count(*) from public.shop_publisher_choices) = 0, 'staff read the choices';
  begin
    update public.distributor_rule set enabled = true;
    assert false, 'staff cannot write yet';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
do $$
begin
  assert (select enabled from public.distributor_rule) = false, 'the switch is still off';
end $$;

-- A second rule row is impossible.
do $$
begin
  begin
    insert into public.distributor_rule (id) values (2);
    assert false, 'only one rule row';
  exception when check_violation then null;
  end;
end $$;

rollback;
