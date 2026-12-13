-- Facts about the book itself that the distributors' sheets already send and imports used to drop, under COMET's names
-- (docs/superpowers/specs/2026-12-13-comet-catalog-format.md). Distributor-decided facts (code, price, dates, sale
-- status, the distributor's wording of the title) are on item_listings; these are true of the book whoever sells it.
--
-- All nullable with no defaults and no checks: a source that has no value leaves the column empty, and a value we don't
-- recognise is kept as written. Nothing reads these yet; items.publisher and items.mature keep their meaning.

alter table public.items
  add column publisher_name text,
  add column imprint_name text,
  add column page_count int,
  add column media_rating text,
  add column adult boolean,
  add column primary_format_type text,
  add column series_type text,
  add column series_frequency text,
  add column max_issue int;

comment on column public.items.publisher_name is 'COMET PublisherName: the publisher as the distributor wrote it (items.publisher is the short name Always Skip rules use).';
comment on column public.items.imprint_name is 'COMET ImprintName.';
comment on column public.items.page_count is 'COMET PageCount.';
comment on column public.items.media_rating is 'COMET MediaRating: ''Rated T'', ''Rated T+'', ''Mature'', ''All Ages'', or the source''s own wording when not recognised.';
comment on column public.items.adult is 'COMET Adult: the distributor''s adult flag (items.mature also counts a title''s (MR) mark).';
comment on column public.items.primary_format_type is 'COMET PrimaryFormatType: CB comic book, TR trade paperback, HC hardcover, ...';
comment on column public.items.series_type is 'COMET SeriesType: Ongoing, Limited Series, One-Shot, Annual.';
comment on column public.items.series_frequency is 'COMET SeriesFrequency: Monthly, Twice-Monthly, Once.';
comment on column public.items.max_issue is 'COMET MaxIssue: the N in "(of N)".';
