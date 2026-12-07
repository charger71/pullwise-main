-- Canceled titles: a title that won't come out after all (Titles → Status → Canceled), and the pull list lines for it.
-- The values are added on their own because Postgres can't use a new enum value in the transaction that adds it;
-- 20270423000000_canceled_titles.sql uses them.
alter type public.item_status add value if not exists 'canceled';
alter type public.reservation_status add value if not exists 'title_canceled' after 'not_ordered';
