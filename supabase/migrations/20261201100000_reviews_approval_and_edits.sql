-- Customer reviews go live (Reviews tab and home page) only after an admin approves them.
-- A customer can edit their review at any time: the edit waits in pending_* until an admin approves it
-- (before the first approval the review is not public, so the edit replaces it directly).

ALTER TABLE public.public_reviews ADD COLUMN IF NOT EXISTS pending_rating int CHECK (pending_rating BETWEEN 1 AND 5);
ALTER TABLE public.public_reviews ADD COLUMN IF NOT EXISTS pending_comment text;
ALTER TABLE public.public_reviews ADD COLUMN IF NOT EXISTS pending_at timestamptz;

CREATE OR REPLACE FUNCTION public.guard_public_review_insert()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
BEGIN
  -- A signed-in non-admin (a customer). Server-side inserts (no signed-in user) keep their values.
  IF auth.uid() IS NOT NULL AND NOT public.is_admin() THEN
    NEW.source := 'customer';
    NEW.show_on_landing := false;
    NEW.approved := false;          -- waits for an admin
    NEW.verified_buyer := false;
    NEW.admin_reply := NULL; NEW.admin_reply_at := NULL;
    NEW.pending_rating := NULL; NEW.pending_comment := NULL; NEW.pending_at := NULL;
  END IF;
  RETURN NEW;
END;
$$;

-- The customer edits their own review.
CREATE OR REPLACE FUNCTION public.update_my_review(p_rating int, p_comment text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE r record; v text := nullif(trim(coalesce(p_comment, '')), '');
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'not signed in'; END IF;
  IF p_rating IS NULL OR p_rating NOT BETWEEN 1 AND 5 THEN RAISE EXCEPTION 'rating must be 1-5'; END IF;
  IF v IS NOT NULL AND length(v) > 1500 THEN RAISE EXCEPTION 'comment too long'; END IF;
  SELECT * INTO r FROM public_reviews WHERE user_id = auth.uid() AND source = 'customer' ORDER BY created_at DESC LIMIT 1;
  IF NOT FOUND THEN RAISE EXCEPTION 'no review'; END IF;
  IF NOT r.approved THEN
    UPDATE public_reviews SET rating = p_rating, comment = v, pending_rating = NULL, pending_comment = NULL, pending_at = NULL WHERE id = r.id;
  ELSE
    UPDATE public_reviews SET pending_rating = p_rating, pending_comment = v, pending_at = now() WHERE id = r.id;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.update_my_review(int, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_my_review(int, text) TO authenticated;

-- The feed also returns the signed-in customer's own review (approved or not, with a waiting edit).
CREATE OR REPLACE FUNCTION public.reviews_feed()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE v_demo boolean := false; v_mine jsonb;
BEGIN
  IF auth.uid() IS NOT NULL THEN
    v_demo := public.is_admin() OR EXISTS (SELECT 1 FROM tester_accounts t WHERE t.user_id = auth.uid());
    SELECT jsonb_build_object('id', id, 'name', full_name, 'avatar', avatar_url, 'rating', rating, 'comment', comment,
             'at', created_at, 'approved', approved, 'reply', admin_reply,
             'pending', pending_at IS NOT NULL, 'pending_rating', pending_rating, 'pending_comment', pending_comment)
      INTO v_mine
      FROM public_reviews WHERE user_id = auth.uid() AND source = 'customer' ORDER BY created_at DESC LIMIT 1;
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
          'about', about, 'at', created_at, 'reply', admin_reply, 'reply_at', admin_reply_at,
          'verified', source = 'customer' OR verified_buyer, 'demo', source = 'demo') ORDER BY created_at DESC) FROM r), '[]'::jsonb)
    ));
END;
$$;
REVOKE ALL ON FUNCTION public.reviews_feed() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.reviews_feed() TO anon, authenticated;

-- Admin decisions on a customer review or on its waiting edit; the customer is notified when it goes live.
CREATE OR REPLACE FUNCTION public.admin_review_decide(p_review_id uuid, p_action text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE r record;
BEGIN
  IF NOT (public.is_admin() AND public.has_permission('manage_ui_design')) THEN RAISE EXCEPTION 'not allowed'; END IF;
  SELECT * INTO r FROM public_reviews WHERE id = p_review_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'review not found'; END IF;
  IF p_action = 'approve' THEN
    UPDATE public_reviews SET approved = true, show_on_landing = true WHERE id = r.id;
    IF r.user_id IS NOT NULL AND NOT r.approved THEN
      INSERT INTO notifications (user_id, type, title_ar, title_en, body_ar, body_en)
      VALUES (r.user_id, 'review_status', 'تقييمك اتنشر ⭐', 'Your review is published ⭐',
              'تقييمك ظاهر دلوقتي في تاب التقييمات وعلى الصفحة الرئيسية. شكرًا لمشاركة رأيك!',
              'Your review is now visible in the Reviews tab and on our homepage. Thank you!');
    END IF;
  ELSIF p_action = 'reject' THEN
    IF r.approved THEN RAISE EXCEPTION 'already approved'; END IF;
    DELETE FROM public_reviews WHERE id = r.id;
  ELSIF p_action = 'approve_edit' THEN
    IF r.pending_at IS NULL THEN RAISE EXCEPTION 'no waiting edit'; END IF;
    UPDATE public_reviews SET rating = r.pending_rating, comment = r.pending_comment,
      pending_rating = NULL, pending_comment = NULL, pending_at = NULL WHERE id = r.id;
    IF r.user_id IS NOT NULL THEN
      INSERT INTO notifications (user_id, type, title_ar, title_en, body_ar, body_en)
      VALUES (r.user_id, 'review_status', 'تعديل تقييمك اتنشر ⭐', 'Your review edit is published ⭐',
              'التعديل ظاهر دلوقتي في تاب التقييمات.', 'Your edit is now visible in the Reviews tab.');
    END IF;
  ELSIF p_action = 'reject_edit' THEN
    UPDATE public_reviews SET pending_rating = NULL, pending_comment = NULL, pending_at = NULL WHERE id = r.id;
  ELSE
    RAISE EXCEPTION 'unknown action';
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.admin_review_decide(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_review_decide(uuid, text) TO authenticated;
