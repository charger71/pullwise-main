-- Shops copy the catalog's title facts (20270503000000_catalog_apply_facts.sql). Run with tools/test-db.sh.
-- One transaction, rolled back. A failed check raises an exception.
\set ON_ERROR_STOP on
set client_min_messages = warning;
begin;

do $$
declare
  r jsonb; row_a jsonb; i public.items;
begin
  -- A new title arrives with its facts.
  row_a := '{"id": 900, "title": "Saga", "issue_number": "1", "publisher": "Image", "distributor": "lunar", "sku": "F900",
             "upc": "900000000001", "page_count": 32, "media_rating": "Mature", "adult": true, "publisher_name": "Image Comics",
             "imprint_name": "Skybound", "primary_format_type": "CB", "series_type": "Ongoing", "series_frequency": "Monthly", "max_issue": 12}';
  r := public.catalog_apply(jsonb_build_array(row_a));
  assert (r->>'inserted')::int = 1 and (r->>'failed')::int = 0, 'inserted: ' || r::text;
  select * into i from public.items where catalog_id = 900;
  assert i.page_count = 32 and i.media_rating = 'Mature' and i.adult and i.publisher_name = 'Image Comics' and i.imprint_name = 'Skybound'
     and i.primary_format_type = 'CB' and i.series_type = 'Ongoing' and i.series_frequency = 'Monthly' and i.max_issue = 12, 'facts stored on insert';

  -- The same row again changes nothing.
  r := public.catalog_apply(jsonb_build_array(row_a));
  assert (r->>'unchanged')::int = 1 and (r->>'updated')::int = 0, 'same again: ' || r::text;

  -- A changed fact updates the title.
  r := public.catalog_apply(jsonb_build_array(jsonb_set(row_a, '{page_count}', '40')));
  assert (r->>'updated')::int = 1, 'changed: ' || r::text;
  assert (select page_count from public.items where catalog_id = 900) = 40, '40 stored';

  -- A catalog row without the facts (null or missing keys) never clears them.
  r := public.catalog_apply(jsonb_build_array('{"id": 900, "title": "Saga", "issue_number": "1", "publisher": "Image", "distributor": "lunar", "sku": "F900", "upc": "900000000001"}'::jsonb));
  assert (r->>'unchanged')::int = 1 and (r->>'updated')::int = 0, 'no facts: ' || r::text;
  r := public.catalog_apply(jsonb_build_array(row_a || '{"page_count": null, "media_rating": null, "adult": null}'::jsonb));
  assert (r->>'unchanged')::int = 1, 'null facts: ' || r::text;
  select * into i from public.items where catalog_id = 900;
  assert i.page_count = 40 and i.media_rating = 'Mature' and i.adult and i.max_issue = 12, 'facts kept';

  -- A shop's own title found by SKU gets the facts too.
  insert into public.items (title, issue_number, distributor, sku) values ('Paper Girls', '1', 'lunar', 'F901');
  r := public.catalog_apply(jsonb_build_array('{"id": 901, "title": "Paper Girls", "issue_number": "1", "distributor": "lunar", "sku": "F901", "page_count": 28}'::jsonb));
  assert (r->>'updated')::int = 1, 'own title: ' || r::text;
  assert (select page_count from public.items where catalog_id = 901) = 28, 'facts on a matched title';

  -- Canceling still works with the facts in the row.
  r := public.catalog_apply(jsonb_build_array(row_a || '{"status": "canceled"}'::jsonb));
  assert (r->>'updated')::int = 1, 'canceled: ' || r::text;
  assert (select status from public.items where catalog_id = 900) = 'canceled', 'title canceled';
  assert (select catalog_canceled from public.items where catalog_id = 900), 'catalog_canceled set';
  r := public.catalog_apply(jsonb_build_array(row_a || '{"status": "canceled"}'::jsonb));
  assert (r->>'unchanged')::int = 1, 'canceled again: ' || r::text;
  -- A new title that arrives canceled.
  r := public.catalog_apply(jsonb_build_array('{"id": 902, "title": "Gone", "distributor": "lunar", "sku": "F902", "status": "canceled", "page_count": 8}'::jsonb));
  assert (r->>'inserted')::int = 1 and (select status from public.items where catalog_id = 902) = 'canceled', 'arrives canceled: ' || r::text;
end $$;

rollback;
