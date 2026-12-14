-- A backup made before a column existed restores: the columns a staged chunk has are the ones written.
--
-- restore_apply_all inserted every column of the table by name from jsonb_populate_recordset, so a column the backup
-- doesn't have arrived as null, and a NOT NULL column that has a default (items.order_state, distributors.updated_at,
-- and any column added from now on) refused the whole restore. Now the column list is the table's columns that appear as
-- keys in the chunk's first row (tools/restore.mjs sends every row of a table with the same keys), so the others take their
-- default. A column the backup has is written as it is, an explicit null included. An empty chunk writes nothing.
--
-- restore_apply (one table) is not called from admin/ or tools/ any more, so it is left as it is.

-- restore_apply_all as in 20270409000000, except that each chunk writes only the columns its rows have.
create or replace function public.restore_apply_all(p_tables text[], p_replace boolean default false)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  v_tables   text[];
  v_order    text[];
  t          text;
  v_oid      oid;
  v_cols     text;
  v_chunk_cols text;
  v_override text;
  v_has_pk   boolean;
  v_ok       text;
  v_inserted bigint;
  v_orphans  bigint;
  v_n        bigint;
  v_now      bigint;
  v_out      jsonb := '[]';
  r          record;
  s          text;
  e_state text; e_msg text; e_detail text; e_hint text;
  v_auth     jsonb;
begin
  if not public.is_owner() then raise exception 'Only an owner can restore data.' using errcode = '42501'; end if;
  v_tables := array(select distinct x from unnest(p_tables) x where x is not null);
  if cardinality(v_tables) = 0 then raise exception 'Pick at least one table.' using errcode = 'P0001'; end if;
  foreach t in array v_tables loop
    if not public._restorable(t) then raise exception '%: that table can''t be restored here.', t using errcode = 'P0001'; end if;
    if not exists (select 1 from public.restore_stage where table_name = t) then
      raise exception 'Nothing was uploaded for %.', t using errcode = 'P0001';
    end if;
  end loop;
  -- Takes its turn with the distributor rule (20270505000000_order_choices.sql) before any table, or the two could deadlock.
  perform 1 from public.distributor_rule where id = 1 for update;
  -- Triggers that email or notify people skip rows a restore puts back (event_signup_email_trigger).
  perform set_config('app.restoring', 'on', true);
  -- Customers' sign-ins (auth_users) load first, so the customers that point at them find them. Accounts that already
  -- exist are never touched or replaced, even in Replace mode.
  if 'auth_users' = any (v_tables) then
    v_auth := public._restore_auth_users();
    v_tables := array_remove(v_tables, 'auth_users');
    v_out := jsonb_build_array(v_auth);
  end if;
  v_order := public._fk_order(v_tables);

  if p_replace then
    for i in reverse cardinality(v_order) .. 1 loop
      t := v_order[i];
      begin
        execute format('delete from public.%I where true', t); -- "where true": see above
      exception when others then
        get stacked diagnostics e_state = returned_sqlstate, e_msg = message_text, e_detail = pg_exception_detail, e_hint = pg_exception_hint;
        raise exception '%: %', t, e_msg using errcode = e_state, detail = e_detail, hint = e_hint;
      end;
    end loop;
  end if;

  foreach t in array v_order loop
    begin
      v_oid := format('public.%I', t)::regclass;
      -- Columns a restore can write to (generated columns are recomputed).
      select string_agg(quote_ident(a.attname), ', ' order by a.attnum),
             case when bool_or(a.attidentity = 'a') then ' overriding system value' else '' end
        into v_cols, v_override
      from pg_attribute a where a.attrelid = v_oid and a.attnum > 0 and not a.attisdropped and a.attgenerated = '';
      select exists (select 1 from pg_index where indrelid = v_oid and indisprimary) into v_has_pk;
      -- Rows whose parent (in a table being restored, loaded just before) exists, or that have no parent.
      select coalesce(string_agg(format('(%s or exists (select 1 from %s p where %s))',
                                        (select string_agg(format('x.%I is null', a.attname), ' or ')
                                         from unnest(k.conkey) ck(attnum) join pg_attribute a on a.attrelid = k.conrelid and a.attnum = ck.attnum),
                                        k.confrelid::regclass,
                                        (select string_agg(format('p.%I = x.%I', pa.attname, ca.attname), ' and ')
                                         from unnest(k.conkey, k.confkey) u(c, p)
                                         join pg_attribute ca on ca.attrelid = k.conrelid and ca.attnum = u.c
                                         join pg_attribute pa on pa.attrelid = k.confrelid and pa.attnum = u.p)), ' and '), 'true')
        into v_ok
      from pg_constraint k
      where k.contype = 'f' and k.conrelid = v_oid and k.confrelid <> v_oid
        and k.confrelid in (select format('public.%I', x)::regclass from unnest(v_tables) x);

      v_inserted := 0;
      v_orphans := 0;
      for r in select rows from public.restore_stage where table_name = t order by chunk loop
        -- Only the columns this backup has; the rest take their defaults.
        select string_agg(quote_ident(a.attname), ', ' order by a.attnum) into v_chunk_cols
        from pg_attribute a
        where a.attrelid = v_oid and a.attnum > 0 and not a.attisdropped and a.attgenerated = ''
          and jsonb_typeof(r.rows -> 0) = 'object' and (r.rows -> 0) ? a.attname;
        continue when v_chunk_cols is null; -- an empty chunk
        execute format('select count(*) from jsonb_populate_recordset(null::public.%I, $1) x where not (%s)', t, v_ok) using r.rows into v_n;
        v_orphans := v_orphans + v_n;
        execute format('insert into public.%I (%s)%s select %s from jsonb_populate_recordset(null::public.%I, $1) x where %s%s',
                       t, v_chunk_cols, v_override, v_chunk_cols, t, v_ok, case when p_replace or not v_has_pk then '' else ' on conflict do nothing' end)
          using r.rows;
        get diagnostics v_n = row_count;
        v_inserted := v_inserted + v_n;
      end loop;

      -- Move identity / serial counters past the restored ids.
      for s in select format('select setval(%L, greatest((select coalesce(max(%I), 0) from public.%I), 1))', pg_get_serial_sequence(format('public.%I', t), a.attname), a.attname, t)
               from pg_attribute a where a.attrelid = v_oid and a.attnum > 0 and not a.attisdropped
                 and pg_get_serial_sequence(format('public.%I', t), a.attname) is not null loop
        execute s;
      end loop;

      delete from public.restore_stage where table_name = t;
      execute format('select count(*) from public.%I', t) into v_now;
      v_out := v_out || jsonb_build_array(jsonb_build_object('table', t, 'inserted', v_inserted, 'rows_now', v_now, 'orphans_skipped', v_orphans));
    exception when others then
      -- Say which table failed; re-raising undoes the whole call.
      get stacked diagnostics e_state = returned_sqlstate, e_msg = message_text, e_detail = pg_exception_detail, e_hint = pg_exception_hint;
      raise exception '%: %', t, e_msg using errcode = e_state, detail = e_detail, hint = e_hint;
    end;
  end loop;
  -- Titles came back: the next catalog sync reads the whole catalog and links them (see the top of this file).
  if 'items' = any (v_tables) then
    update public.catalog_sync_state set cursor_at = null, cursor_id = null where id = 1;
  end if;
  return jsonb_build_object('tables', v_out);
end;
$$;
revoke execute on function public.restore_apply_all(text[], boolean) from public, anon;
grant execute on function public.restore_apply_all(text[], boolean) to authenticated;
