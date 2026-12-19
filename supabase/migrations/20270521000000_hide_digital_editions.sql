-- Digital editions (e-books and downloads, format EL, DN, DG) are left out of the catalog: the imports skip them now
-- (js/import/distributors.js), and this hides the ones already imported, so the storefront, search and follows no longer
-- show them. Hidden, not deleted: lines already on a list (cancelled, or kept by staff) still name their title.

-- Some e-books were imported before the format was stored. Every other title in PRH's 9798217386 ISBN block is an
-- EL e-book, so these are labelled the same.
update public.items
set primary_format_type = 'EL'
where primary_format_type is null and isbn like '9798217386%';

update public.items
set hidden = true
where public.is_digital_format(primary_format_type) and not hidden;

-- Lines follows added for the newly labelled ones (as 20270520000000_follows_skip_digital.sql did for the rest).
with gone as (
  update public.reservations r
  set status = 'cancelled'
  from public.items i, public.reservation_orders o
  where i.id = r.item_id and o.id = r.order_id
    and public.is_digital_format(i.primary_format_type)
    and r.source in ('series', 'artist')
    and r.status in ('open', 'arrived')
  returning o.customer_id, r.item_id
)
insert into public.pull_list_exclusions (customer_id, item_id)
select customer_id, item_id from gone
on conflict do nothing;
