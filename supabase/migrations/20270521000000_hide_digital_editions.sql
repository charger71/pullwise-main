-- Digital editions (e-books and downloads, format EL, DN, DG) are left out of the catalog: the imports skip them now
-- (js/import/distributors.js), and this hides the ones already imported, so the storefront, search and follows no longer
-- show them. Hidden, not deleted: lines already on a list (cancelled, or kept by staff) still name their title.
update public.items
set hidden = true
where public.is_digital_format(primary_format_type) and not hidden;
