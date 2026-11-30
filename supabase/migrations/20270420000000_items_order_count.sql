-- Titles → Sort → "Most orders": the Titles list can sort by how many orders a title has.
--
-- order_count(items) is a PostgREST computed field, so the admin can ask for .order('order_count') and the sort runs
-- across every page, not only the 50 rows on screen. It counts what the list shows under each title: the orders
-- (reservation_orders) with a line for the title that still counts (open, ordered, reordered, arrived, picked up).
-- Security invoker: reservations are staff-only under RLS, so anyone else just gets 0.

create or replace function public.order_count(public.items)
returns integer
language sql stable
set search_path = public
as $$
  select count(distinct r.order_id)::integer
  from public.reservations r
  where r.item_id = $1.id
    and r.status in ('open', 'ordered', 'reordered', 'arrived', 'picked_up');
$$;

grant execute on function public.order_count(public.items) to anon, authenticated;
