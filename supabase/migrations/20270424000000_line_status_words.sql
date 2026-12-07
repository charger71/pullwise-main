-- The history log's wording, as in js/labels.js: a title the publisher canceled is Canceled, one taken off a customer's
-- list is Removed. As in 20270423000000_canceled_titles.sql. Entries already logged keep their words.
create or replace function public._line_status_label(s public.reservation_status)
returns text
language sql immutable set search_path = public
as $$
  select case s
    when 'open' then 'Open' when 'ordered' then 'Ordered' when 'reordered' then 'Reordered' when 'arrived' then 'Ready'
    when 'picked_up' then 'Picked up' when 'released' then 'Released to shelf' when 'not_ordered' then 'Not ordered'
    when 'title_canceled' then 'Canceled' when 'cancelled' then 'Removed' else s::text end;
$$;
