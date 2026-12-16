-- Catalog distributor defaults, step 2d, task 2 (20270517000000_default_change_notes.sql): what a change to the catalog's
-- defaults does in one shop (its reach), the change rows the shop copies, and the note it keeps of each.
-- Run with tools/test-db.sh. One transaction, rolled back. A failed check raises an exception.
\set ON_ERROR_STOP on
set client_min_messages = warning;
begin;

insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'owner@example.com'),
  ('00000000-0000-0000-0000-0000000000b1', 'staff@example.com'),
  ('00000000-0000-0000-0000-0000000000c1', 'customer@example.com');
insert into public.staff (user_id, name, is_owner) values ('00000000-0000-0000-0000-0000000000a1', 'Olive Owner', true), ('00000000-0000-0000-0000-0000000000b1', 'Stan Staff', false);

-- The defaults as in catalog_defaults.test.sql: PRH first, Lunar second; DC issues and Titan Comics issues default to Lunar,
-- so DC trades follow the issues to Lunar.
delete from public.distributor_publisher_defaults;
insert into public.distributor_publisher_defaults (publisher_key, format, distributor) values ('dc', 'issues', 'lunar'), ('titan comics', 'issues', 'lunar');

-- As in distributor_settings.test.sql: a catalog title saved with one distributor's code, then given the other's listing.
-- Lunar: cutoff in 14 days, out in 40. PRH: cutoff in 21 days, out in 47.
create function pg_temp.title(p_title text, p_publisher text, p_category text, p_distributor text) returns void language sql as $$
  insert into public.items (title, issue_number, publisher, category_id, status, distributor, sku, retail_price, foc_date, release_date,
                            catalog_id, home_distributor, home_sku, catalog_category)
  values (p_title, '1', p_publisher, (select id from public.categories where slug = p_category), 'pre_order', p_distributor, p_distributor || ' ' || p_title,
          case when p_distributor = 'prh' then 5.99 else 4.99 end,
          public.shop_today() + case when p_distributor = 'prh' then 21 else 14 end,
          public.shop_today() + case when p_distributor = 'prh' then 47 else 40 end,
          9000 + (select count(*) from public.items), p_distributor, p_distributor || ' ' || p_title, p_category) $$;
create function pg_temp.listing(p_title text, p_distributor text, p_cutoff int default null) returns void language sql as $$
  insert into public.item_listings (item_id, distributor, stock_code, price_usd, foc_date, on_sale_date)
  select id, p_distributor, p_distributor || ' ' || p_title, case when p_distributor = 'prh' then 5.99 else 4.99 end,
         public.shop_today() + coalesce(p_cutoff, case when p_distributor = 'prh' then 21 else 14 end),
         public.shop_today() + case when p_distributor = 'prh' then 47 else 40 end
  from public.items where title = p_title $$;
create function pg_temp.id(p_title text) returns bigint language sql as $$ select id from public.items where title = p_title $$;
create function pg_temp.become(p_user text) returns void language sql as $$
  select set_config('request.jwt.claim.sub', case p_user when 'owner' then '00000000-0000-0000-0000-0000000000a1'
    when 'staff' then '00000000-0000-0000-0000-0000000000b1'
    else '00000000-0000-0000-0000-0000000000c1' end, true) $$;
-- The error a call ends with, as "code message"; null when it works (its changes then stay).
create function pg_temp.error(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return null;
exception when others then
  return sqlstate || ' ' || sqlerrm;
end $$;
-- Everything a preview must leave alone: the defaults with their updated_at, and every title.
create function pg_temp.state() returns text language sql as $$
  select md5(concat_ws('|',
    (select string_agg(concat_ws(' ', key, name, status, default_rank, updated_at), ',' order by key) from public.distributors),
    (select string_agg(concat_ws(' ', id, publisher_key, format, distributor, updated_at), ',' order by id) from public.distributor_publisher_defaults),
    (select string_agg(i::text, ',' order by i.id) from public.items i),
    (select string_agg(l::text, ',' order by l.id) from public.item_listings l))) $$;
create function pg_temp.notes() returns text language sql as $$
  select coalesce(string_agg(change_id || ' ' || reached::text, ', ' order by change_id), '-') from public.default_change_notes $$;

-- DC Trade: Lunar and PRH; Ann reserves 2 copies. DC Issue: Lunar and PRH. Image Comic: PRH and Lunar, so the order picks it.
-- Held: with PRH, though its choice is Lunar, whose cutoff has passed: it stays (it already differs before any change).
-- Held Later: with Lunar; its PRH cutoff has passed, so the trades change can't take it there. Pending: with Other, which
-- the rule never picks, so it is waiting to move before the change and after it; Bea reserves 5 copies.
-- Sent: Lunar and PRH, copies sent to Lunar; Cy reserves 3 copies.
select pg_temp.title('DC Trade', 'DC Black Label', 'trades', 'lunar'), pg_temp.title('DC Issue', 'DC Comics', 'comics', 'lunar'),
       pg_temp.title('Image Comic', 'Image Comics', 'comics', 'prh'), pg_temp.title('Held', 'DC Black Label', 'trades', 'prh'),
       pg_temp.title('Held Later', 'DC Black Label', 'trades', 'lunar'), pg_temp.title('Pending', 'DC Black Label', 'trades', 'other'),
       pg_temp.title('Sent', 'DC Black Label', 'trades', 'lunar');
select pg_temp.listing('DC Trade', 'prh'), pg_temp.listing('DC Issue', 'prh'), pg_temp.listing('Image Comic', 'lunar'),
       pg_temp.listing('Held', 'lunar', -1), pg_temp.listing('Held Later', 'prh', -1), pg_temp.listing('Pending', 'lunar'),
       pg_temp.listing('Pending', 'prh'), pg_temp.listing('Sent', 'prh');
insert into public.customers (email, first_name, phone) values ('ann@example.com', 'Ann', '555-0001'), ('bea@example.com', 'Bea', '555-0002'),
  ('cy@example.com', 'Cy', '555-0003');
insert into public.reservation_orders (name, phone, email, customer_id, kind)
select c.first_name, c.phone, c.email, c.id, 'pull_list' from public.customers c;
insert into public.reservations (order_id, item_id, quantity, status)
select o.id, pg_temp.id(v.title), v.quantity, 'open'
from (values ('Ann', 'DC Trade', 2), ('Bea', 'Pending', 5), ('Cy', 'Sent', 3)) v (name, title, quantity)
join public.reservation_orders o on o.name = v.name;
insert into public.order_submissions (foc_date, distributor, location_id) values (public.shop_today() + 14, 'lunar', public.default_location_id());
insert into public.order_submission_lines (submission_id, item_id, quantity) select max(id), pg_temp.id('Sent'), 4 from public.order_submissions;
update public.distributor_rule set enabled = true;

create temp table changes (name text primary key, changes jsonb);
insert into changes values
  ('dc trades', '[{"what":"trades","publisher":"dc","from":null,"to":"prh"}]'),
  ('order', '[{"what":"order","from":["prh","lunar"],"to":["lunar","prh"]}]');
create function pg_temp.change(p_name text) returns jsonb language sql as $$ select changes from changes where name = p_name $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Who may call what
-- ---------------------------------------------------------------------------------------------------------------------
do $$
begin
  assert has_function_privilege('service_role', 'public.default_change_preview(jsonb)', 'execute')
     and not has_function_privilege('authenticated', 'public.default_change_preview(jsonb)', 'execute')
     and not has_function_privilege('anon', 'public.default_change_preview(jsonb)', 'execute'), 'the preview is for the service role';
  assert (select p.proconfig @> array['search_path=public', 'statement_timeout=60s'] from pg_proc p
          where p.oid = 'public.default_change_preview(jsonb)'::regprocedure), 'the preview has a minute, set in its header for the Data API';
  assert has_function_privilege('service_role', 'public.catalog_apply_default_changes(jsonb)', 'execute')
     and not has_function_privilege('authenticated', 'public.catalog_apply_default_changes(jsonb)', 'execute'), 'the copy is for the service role';
  assert has_function_privilege('service_role', 'public.settle_default_changes()', 'execute')
     and not has_function_privilege('authenticated', 'public.settle_default_changes()', 'execute'), 'settling is for the service role';
  assert has_function_privilege('authenticated', 'public.dismiss_default_change(bigint)', 'execute')
     and not has_function_privilege('anon', 'public.dismiss_default_change(bigint)', 'execute'), 'staff dismiss a note';
  assert not has_function_privilege('authenticated', 'public._effective_choices(text[])', 'execute')
     and not has_function_privilege('authenticated', 'public._with_defaults(jsonb, text)', 'execute')
     and not has_function_privilege('authenticated', 'public._change_publishers(jsonb)', 'execute')
     and not has_function_privilege('authenticated', 'public._change_holds(jsonb, jsonb)', 'execute')
     and not has_function_privilege('anon', 'public._effective_choices(text[])', 'execute'), 'the helpers are internal';
  assert has_table_privilege('authenticated', 'public.default_change_notes', 'select')
     and not has_table_privilege('authenticated', 'public.default_change_notes', 'update')
     and not has_table_privilege('anon', 'public.default_change_notes', 'select'), 'staff read notes through RLS, nobody writes them';
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- What the shop uses
-- ---------------------------------------------------------------------------------------------------------------------
do $$
begin
  assert public._effective_choices(array['dc:issues', 'dc:trades', 'image:issues']) =
    '{"order":["prh","lunar"],"dc:issues":"lunar","dc:trades":"issues","image:issues":"ranked"}',
    'effective choices: ' || public._effective_choices(array['dc:issues', 'dc:trades', 'image:issues']);
  insert into public.shop_publisher_choices values ('dc', 'trades', null), ('image', 'issues', 'lunar');
  insert into public.shop_distributors (distributor, mode) values ('prh', 'ask_in_store');
  assert public._effective_choices(array['dc:trades', 'image:issues']) = '{"order":["lunar"],"dc:trades":"ranked","image:issues":"lunar"}',
    'the shop''s own choices, and only the distributors it orders from: ' || public._effective_choices(array['dc:trades', 'image:issues']);
  delete from public.shop_publisher_choices;
  delete from public.shop_distributors;
  assert public._effective_choices(null) = '{"order":["prh","lunar"]}', 'no keys: the order alone';
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- The preview
-- ---------------------------------------------------------------------------------------------------------------------
do $$
declare
  v_before text := pg_temp.state();
  v jsonb;
begin
  assert (select count(*) from public._order_moves(null) m where m.differs and not m.locked) = 1, 'setup: only Pending waits to move';
  v := public.default_change_preview(pg_temp.change('dc trades'));
  assert v = jsonb_build_object('rule_on', true, 'reached', pg_temp.change('dc trades'), 'titles', 1, 'customers', 1, 'copies', 2),
    'DC trades to PRH: DC Trade moves, Ann''s 2 copies; Held, Held Later, Pending and Sent are not counted: ' || v;
  assert pg_temp.state() = v_before, 'the preview writes nothing';
  assert current_setting('lock_timeout') = '0', 'the preview''s lock timeout ends with it: ' || current_setting('lock_timeout');

  insert into public.shop_publisher_choices values ('dc', 'trades', 'lunar');
  v := public.default_change_preview(pg_temp.change('dc trades'));
  assert v = '{"rule_on":true,"reached":[],"titles":0,"customers":0,"copies":0}', 'the shop''s own DC trades choice: nothing reached: ' || v;
  delete from public.shop_publisher_choices;

  insert into public.shop_distributors (distributor, rank) values ('lunar', 1), ('prh', 2);
  v := public.default_change_preview(pg_temp.change('order'));
  assert v = '{"rule_on":true,"reached":[],"titles":0,"customers":0,"copies":0}', 'the shop already ranks Lunar first: nothing reached: ' || v;
  delete from public.shop_distributors;
  v_before := pg_temp.state();
  v := public.default_change_preview(pg_temp.change('order'));
  assert v = jsonb_build_object('rule_on', true, 'reached', pg_temp.change('order'), 'titles', 1, 'customers', 0, 'copies', 0),
    'the order: Image Comic moves; DC Issue follows its publisher default, not the order: ' || v;
  assert pg_temp.state() = v_before, 'an order preview writes nothing';

  v := public.default_change_preview(pg_temp.change('order') || pg_temp.change('dc trades'));
  assert v = jsonb_build_object('rule_on', true, 'reached', pg_temp.change('order') || pg_temp.change('dc trades'), 'titles', 2, 'customers', 1, 'copies', 2),
    'both at once: ' || v;

  update public.distributor_rule set enabled = false;
  v := public.default_change_preview(pg_temp.change('dc trades'));
  assert v = '{"rule_on":false,"reached":[],"titles":0,"customers":0,"copies":0}', 'the rule off: nothing: ' || v;
  update public.distributor_rule set enabled = true;
  assert pg_temp.error('select public.default_change_preview(''{}'')') = 'P0001 Send the changes as a list.', 'not a list: refused';
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Copying change rows, and settling them
-- ---------------------------------------------------------------------------------------------------------------------
create function pg_temp.copy(p_id int, p_changes jsonb, p_days_ago int default 0) returns jsonb language sql as $$
  select public.catalog_apply_default_changes(jsonb_build_array(jsonb_build_object(
    'id', p_id, 'changes', p_changes, 'changed_at', now() - make_interval(days => p_days_ago)))) $$;
-- What admin_startup() gives the owner. default_notes() is what it calls, which a signed-in user may call (admin_startup()
-- itself runs as the user, and this database's stand-in roles can't read every table it reads).
create function pg_temp.default_notes() returns jsonb language plpgsql as $$
declare
  v jsonb;
begin
  perform pg_temp.become('owner');
  set local role authenticated;
  v := public.default_notes();
  reset role;
  assert public.admin_startup() -> 'default_notes' = v, 'admin_startup lists the same notes';
  return v;
end $$;

do $$
declare
  v jsonb;
begin
  v := pg_temp.copy(1, pg_temp.change('dc trades'));
  assert v = '{"inserted":1,"updated":0,"unchanged":0,"failed":0,"error":null}', 'a new change row: ' || v;
  v := pg_temp.copy(1, pg_temp.change('dc trades'));
  assert v = '{"inserted":0,"updated":0,"unchanged":1,"failed":0,"error":null}', 'the same again: unchanged: ' || v;
  v := public.catalog_apply_default_changes('[{"id": 99, "changes": null}]');
  assert (v ->> 'failed')::int = 1 and v ->> 'error' like 'default change 99: %', 'a broken row fails alone: ' || v;

  -- It arrived before its defaults: it waits.
  assert public.settle_default_changes() = 0 and pg_temp.notes() = '-', 'the defaults haven''t arrived: it waits, got ' || pg_temp.notes();
  insert into public.distributor_publisher_defaults (publisher_key, format, distributor) values ('dc', 'trades', 'prh');
  assert public.settle_default_changes() = 1, 'the defaults arrived: settled';
  assert pg_temp.notes() = '1 ' || pg_temp.change('dc trades')::text, 'the note says what reached the shop: ' || pg_temp.notes();
  assert public.settle_default_changes() = 0, 'settled once';
  v := pg_temp.default_notes();
  assert jsonb_array_length(v) = 1 and v -> 0 ->> 'id' = '1' and v -> 0 -> 'reached' = pg_temp.change('dc trades')
     and v -> 0 -> 'effective' = '{"order":["prh","lunar"],"dc:trades":"prh"}' and v -> 0 ? 'changed_at',
    'the admin lists it, with what the shop uses now: ' || v;

  -- The publisher's name is kept with the note, as staff who aren't owners can't ask distributor_publishers() for it.
  perform pg_temp.become('staff');
  assert pg_temp.error('select * from public.distributor_publishers()') = '42501 Owners only.', 'setup: not an owner';
  set local role authenticated;
  v := public.default_notes();
  reset role;
  assert v -> 0 -> 'publishers' = '[{"key": "dc", "name": "DC"}]', 'staff see the publisher''s name: ' || v::text;
  perform pg_temp.become('owner');
  assert (select name from public.distributor_publishers() where key = 'dc') = v #>> '{0,publishers,0,name}', 'the name the Distributors tab shows';

  perform pg_temp.become('customer');
  set local role authenticated;
  assert (select count(*) from public.default_change_notes) = 0, 'a customer reads no notes';
  assert public.default_notes() = '[]', 'nor lists them';
  reset role;
  assert pg_temp.error('select public.dismiss_default_change(1)') = '42501 Staff only.', 'a customer can''t dismiss one';
  v := pg_temp.default_notes(); -- signs in as the owner
  perform public.dismiss_default_change(1);
  assert (select dismissed_by from public.default_change_notes where change_id = 1) = '00000000-0000-0000-0000-0000000000a1', 'who dismissed it';
  assert pg_temp.default_notes() = '[]', 'dismissed: no longer listed';

  -- Two changes to DC issues; the shop has the second's defaults: the first settles with nothing.
  perform pg_temp.copy(2, '[{"what":"issues","publisher":"dc","from":"lunar","to":"prh"}]');
  perform pg_temp.copy(3, '[{"what":"issues","publisher":"dc","from":"prh","to":null}]');
  update public.distributor_publisher_defaults set distributor = null where publisher_key = 'dc' and format = 'issues';
  assert public.settle_default_changes() = 2, 'both settled';
  assert (select publishers from public.default_change_notes where change_id = 2) = '[]', 'nothing reached: no names kept';
  assert pg_temp.notes() = '1 ' || pg_temp.change('dc trades')::text || ', 2 [], 3 [{"to": null, "from": "prh", "what": "issues", "publisher": "dc"}]',
    'the older settles with nothing, the newer reached the shop: ' || pg_temp.notes();

  -- A week old and its defaults never arrived: settled with nothing.
  perform pg_temp.copy(4, '[{"what":"issues","publisher":"titan comics","from":"lunar","to":"prh"}]', 8);
  assert public.settle_default_changes() = 1 and pg_temp.notes() like '%, 4 []', 'a week old: settled with nothing: ' || pg_temp.notes();

  -- Copied late: dated 3 days ago, first copied now, its defaults already here: settled with nothing, no note shows.
  perform pg_temp.copy(9, '[{"what":"issues","publisher":"titan comics","from":"prh","to":"lunar"}]', 3);
  assert (select copied_at from public.default_changes where id = 9) = now(), 'the copy records when the shop copied it';
  assert public.settle_default_changes() = 1 and pg_temp.notes() like '%, 9 []', 'copied late: settled with nothing: ' || pg_temp.notes();
  assert not exists (select 1 from jsonb_array_elements(pg_temp.default_notes()) n where n ->> 'id' = '9'), 'copied late: no note shows';
  update public.default_changes set copied_at = '2020-01-01 00:00:00+00' where id = 9;
  assert (pg_temp.copy(9, '[{"what":"issues","publisher":"titan comics","from":"prh","to":"lunar"}]', 2) ->> 'updated') = '1'
     and (select copied_at from public.default_changes where id = 9) = '2020-01-01 00:00:00+00', 'an update leaves copied_at alone';

  -- The rule off: settled with nothing.
  update public.distributor_rule set enabled = false;
  perform pg_temp.copy(5, pg_temp.change('order'));
  update public.distributors set default_rank = case key when 'lunar' then 1 when 'prh' then 2 else default_rank end;
  assert public.settle_default_changes() = 1, 'the rule off: settled';
  assert (select reached from public.default_change_notes where change_id = 5) = '[]', 'the rule off: settled with nothing: ' || pg_temp.notes();
  update public.distributor_rule set enabled = true;

  -- The order, reached; then more than three notes: the newest three, newest first.
  perform pg_temp.copy(6, '[{"what":"order","from":["lunar","prh"],"to":["prh","lunar"]}]');
  update public.distributors set default_rank = case key when 'lunar' then 2 when 'prh' then 1 else default_rank end;
  perform pg_temp.copy(7, '[{"what":"issues","publisher":"titan comics","from":"lunar","to":"prh"}]');
  perform pg_temp.copy(8, '[{"what":"trades","publisher":"dc","from":"prh","to":"lunar"}]');
  update public.distributor_publisher_defaults set distributor = 'prh' where publisher_key = 'titan comics';
  update public.distributor_publisher_defaults set distributor = 'lunar' where publisher_key = 'dc' and format = 'trades';
  assert public.settle_default_changes() = 3, 'three settled';
  v := pg_temp.default_notes();
  assert (select jsonb_agg(n -> 'id') from jsonb_array_elements(v) n) = '[8, 7, 6]', 'the newest three, newest first: ' || v;
  assert v -> 2 -> 'effective' = '{"order":["prh","lunar"]}', 'the order note names the shop''s order: ' || (v -> 2);
  assert v -> 0 -> 'effective' = '{"order":["prh","lunar"],"dc:trades":"lunar"}', 'a publisher note: ' || (v -> 0);
  assert v -> 2 -> 'publishers' = '[]', 'an order note has no publishers: ' || (v -> 2)::text;
  assert v -> 1 -> 'publishers' = '[{"key": "titan comics", "name": "Titan"}]', 'no titles from a publisher: its family name, as on the Distributors tab: ' || (v -> 1)::text;

  -- One publisher's issues and trades in one change: its name once.
  perform pg_temp.copy(10, '[{"what":"issues","publisher":"dc","from":null,"to":"prh"},{"what":"trades","publisher":"dc","from":"lunar","to":"prh"}]');
  update public.distributor_publisher_defaults set distributor = 'prh' where publisher_key = 'dc';
  assert public.settle_default_changes() = 1, 'settled';
  v := pg_temp.default_notes();
  assert jsonb_array_length(v -> 0 -> 'reached') = 2 and v -> 0 -> 'publishers' = '[{"key": "dc", "name": "DC"}]', 'each publisher once: ' || (v -> 0)::text;
  assert public._change_publishers('[{"what":"issues","publisher":"zenith"}]') = '[{"key": "zenith", "name": "zenith"}]', 'no titles and no family: its key';
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- A note says only what is still true for the shop
-- ---------------------------------------------------------------------------------------------------------------------
-- The notes listed, as "id what what, id what": which changes each still has.
create function pg_temp.listed() returns text language sql as $$
  select coalesce(string_agg((n.note ->> 'id') || (select string_agg(' ' || (c.ch ->> 'what'), '' order by c.i)
                                                   from jsonb_array_elements(n.note -> 'reached') with ordinality c (ch, i)), ', ' order by n.i), '-')
  from jsonb_array_elements(pg_temp.default_notes()) with ordinality n (note, i) $$;
do $$
declare
  v_before text := pg_temp.notes();
begin
  -- Now: PRH first; DC issues and trades (10) and Titan issues (7) from PRH. 8 (DC trades to Lunar) and 3 (DC issues to no
  -- default) are undismissed but replaced by 10. Settled a moment apart, as changed_at is the same here.
  assert pg_temp.listed() = '10 issues trades, 7 issues, 6 order', 'only the newer of two changes to a setting, and three that remain: ' || pg_temp.listed();

  insert into public.shop_publisher_choices values ('dc', 'trades', 'lunar');
  assert pg_temp.listed() = '10 issues, 8 trades, 7 issues', 'one of two still true; the shop''s own choice is what 8 said: ' || pg_temp.listed();
  update public.shop_publisher_choices set distributor = null where publisher_key = 'dc';
  assert pg_temp.listed() = '10 issues, 7 issues, 6 order', 'DC trades by the shop''s list: no note about them: ' || pg_temp.listed();
  insert into public.shop_publisher_choices values ('dc', 'issues', 'lunar');
  assert pg_temp.listed() = '7 issues, 6 order', 'nothing left of 10: ' || pg_temp.listed();
  delete from public.shop_publisher_choices;
  assert pg_temp.listed() = '10 issues trades, 7 issues, 6 order', 'back to the defaults: it returns: ' || pg_temp.listed();

  -- The order
  insert into public.shop_distributors (distributor, rank) values ('lunar', 1), ('prh', 2);
  assert pg_temp.listed() = '10 issues trades, 7 issues', 'the shop has its own order: ' || pg_temp.listed();
  delete from public.shop_distributors;
  -- PRH off: nothing goes there, though it is still the default. The order is now Lunar alone, as the change's is without PRH.
  insert into public.shop_distributors (distributor, mode) values ('prh', 'ask_in_store');
  assert pg_temp.listed() = '6 order', 'no note says titles go to a distributor the shop doesn''t order from: ' || pg_temp.listed();
  insert into public.shop_distributors (distributor, mode) values ('lunar', 'ask_in_store');
  assert pg_temp.listed() = '-', 'every distributor off: no order to tell: ' || pg_temp.listed();
  delete from public.shop_distributors;

  -- A default taken away: ranked for issues, issues for trades.
  perform pg_temp.copy(11, '[{"what":"issues","publisher":"dc","from":"prh","to":null},{"what":"trades","publisher":"dc","from":"prh","to":null}]');
  update public.distributor_publisher_defaults set distributor = null where publisher_key = 'dc';
  assert public.settle_default_changes() = 1 and pg_temp.listed() = '11 issues trades, 7 issues, 6 order', 'no default: ' || pg_temp.listed();
  insert into public.shop_publisher_choices values ('dc', 'trades', null);
  assert pg_temp.listed() like '11 issues, %', 'trades by the list, not where the issues go: ' || pg_temp.listed();
  delete from public.shop_publisher_choices;

  -- The rule switched off: the defaults decide nothing here.
  update public.distributor_rule set enabled = false;
  assert pg_temp.listed() = '-', 'the rule off: no notes: ' || pg_temp.listed();
  update public.distributor_rule set enabled = true;
  assert pg_temp.listed() = '11 issues trades, 7 issues, 6 order', 'on again: ' || pg_temp.listed();
  assert pg_temp.notes() like v_before || ', 11 %', 'listing them writes nothing: ' || pg_temp.notes();
end $$;

rollback;
