-- Reviews page (customer site) and its admin tools.
--  * source: 'customer' (written by a customer after a completed check: a verified buyer), 'admin' (added by
--    an admin, e.g. a review received on WhatsApp), 'demo' (sample shown only to testing accounts and admins,
--    to preview the page; never to customers or visitors, never counted).
--  * title and about (what was bought) are optional.
--  * A customer can only add their own review as 'customer', hidden from the home page until an admin shows it.

ALTER TABLE public.public_reviews ADD COLUMN IF NOT EXISTS source text NOT NULL DEFAULT 'customer'
  CHECK (source IN ('customer', 'admin', 'demo'));
ALTER TABLE public.public_reviews ADD COLUMN IF NOT EXISTS title text;
ALTER TABLE public.public_reviews ADD COLUMN IF NOT EXISTS about text;
-- Reviews added by an admin (or samples) have no customer account behind them.
ALTER TABLE public.public_reviews ALTER COLUMN user_id DROP NOT NULL;
ALTER TABLE public.public_reviews DROP CONSTRAINT IF EXISTS public_reviews_customer_has_user;
ALTER TABLE public.public_reviews ADD CONSTRAINT public_reviews_customer_has_user CHECK (source <> 'customer' OR user_id IS NOT NULL);

CREATE OR REPLACE FUNCTION public.guard_public_review_insert()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
BEGIN
  -- A signed-in non-admin (a customer). Server-side inserts (no signed-in user) keep their values.
  IF auth.uid() IS NOT NULL AND NOT public.is_admin() THEN
    NEW.source := 'customer';
    NEW.show_on_landing := false;
    NEW.approved := true;
    NEW.admin_reply := NULL; NEW.admin_reply_at := NULL;
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS trg_guard_public_review_insert ON public.public_reviews;
CREATE TRIGGER trg_guard_public_review_insert BEFORE INSERT ON public.public_reviews
  FOR EACH ROW EXECUTE FUNCTION public.guard_public_review_insert();

-- Admins add reviews themselves (with no customer account behind them).
DROP POLICY IF EXISTS "Admins insert reviews" ON public.public_reviews;
CREATE POLICY "Admins insert reviews" ON public.public_reviews FOR INSERT WITH CHECK (public.is_admin());

-- The home page never shows samples.
DROP POLICY IF EXISTS "Public read landing reviews" ON public.public_reviews;
CREATE POLICY "Public read landing reviews" ON public.public_reviews FOR SELECT
  USING (show_on_landing AND approved AND source <> 'demo');

-- The Reviews page: approved reviews with their numbers. Samples only for testing accounts and admins.
CREATE OR REPLACE FUNCTION public.reviews_feed()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE v_demo boolean := false;
BEGIN
  IF auth.uid() IS NOT NULL THEN
    v_demo := public.is_admin() OR EXISTS (SELECT 1 FROM tester_accounts t WHERE t.user_id = auth.uid());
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
      'verified', (SELECT count(*) FROM r WHERE source = 'customer'),
      'with_comment', (SELECT count(*) FROM r WHERE coalesce(trim(comment), '') <> ''),
      'reviews', coalesce((SELECT jsonb_agg(jsonb_build_object(
          'id', id, 'name', full_name, 'avatar', avatar_url, 'rating', rating, 'title', title, 'comment', comment,
          'about', about, 'at', created_at, 'reply', admin_reply, 'reply_at', admin_reply_at,
          'verified', source = 'customer', 'demo', source = 'demo') ORDER BY created_at DESC) FROM r), '[]'::jsonb)
    ));
END;
$$;
REVOKE ALL ON FUNCTION public.reviews_feed() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.reviews_feed() TO anon, authenticated;
