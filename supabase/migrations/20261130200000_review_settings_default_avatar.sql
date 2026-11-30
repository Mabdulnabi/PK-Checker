-- Reviews page settings: the picture shown for a review that has none (set from the admin Reviews tab).
CREATE TABLE IF NOT EXISTS public.review_settings (
  id int PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  default_avatar text CHECK (default_avatar IS NULL OR default_avatar ~* '^https://'),
  updated_at timestamptz NOT NULL DEFAULT now()
);
INSERT INTO public.review_settings (id) VALUES (1) ON CONFLICT (id) DO NOTHING;
ALTER TABLE public.review_settings ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Anyone reads review settings" ON public.review_settings;
CREATE POLICY "Anyone reads review settings" ON public.review_settings FOR SELECT USING (true);
DROP POLICY IF EXISTS "Admins update review settings" ON public.review_settings;
CREATE POLICY "Admins update review settings" ON public.review_settings FOR UPDATE USING (public.is_admin()) WITH CHECK (public.is_admin());
GRANT SELECT ON public.review_settings TO anon, authenticated;
GRANT UPDATE ON public.review_settings TO authenticated;

-- The feed also carries the default picture.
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
      'default_avatar', (SELECT default_avatar FROM review_settings WHERE id = 1),
      'reviews', coalesce((SELECT jsonb_agg(jsonb_build_object(
          'id', id, 'name', full_name, 'avatar', avatar_url, 'rating', rating, 'title', title, 'comment', comment,
          'about', about, 'at', created_at, 'reply', admin_reply, 'reply_at', admin_reply_at,
          'verified', source = 'customer' OR verified_buyer, 'demo', source = 'demo') ORDER BY created_at DESC) FROM r), '[]'::jsonb)
    ));
END;
$$;
REVOKE ALL ON FUNCTION public.reviews_feed() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.reviews_feed() TO anon, authenticated;
