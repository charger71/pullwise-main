-- Shops copy the master catalog's distributor listings (docs/superpowers/specs/2026-12-10-distributors-per-shop-design.md,
-- rollout step 1). catalog-sync reads the catalog's item_listings as one more stream and hands each page to
-- catalog_apply_listings, which follows the other catalog_apply_* functions: one bad row is counted in `failed` and
-- never stops the page. Nothing is ever deleted. last_seen_on is not copied (it is the catalog's own importers' record).

-- A listing the catalog sends can be passed over: its title is hidden on the catalog (so this shop has no such title), the row
-- failed, or its distributor isn't registered here yet. catalog-sync reads the whole stream again once a week, so those
-- come back then; unchanged listings write nothing.
-- Listing rows from the catalog: item_id (the catalog's title id, this shop's items.catalog_id), distributor, stock_code,
-- full_title, price_usd, initial_order_date, foc_date, on_sale_date, sales_status_code, withdrawn_on.
--   * A title this shop doesn't have: nothing to attach it to, counted as unchanged.
--   * The shop already has the listing (same distributor and code): its fields are updated when they differ. A code held
--     by a different title of this shop stays with that title.
--   * Otherwise the listing is added. A distributor this shop hasn't registered yet fails that row only.
-- The same page twice writes nothing the second time (item_listings_touch keeps updated_at when nothing changed).
create function public.catalog_apply_listings(p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  r       record;
  l       public.item_listings;
  v_item  bigint;
  v_ins   int := 0;
  v_upd   int := 0;
  v_same  int := 0;
  v_fail  int := 0;
  v_error text;
begin
  for r in
    select * from jsonb_to_recordset(p_rows) as x(
      item_id bigint, distributor text, stock_code text, full_title text, price_usd numeric, initial_order_date date,
      foc_date date, on_sale_date date, sales_status_code text, withdrawn_on date)
  loop
    begin
      select i.id into v_item from public.items i where i.catalog_id = r.item_id;
      if v_item is null then
        v_same := v_same + 1;
        continue;
      end if;
      select * into l from public.item_listings where distributor = r.distributor and stock_code = r.stock_code;
      if found then
        if l.item_id <> v_item then
          v_same := v_same + 1;
        else
          update public.item_listings set
            full_title = r.full_title, price_usd = r.price_usd, initial_order_date = r.initial_order_date, foc_date = r.foc_date,
            on_sale_date = r.on_sale_date, sales_status_code = r.sales_status_code, withdrawn_on = r.withdrawn_on
          where id = l.id
            and (full_title, price_usd, initial_order_date, foc_date, on_sale_date, sales_status_code, withdrawn_on)
                is distinct from (r.full_title, r.price_usd, r.initial_order_date, r.foc_date, r.on_sale_date, r.sales_status_code, r.withdrawn_on);
          if found then v_upd := v_upd + 1; else v_same := v_same + 1; end if;
        end if;
      else
        insert into public.item_listings (item_id, distributor, stock_code, full_title, price_usd, initial_order_date, foc_date,
                                          on_sale_date, sales_status_code, withdrawn_on)
        values (v_item, r.distributor, r.stock_code, r.full_title, r.price_usd, r.initial_order_date, r.foc_date,
                r.on_sale_date, r.sales_status_code, r.withdrawn_on);
        v_ins := v_ins + 1;
      end if;
    exception when others then
      v_fail := v_fail + 1;
      v_error := coalesce(v_error, format('listing %s %s: %s', r.distributor, r.stock_code, sqlerrm));
    end;
  end loop;
  return jsonb_build_object('inserted', v_ins, 'updated', v_upd, 'unchanged', v_same, 'failed', v_fail, 'error', v_error);
end;
$$;
revoke execute on function public.catalog_apply_listings(jsonb) from public, anon, authenticated;
grant execute on function public.catalog_apply_listings(jsonb) to service_role;

-- A restore clears the catalog sync position so the next sync reads the whole catalog again (20270409000000). Titles come
-- back from a backup with or without their listings (a backup from before listings existed has none), and the listings
-- stream's own position would otherwise say it is up to date: start it over too, and give every title the listing the
-- mirror trigger would have made (it stays out of a restore). tools/restore.mjs --replace loads with triggers off, so
-- deleting the old titles there does not delete their listings; those orphans go first, or a new title given an old id
-- would inherit another title's code. Fires only when cursor_at is set to null, never for the
-- hourly saves; safe inside a restore's transaction (app.restoring on), with no listings, or with list_cursors null.
create function public.catalog_sync_state_restart()
returns trigger
language plpgsql security definer set search_path = public
as $$
begin
  new.list_cursors := coalesce(new.list_cursors, '{}'::jsonb) - 'listings';
  delete from public.item_listings l where not exists (select 1 from public.items i where i.id = l.item_id);
  perform public.fill_item_listings();
  return new;
end;
$$;
revoke execute on function public.catalog_sync_state_restart() from public, anon, authenticated;
create trigger catalog_sync_state_restart before update of cursor_at on public.catalog_sync_state
  for each row when (new.cursor_at is null) execute function public.catalog_sync_state_restart();
