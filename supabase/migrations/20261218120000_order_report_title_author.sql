-- Cover page fields sent to TurniScan (optional): custom report title and author name.
alter table public.orders
  add column if not exists report_title text,
  add column if not exists author_first_name text,
  add column if not exists author_last_name text;

alter table public.orders drop constraint if exists orders_report_title_len;
alter table public.orders add constraint orders_report_title_len check (report_title is null or char_length(report_title) <= 200);
alter table public.orders drop constraint if exists orders_author_first_len;
alter table public.orders add constraint orders_author_first_len check (author_first_name is null or char_length(author_first_name) <= 60);
alter table public.orders drop constraint if exists orders_author_last_len;
alter table public.orders add constraint orders_author_last_len check (author_last_name is null or char_length(author_last_name) <= 60);
