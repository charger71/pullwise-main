-- Sent order lines keep the code they were sent under (distributor listings, step 1).
--
-- A title can change distributor and code after an order is sent, so each line remembers the stock code (COMET name) the
-- title had when staff marked it sent. A before-insert trigger fills it from items.sku when the insert gives none, so
-- staff_mark_ordered and staff_set_submitted need no change. It never raises: a title with no code gets a null one, and
-- a code supplied explicitly is kept. Lines are only ever inserted (nothing upserts them), so the code stays as first sent.

alter table public.order_submission_lines add column stock_code text;
comment on column public.order_submission_lines.stock_code is 'The distributor''s code for the title when this line was sent (COMET stock_code); null if it had none. Later changes to the title''s code do not touch it.';

create function public.order_submission_lines_stock_code()
returns trigger
language plpgsql set search_path = public
as $$
begin
  if new.stock_code is null then
    new.stock_code := (select i.sku from public.items i where i.id = new.item_id);
  end if;
  return new;
end;
$$;
revoke execute on function public.order_submission_lines_stock_code() from public, anon, authenticated;
create trigger order_submission_lines_stock_code before insert on public.order_submission_lines
  for each row execute function public.order_submission_lines_stock_code();

-- Lines sent before this migration: the title's code today is the best record left.
update public.order_submission_lines l set stock_code = i.sku from public.items i where i.id = l.item_id and l.stock_code is null;
