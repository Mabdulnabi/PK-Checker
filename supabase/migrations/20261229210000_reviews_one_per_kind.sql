-- A customer could not review AI Humanizer after reviewing a check: the unique index allowed one
-- non-store review per customer for all services. Now: one for the checks and one for AI Humanizer.
create unique index if not exists public_reviews_one_review_per_kind on public.public_reviews (user_id, (coalesce(check_service, '') = 'humanizer'))
  where source = 'customer' and store_order_id is null;
drop index if exists public.public_reviews_one_check_review;
