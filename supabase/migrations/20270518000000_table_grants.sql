-- Says in the migrations who may use each table, instead of counting on Supabase to let everyone in. Supabase used to grant
-- every new public table to the Data API roles; that ends (https://supabase.com/changelog/45329), and a new shop's database
-- replays these migrations from nothing, so without this its site, admin and jobs would be refused their own tables.
-- Nothing is widened: a shop that has the automatic grants already has all of these, and row security decides about rows as
-- before. What each role gets:
--  * service_role, the key of tools/ and the Edge Functions: every table. Row security never applied to it.
--  * authenticated: what a table's policies let staff or customers do, where no migration took it away on purpose (customers,
--    subscriptions and trust_settings are changed through functions or single columns; stock_reorders are never deleted).
--  * anon: reading what the shop's site shows, and no writing.
-- From here on a migration that adds a table grants it itself (SETUP.md, "A new table"); supabase/tests/table_grants.test.sql
-- fails when one doesn't.

grant select, insert, update, delete on all tables in schema public to service_role;
grant usage, select on all sequences in schema public to service_role;

grant select, insert, update, delete on
  public.categories, public.chat_conversations, public.creator_aliases, public.creator_catalog, public.event_signups,
  public.events, public.faqs, public.import_exclusions, public.items, public.locations, public.pages, public.posts,
  public.pull_list_exclusions, public.pull_list_log, public.qr_codes, public.reservation_orders, public.reservations,
  public.series_aliases, public.series_catalog, public.settings, public.surveys
  to authenticated;
grant select, insert on
  public.chat_messages, public.job_log
  to authenticated;
grant select, delete on
  public.survey_entries, public.survey_responses
  to authenticated;
grant select on
  public.app_visits, public.catalog_sync_state, public.customer_messages, public.email_log, public.import_left_out,
  public.item_creators, public.news_pushes, public.prh_titles, public.push_subscriptions, public.staff,
  public.staff_push_subscriptions
  to authenticated;
-- A view the Emails screen reads; it runs as the reader, so email_log's policy decides.
grant select on public.email_log_groups to authenticated;
-- The one table numbered by a serial that staff add rows to; the others use identity columns, which need no grant.
grant usage on sequence public.categories_id_seq to authenticated;

grant select on
  public.categories, public.creator_aliases, public.creator_catalog, public.events, public.faqs, public.item_creators,
  public.items, public.locations, public.pages, public.posts, public.series_aliases, public.series_catalog,
  public.settings, public.surveys
  to anon;
