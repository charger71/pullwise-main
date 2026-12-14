-- Distributor rule, step 2a, task 1 (docs/superpowers/plans/2026-12-13-distributor-rule-step-2a.md): the catalog's defaults,
-- a shop's own choices and the per-shop switch. Nothing reads them yet; the rule that uses them comes next, and with the
-- switch off nothing a shop orders, shows or exports changes.
--
-- The catalog holds the defaults (a rank per distributor, a distributor per publisher and format) and shops copy them with
-- updated_at like listings, so a write that changes nothing must not move it. A shop's own choices are separate tables the
-- catalog never has rows in.
--
-- The same migration runs in every shop and in the catalog. In the catalog no title has a catalog_id, so the backfill below
-- touches no titles there.
--
-- Distributor names stop being fixed in checks: items.distributor becomes a foreign key to distributors, and the ordering
-- checks accept any registered key (plus none and all).

-- Titles first, as a save takes them: this file locks distributors too, and the other order could deadlock with a save.
do $$ begin lock table public.items in access exclusive mode; end $$;

alter table public.distributors
  add column default_rank int,
  add column updated_at timestamptz not null default now();
comment on table public.distributors is 'The distributors a title can be listed with, and the catalog''s default order of preference. Titles and shops'' choices refer to them by key.';
comment on column public.distributors.default_rank is 'The catalog''s default order of preference when a shop uses more than one distributor: 1 is tried first. Null means never chosen by default (Other).';
comment on column public.distributors.updated_at is 'Moves only when another column changes. Shops copy distributors by it.';
update public.distributors set default_rank = case key when 'prh' then 1 when 'lunar' then 2 end where key in ('prh', 'lunar');
-- none and all mean something to _order_check, so no distributor may take them as its key.
alter table public.distributors add constraint distributors_key_reserved check (key not in ('none', 'all'));
create index distributors_updated_idx on public.distributors (updated_at, key);

create table public.distributor_publisher_defaults (
  id bigint generated always as identity primary key,
  publisher_key text not null,
  format text not null check (format in ('issues', 'trades')),
  distributor text null references public.distributors (key),
  updated_at timestamptz not null default now(),
  unique (publisher_key, format)
);
comment on table public.distributor_publisher_defaults is 'The catalog''s default distributor for a publisher''s issues or trades. Copied to shops by updated_at.';
comment on column public.distributor_publisher_defaults.publisher_key is 'From publisher_group / publisher_family, e.g. dc for "DC Black Label".';
comment on column public.distributor_publisher_defaults.format is 'issues (comics, and any other category) or trades (trades and omnibuses).';
comment on column public.distributor_publisher_defaults.updated_at is 'Moves only when another column changes. Shops copy defaults by it.';
comment on column public.distributor_publisher_defaults.distributor is 'Null means no default. A removed default keeps its row so shops copy the removal.';
insert into public.distributor_publisher_defaults (publisher_key, format, distributor)
values ('dc', 'issues', 'lunar'), ('dc', 'trades', 'lunar'), ('titan', 'issues', 'lunar'), ('titan', 'trades', 'lunar');

-- updated_at moves only when something else changed.
create function public.distributor_defaults_touch()
returns trigger
language plpgsql set search_path = public
as $$
begin
  if (to_jsonb(new) - 'updated_at') is distinct from (to_jsonb(old) - 'updated_at') then
    new.updated_at := now();
  else
    new.updated_at := old.updated_at;
  end if;
  return new;
end;
$$;
revoke execute on function public.distributor_defaults_touch() from public, anon, authenticated;
create trigger distributors_touch before update on public.distributors
  for each row execute function public.distributor_defaults_touch();
create trigger distributor_publisher_defaults_touch before update on public.distributor_publisher_defaults
  for each row execute function public.distributor_defaults_touch();

create table public.shop_distributors (
  distributor text primary key references public.distributors (key),
  mode text null check (mode in ('order', 'ask_in_store', 'hide')),
  rank int null
);
comment on table public.shop_distributors is 'This shop''s own setting for a distributor. Null mode or rank means use the catalog''s default.';
comment on column public.shop_distributors.distributor is 'The distributors key this setting is for.';
comment on column public.shop_distributors.mode is 'order: we order from them; ask_in_store: show titles with an Ask in store note; hide: do not show.';
comment on column public.shop_distributors.rank is 'This shop''s order of preference; 1 is tried first.';

create table public.shop_publisher_choices (
  publisher_key text,
  format text check (format in ('issues', 'trades')),
  distributor text null references public.distributors (key),
  primary key (publisher_key, format)
);
comment on table public.shop_publisher_choices is 'This shop''s own choice of distributor for a publisher''s issues or trades.';
comment on column public.shop_publisher_choices.publisher_key is 'From publisher_group / publisher_family, as in distributor_publisher_defaults.';
comment on column public.shop_publisher_choices.format is 'issues or trades.';
comment on column public.shop_publisher_choices.distributor is 'Null means no choice: follow the ranked order, whatever the catalog''s default says.';

create table public.distributor_rule (
  id smallint primary key default 1 check (id = 1),
  enabled boolean not null default false,
  changed_at timestamptz
);
comment on table public.distributor_rule is 'One row: whether this shop orders by the distributor rule. Off, titles keep the distributor and code they have today. Never on in the catalog.';
comment on column public.distributor_rule.enabled is 'Per-shop switch, off until Pullwise turns it on.';
comment on column public.distributor_rule.changed_at is 'When the switch last changed.';
insert into public.distributor_rule (id) values (1);

alter table public.items
  add column home_distributor text,
  add column home_sku text,
  add column catalog_category text,
  add column order_state text not null default 'order' check (order_state in ('order', 'ask', 'hide'));
comment on column public.items.home_distributor is 'The distributor the title has when the rule is off: what the catalog (or the shop) gave it. Restored when the switch goes off.';
comment on column public.items.home_sku is 'The code the title has when the rule is off.';
comment on column public.items.catalog_category is 'The catalog''s category slug for the title, so a shop''s own recategorizing does not change its format.';
comment on column public.items.order_state is 'order: orderable; ask: shown with Ask in store; hide: left out. Always order while the rule is off.';

-- Titles that came from the catalog remember what they have today. In the catalog no title has a catalog_id, so nothing
-- is touched there. The update would bump every title's updated_at and the hourly copy would send them all on, so the
-- touch trigger waits.
alter table public.items disable trigger items_touch;
update public.items i
set home_distributor = i.distributor, home_sku = i.sku,
    catalog_category = (select c.slug from public.categories c where c.id = i.category_id)
where i.catalog_id is not null;
alter table public.items enable trigger items_touch;

-- Distributors are the registry's keys, not a fixed list.
alter table public.items drop constraint items_distributor_check;
alter table public.items add constraint items_distributor_fkey foreign key (distributor) references public.distributors (key);
alter table public.order_submissions drop constraint order_submissions_distributor_check;

create or replace function public._order_check(p_distributor text, p_location bigint, p_any_distributor boolean default true)
returns void
language plpgsql stable security definer set search_path = public
as $$
begin
  if not public.is_staff() then
    raise exception 'Staff only.' using errcode = '42501';
  end if;
  if p_distributor is null
     or (p_distributor not in ('none', 'all') and not exists (select 1 from public.distributors d where d.key = p_distributor))
     or (not p_any_distributor and p_distributor = 'all') then
    raise exception 'Pick a distributor.' using errcode = 'P0001';
  end if;
  if p_location is not null and not exists (select 1 from public.locations where id = p_location) then
    raise exception 'That location no longer exists.' using errcode = 'P0001';
  end if;
end;
$$;
revoke execute on function public._order_check(text, bigint, boolean) from public, anon, authenticated;

-- Everyone reads the catalog's defaults (a shop reads the catalog's with its public key); staff read the shop's own
-- choices and the switch. No write policies yet: the screens come later.
alter table public.distributor_publisher_defaults enable row level security;
create policy "everyone reads distributor defaults" on public.distributor_publisher_defaults for select using (true);
alter table public.shop_distributors enable row level security;
create policy "staff read shop distributors" on public.shop_distributors for select to authenticated using ((select public.is_staff()));
alter table public.shop_publisher_choices enable row level security;
create policy "staff read shop publisher choices" on public.shop_publisher_choices for select to authenticated using ((select public.is_staff()));
alter table public.distributor_rule enable row level security;
create policy "staff read distributor rule" on public.distributor_rule for select to authenticated using ((select public.is_staff()));
grant select on public.distributor_publisher_defaults, public.shop_distributors, public.shop_publisher_choices, public.distributor_rule
  to anon, authenticated;
