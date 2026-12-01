-- Reviews: "about" in both languages, and reviews of store purchases.
--  * A customer's review of the checking service gets "about" automatically:
--    'فحص Turnitin (اقتباس + ذكاء اصطناعي)' / 'Turnitin check (Plag + AI)'. The page shows the visitor's language.
--  * A customer can also review each store order they received (store_order_id); "about" is the product's name.
--  * One check review per customer (as before) and one review per store order.

ALTER TABLE public.public_reviews ADD COLUMN IF NOT EXISTS about_en text;
ALTER TABLE public.public_reviews ADD COLUMN IF NOT EXISTS store_order_id uuid REFERENCES public.store_orders(id) ON DELETE SET NULL;
ALTER TABLE public.public_reviews ADD COLUMN IF NOT EXISTS product_id uuid REFERENCES public.store_products(id) ON DELETE SET NULL;

ALTER TABLE public.public_reviews DROP CONSTRAINT IF EXISTS public_reviews_user_id_key;
DROP INDEX IF EXISTS public.public_reviews_user_id_key;
CREATE UNIQUE INDEX IF NOT EXISTS public_reviews_one_check_review ON public.public_reviews (user_id)
  WHERE source = 'customer' AND store_order_id IS NULL;
CREATE UNIQUE INDEX IF NOT EXISTS public_reviews_one_per_store_order ON public.public_reviews (store_order_id)
  WHERE store_order_id IS NOT NULL;

-- The two reviews already written by customers are about the check.
UPDATE public.public_reviews SET about = 'فحص Turnitin (اقتباس + ذكاء اصطناعي)', about_en = 'Turnitin check (Plag + AI)'
WHERE source = 'customer' AND store_order_id IS NULL AND coalesce(about, '') = '';

CREATE OR REPLACE FUNCTION public.guard_public_review_insert()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE o record; pr record;
BEGIN
  -- A signed-in non-admin (a customer). Server-side inserts (no signed-in user) keep their values.
  IF auth.uid() IS NOT NULL AND NOT public.is_admin() THEN
    NEW.source := 'customer';
    NEW.show_on_landing := false;
    NEW.approved := false;          -- waits for an admin
    NEW.verified_buyer := false;
    NEW.admin_reply := NULL; NEW.admin_reply_at := NULL;
    NEW.pending_rating := NULL; NEW.pending_comment := NULL; NEW.pending_at := NULL;
    NEW.title := NULL;
    IF NEW.store_order_id IS NULL THEN
      NEW.product_id := NULL;
      NEW.about := 'فحص Turnitin (اقتباس + ذكاء اصطناعي)';
      NEW.about_en := 'Turnitin check (Plag + AI)';
    ELSE
      -- Only the customer's own order, once it was delivered (paid and handed over).
      SELECT * INTO o FROM public.store_orders WHERE id = NEW.store_order_id AND user_id = auth.uid();
      IF NOT FOUND OR o.status IN ('pending_payment', 'refunded') OR o.deliver_at IS NULL OR o.deliver_at > now() THEN
        RAISE EXCEPTION 'order not reviewable';
      END IF;
      SELECT * INTO pr FROM public.store_products WHERE id = o.product_id;
      NEW.product_id := o.product_id;
      NEW.about := coalesce(pr.name_ar, pr.name_en, o.product_name);
      NEW.about_en := coalesce(pr.name_en, pr.name_ar, o.product_name);
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

-- The customer's own check review (not their store reviews) is the one they edit from the Reviews tab.
CREATE OR REPLACE FUNCTION public.update_my_review(p_rating int, p_comment text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE r record; v text := nullif(trim(coalesce(p_comment, '')), '');
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'not signed in'; END IF;
  IF p_rating IS NULL OR p_rating NOT BETWEEN 1 AND 5 THEN RAISE EXCEPTION 'rating must be 1-5'; END IF;
  IF v IS NOT NULL AND length(v) > 1500 THEN RAISE EXCEPTION 'comment too long'; END IF;
  SELECT * INTO r FROM public_reviews WHERE user_id = auth.uid() AND source = 'customer' AND store_order_id IS NULL ORDER BY created_at DESC LIMIT 1;
  IF NOT FOUND THEN RAISE EXCEPTION 'no review'; END IF;
  IF NOT r.approved THEN
    UPDATE public_reviews SET rating = p_rating, comment = v, pending_rating = NULL, pending_comment = NULL, pending_at = NULL WHERE id = r.id;
  ELSE
    UPDATE public_reviews SET pending_rating = p_rating, pending_comment = v, pending_at = now() WHERE id = r.id;
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.reviews_feed()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE v_demo boolean := false; v_mine jsonb;
BEGIN
  IF auth.uid() IS NOT NULL THEN
    v_demo := public.is_admin() OR EXISTS (SELECT 1 FROM tester_accounts t WHERE t.user_id = auth.uid());
    SELECT jsonb_build_object('id', id, 'name', full_name, 'avatar', avatar_url, 'rating', rating, 'comment', comment,
             'at', created_at, 'approved', approved, 'reply', admin_reply, 'about', about, 'about_en', about_en,
             'pending', pending_at IS NOT NULL, 'pending_rating', pending_rating, 'pending_comment', pending_comment)
      INTO v_mine
      FROM public_reviews WHERE user_id = auth.uid() AND source = 'customer' AND store_order_id IS NULL ORDER BY created_at DESC LIMIT 1;
  END IF;
  RETURN (
    WITH r AS (
      SELECT * FROM public_reviews
      WHERE approved AND (source <> 'demo' OR v_demo)
    )
    SELECT jsonb_build_object(
      'count', (SELECT count(*) FROM r),
      'avg', (SELECT round(avg(rating)::numeric, 1) FROM r),
      'dist', jsonb_build_object(
        '5', (SELECT count(*) FROM r WHERE rating = 5), '4', (SELECT count(*) FROM r WHERE rating = 4),
        '3', (SELECT count(*) FROM r WHERE rating = 3), '2', (SELECT count(*) FROM r WHERE rating = 2),
        '1', (SELECT count(*) FROM r WHERE rating = 1)),
      'verified', (SELECT count(*) FROM r WHERE source = 'customer' OR verified_buyer),
      'with_comment', (SELECT count(*) FROM r WHERE coalesce(trim(comment), '') <> ''),
      'default_avatar', (SELECT default_avatar FROM review_settings WHERE id = 1),
      'mine', v_mine,
      'reviews', coalesce((SELECT jsonb_agg(jsonb_build_object(
          'id', id, 'name', full_name, 'avatar', avatar_url, 'rating', rating, 'title', title, 'comment', comment,
          'about', about, 'about_en', about_en, 'at', created_at, 'reply', admin_reply, 'reply_at', admin_reply_at,
          'verified', source = 'customer' OR verified_buyer, 'demo', source = 'demo') ORDER BY created_at DESC) FROM r), '[]'::jsonb)
    ));
END;
$$;
REVOKE ALL ON FUNCTION public.reviews_feed() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.reviews_feed() TO anon, authenticated;
