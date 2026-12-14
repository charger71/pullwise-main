-- Distributor rule, step 2b: a title whose order_state is 'hide' leaves the public reads. The shop chose not to show it
-- (step 2a writes order_state; every title is 'order' until a shop turns the rule on).
--
--  * "public read items" leaves hide titles out. Staff still read everything.
--  * "own list items read" lets a customer open a hidden or 'hide' title that is on their own list, so the list still opens.
--    item_creators and item_listings follow items, so they follow both policies.
--  * The lists that read items with the maker's rights, or that would otherwise run _my_item() for every hidden title,
--    leave hide titles out as well, so none of them shows up for a signed-in customer or staff member only.
--
-- search_series is left as it is: a later step changes it.

alter policy "public read items" on public.items
  using (((not hidden and order_state <> 'hide') or (select public.is_staff())));

alter policy "own list items read" on public.items
  using ((hidden or order_state = 'hide') and public._my_item(id));

create or replace function public.catalog_publishers(p_statuses item_status[])
 RETURNS TABLE(publisher text)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $$
  select distinct i.publisher from public.items i
  where not i.hidden and i.order_state <> 'hide' and i.status = any (p_statuses) and i.publisher is not null
  order by 1;
$$;

create or replace function public.catalog_foc_dates(p_statuses item_status[], p_from date)
 RETURNS TABLE(foc_date date)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $$
  select distinct i.foc_date from public.items i
  where not i.hidden and i.order_state <> 'hide' and i.status = any (p_statuses) and i.foc_date >= p_from
  order by 1;
$$;

create or replace function public.top_reserved_items(p_limit integer DEFAULT 10)
 RETURNS TABLE(item_id bigint)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $$
  select r.item_id
  from public.reservations r
  join public.items i on i.id = r.item_id and not i.hidden and i.order_state <> 'hide'
  where r.status in ('open', 'ordered', 'reordered', 'arrived')
  group by r.item_id, i.title, i.issue_number
  having sum(r.quantity) > 0
  order by sum(r.quantity) desc, i.title, i.issue_number nulls first, r.item_id
  limit least(greatest(coalesce(p_limit, 10), 1), 10);
$$;

create or replace function public.rank_by_pulls(p_ids bigint[])
 RETURNS TABLE(item_id bigint)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $$
  select x.id
  from unnest(p_ids[1:60]) with ordinality as x(id, pos)
  join public.items i on i.id = x.id and not i.hidden and i.order_state <> 'hide'
  left join public.reservations r
    on r.item_id = x.id and r.status in ('open', 'ordered', 'reordered', 'arrived', 'picked_up')
  group by x.id, x.pos
  order by coalesce(sum(r.quantity), 0) desc, x.pos
  limit 10;
$$;

create or replace function public.item_cover_artists(p_item bigint)
 RETURNS TABLE(name text, covers bigint)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $$
  with it as (
    select string_to_array(trim(i.variant_words), ' ') as w, string_to_array(coalesce(public.person_key(i.title), ''), ' ') as tw
    from public.items i where i.id = p_item and not i.hidden and i.order_state <> 'hide'
  ),
  pairs as (
    select distinct it.w[n] || ' ' || it.w[n + 1] as key, it.w[n] as a, it.w[n + 1] as b
    from it, generate_subscripts(it.w, 1) n
    where it.w[n] ~ '^[a-z]{2,}$' and it.w[n + 1] ~ '^[a-z]{2,}$'
      and it.w[n] <> all (public._cover_code_words()) and it.w[n + 1] <> all (public._cover_code_words())
      and it.w[n] <> all (it.tw) and it.w[n + 1] <> all (it.tw)
  ),
  counted as (
    select p.*, (select count(*) from public.items i where not i.hidden and i.order_state <> 'hide' and i.variant_words like '% ' || p.key || ' %') as hits
    from pairs p
  )
  select initcap(c.key), c.hits
  from counted c
  where not exists (select 1 from counted o where o.key <> c.key and (o.a in (c.a, c.b) or o.b in (c.a, c.b)) and o.hits > c.hits)
    and not exists (select 1 from public.item_creators ic where ic.item_id = p_item and ' ' || ic.key || ' ' like '% ' || c.key || ' %')
  order by c.hits desc, c.key
  limit 2;
$$;

create or replace function public.search_artists(p_q text)
 RETURNS TABLE(name text, covers bigint, issues bigint)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $$
with q as (select public._search_tokens(p_q) as toks, public.person_key(p_q) as key),
  -- Credited people: every word of the search somewhere in the name, in any order, accents and punctuation ignored.
  -- Artist-list names matching every word: the key or the name staff gave it (search_text holds both). A credited
  -- key with no list row (an artist deleted while credits remained) is matched on the key alone.
  pats as (select array(select '%' || t || '%' from unnest(q.toks) t) as p from q),
  matched as (
    select cc.key from q, pats, public.creator_catalog cc
    where length(replace(coalesce(q.key, ''), ' ', '')) >= 2 and not cc.blocked and cc.search_text like all (pats.p)
    union
    select distinct ic.key from q, pats, public.item_creators ic
    where length(replace(coalesce(q.key, ''), ' ', '')) >= 2 and ic.key like all (pats.p)
      and not exists (select 1 from public.creator_catalog c2 where c2.key = ic.key)
  ),
  -- Credited people: every word of the search somewhere in the name, in any order, accents and punctuation ignored.
  credited as (
    select ic.key, coalesce(max(cc.name), (array_agg(ic.name order by length(ic.name) desc))[1]) as name, count(*) as issues
    from matched m
    join public.item_creators ic on ic.key = m.key
    join public.items i on i.id = ic.item_id and not i.hidden and i.order_state <> 'hide'
    left join public.creator_catalog cc on cc.key = ic.key
    group by ic.key
    order by count(*) desc
    limit 40
  ),
  -- Words in cover text that are cover codes, not names.
  stop as (select array['cvr', 'cover', 'covers', 'var', 'variant', 'card', 'stock', 'cardstock', 'cs', 'foil',
        'virgin', 'incv', 'inc', 'ratio', 'blank', 'sketch', 'homage', 'connecting', 'design', 'team', 'the', 'of', 'and',
        'by', 'edition', 'ed', 'exc', 'excl', 'exclusive', 'ltd', 'limited', 'puzzle', 'trading', 'wraparound', 'wrap',
        'glow', 'metal', 'hc', 'tp', 'mr', 'new', 'open', 'order', 'second', 'third', 'printing', 'ptg', 'print', 'black',
        'white', 'color', 'spot', 'acetate', 'lenticular', 'textured', 'negative', 'gold', 'silver', 'red', 'blue', 'green',
        'movie', 'game', 'anime', 'manga', 'retro', 'classic', 'facsimile', 'reprint', 'fried', 'pie', 'midtown'] as words),
  -- A full name as typed, or with its words reversed ("momoko peach" -> "peach momoko").
  typed_names as (
    select k from q, stop,
         lateral (values (q.key),
                         (array_to_string(array(select w from unnest(string_to_array(q.key, ' ')) with ordinality u(w, o) order by o desc), ' '))) v(k)
    where q.key like '% %' and not (string_to_array(q.key, ' ') && stop.words)
  ),
  -- For one word ("momoko"), the two-word names it forms with the word before or after it in cover text. Only the
  -- side where its most common pairing is found is kept ("PEACH" is always before "MOMOKO", while descriptors after
  -- it vary), ties to the word before; and a pairing whose partner word belongs to a more common name is dropped.
  pairs as (
    select s.side, case when s.side = -1 then a.w[n - 1] || ' ' || a.w[n] else a.w[n] || ' ' || a.w[n + 1] end as key,
           count(distinct i.id) as hits
    from q, stop, public.items i,
         lateral (select string_to_array(trim(i.variant_words), ' ') as w) a,
         lateral generate_subscripts(a.w, 1) n,
         (values (-1), (1)) s(side)
    where q.key ~ '^[a-z]{3,}$'
      and q.key <> all (stop.words)
      and not i.hidden and i.order_state <> 'hide'
      and i.variant_words like '% ' || q.key || ' %'
      and a.w[n] = q.key
      and a.w[n + s.side] ~ '^[a-z]{2,}$'
      and a.w[n + s.side] <> all (stop.words)
    group by 1, 2
  ),
  name_side as (select side from pairs order by hits desc, side limit 1),
  kept as (select p.side, p.key, p.hits, split_part(p.key, ' ', case when p.side = -1 then 1 else 2 end) as partner
           from pairs p join name_side ns on ns.side = p.side),
  partner_pairs as (
    select k.key, count(distinct i.id) as hits
    from kept k, q, stop, public.items i,
         lateral (select string_to_array(trim(i.variant_words), ' ') as w) a,
         lateral generate_subscripts(a.w, 1) n,
         (values (-1), (1)) s(side)
    where not i.hidden and i.order_state <> 'hide'
      and i.variant_words like '% ' || k.partner || ' %'
      and a.w[n] = k.partner
      and a.w[n + s.side] ~ '^[a-z]{2,}$'
      and a.w[n + s.side] <> all (stop.words)
      and a.w[n + s.side] <> q.key
    group by k.key, s.side, a.w[n + s.side]
  ),
  -- Names staff added to the artist list by hand: trusted, so cover text is searched for them directly.
  listed as (
    select cc.key from q, public.creator_catalog cc
    where cc.source = 'staff' and not cc.blocked and cc.key like '% %'
      and not exists (select 1 from unnest(q.toks) t where cc.key not like '%' || t || '%')
  ),
  candidates as (
    select k as key, false as trusted from typed_names
    union
    select k.key, false from kept k
    where not exists (select 1 from partner_pairs pp where pp.key = k.key and pp.hits > k.hits)
    union
    select key, true from listed
  ),
  typed as (
    select c.key, initcap(c.key) as name, 0::bigint as issues
    from candidates c
    -- not already listed as (part of) a credited name: "garcia lopez" is José Luis García-López
    where not exists (select 1 from credited cr where ' ' || cr.key || ' ' like '% ' || c.key || ' %')
      and exists (select 1 from public.items i where not i.hidden and i.order_state <> 'hide' and i.variant_words like '% ' || c.key || ' %')
      -- never a name staff blocked on the artist list
      and not exists (select 1 from public.creator_catalog b where b.blocked and ' ' || b.key || ' ' like '% ' || c.key || ' %')
      -- a guess isn't a series named in the cover text ("CVR A NATHAN GOODEN ABSOLUTE BATMAN 1 HOMAGE")
      and (c.trusted
           or (not exists (select 1 from public.items i where ((not i.hidden and i.order_state <> 'hide') or (select public.is_staff())) and ' ' || i.series_key || ' ' like '% ' || c.key || ' %')
               and not exists (select 1 from public.series_catalog sc where ' ' || sc.key || ' ' like '% ' || c.key || ' %')))
  ),
  people as (select * from credited union all select * from typed)
  select p.name,
         (select count(*) from (
            select ic.item_id from public.item_creators ic join public.items i on i.id = ic.item_id and not i.hidden and i.order_state <> 'hide'
            where ic.key = p.key and ic.role = 'cover'
            union
            select i.id from public.items i
            where not i.hidden and i.order_state <> 'hide' and p.key like '% %' and i.variant_words like '% ' || p.key || ' %'
          ) x) as covers,
         p.issues
  from people p
  order by 2 desc, 3 desc
  limit 20;
$$;
