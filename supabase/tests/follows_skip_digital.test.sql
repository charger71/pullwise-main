-- 20270520000000_follows_skip_digital.sql: a series follow never adds (or counts) a digital edition (primary_format_type
-- EL, DN, DG), and the one-time cleanup cancels the lines follows already added for one, leaving staff's own lines alone.
-- Run with tools/test-db.sh. One transaction, rolled back. A failed check raises an exception.
\set ON_ERROR_STOP on
set client_min_messages = warning;
begin;

insert into auth.users (id, email)
select ('00000000-0000-0000-0000-0000000000' || u)::uuid, u || '@example.com' from unnest(array['a1', 'a2', 'a3']) u;
update public.trust_settings set verification_enabled = false;
grant select on public.items, public.item_creators, public.categories, public.series_catalog to anon, authenticated;

do $$ begin
  assert public.is_digital_format('EL') and public.is_digital_format('DN') and public.is_digital_format('DG'), 'digital formats';
  assert not public.is_digital_format('CB') and not public.is_digital_format('TR') and not public.is_digital_format(null), 'paper and unknown are not digital';
end $$;

-- Issue 5 has a paper cover and an e-book (no variant, so it would be picked as the main cover); issue 6 is paper only.
insert into public.items (title, issue_number, variant, status, publisher, foc_date, order_state, primary_format_type)
select v.title, v.issue, v.variant, 'pre_order', 'Pub', public.reservations_close_through() + 14, 'order', v.fmt
from (values
  ('RANGERS', '5', null,       'EL'),
  ('RANGERS', '5', 'A MAIN',   'CB'),
  ('RANGERS', '6', null,       'CB'),
  ('RANGERS', '7', null,       'EL')   -- e-book only: nothing to follow
) v(title, issue, variant, fmt);

insert into public.customers (user_id, first_name, last_name, email, phone) values
  ('00000000-0000-0000-0000-0000000000a2', 'Ann', 'Reader', 'a2@example.com', '(555) 300-1001'),
  ('00000000-0000-0000-0000-0000000000a3', 'Bo',  'Reader', 'a3@example.com', '(555) 300-1002');
update public.customer_standing set account_state = 'proven', unapproved_reason = null;

create function pg_temp.list(p_name text) returns text[] language sql as $$
  select coalesce(array_agg(i.title || ' ' || i.issue_number || coalesce(' ' || i.variant, '') || ' ' || r.status order by i.issue_number, i.variant nulls first), '{}')
  from public.reservations r
  join public.reservation_orders o on o.id = r.order_id
  join public.items i on i.id = r.item_id
  join public.customers c on c.id = o.customer_id
  where c.first_name = p_name
$$;

-- The preview and the follow skip the e-books.
do $$
declare p jsonb;
begin
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a2', true);
  p := public.series_follow_preview('rangers');
  assert (p->>'issues')::int = 2 and p->'next'->>'issue_number' = '5' and p->'next'->>'variant' = 'A MAIN',
    format('#5 is its paper cover, and #7 (e-book only) is not counted: %s', p);
  perform public.follow_series('rangers');
  assert not exists (
    select 1 from public.reservations r join public.items i on i.id = r.item_id where i.primary_format_type = 'EL'),
    'no e-book on any list';
  assert pg_temp.list('Ann') = array['RANGERS 5 A MAIN open', 'RANGERS 6 open'], format('paper issues only: %s', pg_temp.list('Ann'));
end $$;

-- The cleanup: a follow's open and arrived lines for an e-book are cancelled and remembered; a hand-added one is kept.
do $$
declare
  ann bigint := (select o.id from public.reservation_orders o join public.customers c on c.id = o.customer_id where c.first_name = 'Ann' limit 1);
  bo  bigint;
  ebook bigint := (select id from public.items where title = 'RANGERS' and issue_number = '5' and primary_format_type = 'EL');
  line_series bigint; line_arrived bigint; line_manual bigint;
begin
  bo := (select id from public.customers where first_name = 'Bo');
  insert into public.reservation_orders (customer_id, kind, name, email) values (bo, 'pull_list', 'Bo Reader', 'a3@example.com') returning id into bo;
  insert into public.reservations (order_id, item_id, quantity, source, status) values (bo, ebook, 1, 'series', 'open') returning id into line_series;
  insert into public.reservations (order_id, item_id, quantity, source, status)
    select bo, id, 1, 'series', 'arrived' from public.items where title = 'RANGERS' and issue_number = '7' returning id into line_arrived;
  insert into public.reservations (order_id, item_id, quantity, source, status)
    select ann, id, 1, 'manual', 'open' from public.items where title = 'RANGERS' and issue_number = '7' returning id into line_manual;

  with gone as (
    update public.reservations r set status = 'cancelled'
    from public.items i, public.reservation_orders o
    where i.id = r.item_id and o.id = r.order_id
      and public.is_digital_format(i.primary_format_type) and r.source in ('series', 'artist') and r.status in ('open', 'arrived')
    returning o.customer_id, r.item_id
  )
  insert into public.pull_list_exclusions (customer_id, item_id) select customer_id, item_id from gone on conflict do nothing;

  assert (select status from public.reservations where id = line_series) = 'cancelled', 'open follow line cancelled';
  assert (select status from public.reservations where id = line_arrived) = 'cancelled', 'arrived follow line cancelled';
  assert (select status from public.reservations where id = line_manual) = 'open', 'the staff-added line stays';
  assert exists (select 1 from public.pull_list_exclusions x join public.customers c on c.id = x.customer_id where c.first_name = 'Bo' and x.item_id = ebook), 'and it is remembered';
end $$;

-- 20270521000000_hide_digital_editions.sql: the e-books already imported are hidden, paper titles are not.
update public.items set hidden = false where title = 'RANGERS';
update public.items set hidden = true where public.is_digital_format(primary_format_type) and not hidden;
do $$ begin
  assert (select count(*) from public.items where title = 'RANGERS' and hidden) = 2, 'both e-books hidden';
  assert not exists (select 1 from public.items where title = 'RANGERS' and primary_format_type = 'CB' and hidden), 'paper stays';
end $$;

-- Unlabelled titles in PRH's 9798217386 ISBN block are labelled EL too (and hidden); other ISBNs are left alone.
insert into public.items (title, issue_number, status, publisher, isbn, order_state) values
  ('BLOCKED', '1', 'available', 'Pub', '9798217386109', 'order'),
  ('BLOCKED', '2', 'available', 'Pub', '9780593135204', 'order');
update public.items set primary_format_type = 'EL' where primary_format_type is null and isbn like '9798217386%';
update public.items set hidden = true where public.is_digital_format(primary_format_type) and not hidden;
do $$ begin
  assert (select primary_format_type from public.items where title = 'BLOCKED' and issue_number = '1') = 'EL', 'block labelled';
  assert (select hidden from public.items where title = 'BLOCKED' and issue_number = '1'), 'and hidden';
  assert (select primary_format_type is null and not hidden from public.items where title = 'BLOCKED' and issue_number = '2'), 'other ISBNs untouched';
end $$;

rollback;
select 'follows_skip_digital: ok' as result;
