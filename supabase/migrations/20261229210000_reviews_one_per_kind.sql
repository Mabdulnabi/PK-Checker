-- One customer review per service (Turnitin, iThenticate, AI Humanizer) instead of one for all of them:
-- a customer who had reviewed a check could not review AI Humanizer (the insert failed on the old index).
create unique index if not exists public_reviews_one_per_service on public.public_reviews (user_id, (coalesce(check_service, '')))
  where source = 'customer' and store_order_id is null;
drop index if exists public.public_reviews_one_check_review;

-- reviews_feed also returns mine_all: every review of the customer (one per service), applied to the live function
-- with replace() on its definition. update_my_review gets an optional p_id (the review to edit); edits of an
-- approved review still wait for an admin (pending_*), as before.
-- (live: update_my_review(integer,text,text,boolean,uuid) created; the 4-argument version is kept.)
