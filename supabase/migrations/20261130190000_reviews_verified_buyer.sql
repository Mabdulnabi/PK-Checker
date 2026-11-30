-- An admin can mark a review they added by hand as a verified buyer (a customer who bought outside the
-- platform). Reviews written by customers on the site are always verified buyers.
ALTER TABLE public.public_reviews ADD COLUMN IF NOT EXISTS verified_buyer boolean NOT NULL DEFAULT false;

CREATE OR REPLACE FUNCTION public.guard_public_review_insert()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
BEGIN
  -- A signed-in non-admin (a customer). Server-side inserts (no signed-in user) keep their values.
  IF auth.uid() IS NOT NULL AND NOT public.is_admin() THEN
    NEW.source := 'customer';
    NEW.show_on_landing := false;
    NEW.approved := true;
    NEW.verified_buyer := false;
    NEW.admin_reply := NULL; NEW.admin_reply_at := NULL;
  END IF;
  RETURN NEW;
END;
$$;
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
      'verified', (SELECT count(*) FROM r WHERE source = 'customer' OR verified_buyer),
      'with_comment', (SELECT count(*) FROM r WHERE coalesce(trim(comment), '') <> ''),
      'reviews', coalesce((SELECT jsonb_agg(jsonb_build_object(
          'id', id, 'name', full_name, 'avatar', avatar_url, 'rating', rating, 'title', title, 'comment', comment,
          'about', about, 'at', created_at, 'reply', admin_reply, 'reply_at', admin_reply_at,
          'verified', source = 'customer' OR verified_buyer, 'demo', source = 'demo') ORDER BY created_at DESC) FROM r), '[]'::jsonb)
    ));
END;
$$;
REVOKE ALL ON FUNCTION public.reviews_feed() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.reviews_feed() TO anon, authenticated;
