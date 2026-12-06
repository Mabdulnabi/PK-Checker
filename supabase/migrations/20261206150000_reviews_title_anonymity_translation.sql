-- Reviews: a title from the customer, an option to hide their identity ("PK Verified User"),
-- and automatic Arabic <-> English translation (stored next to the original).

ALTER TABLE public.public_reviews
  ADD COLUMN IF NOT EXISTS anonymous boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS orig_lang text,
  ADD COLUMN IF NOT EXISTS title_tr text,
  ADD COLUMN IF NOT EXISTS comment_tr text,
  ADD COLUMN IF NOT EXISTS translated_at timestamptz,
  ADD COLUMN IF NOT EXISTS pending_title text;

-- Customers may now send a title (it was cleared before). Translations are never taken from the client.
CREATE OR REPLACE FUNCTION public.guard_public_review_insert()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE o record; pr record;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.is_admin() THEN
    NEW.source := 'customer';
    NEW.show_on_landing := false;
    NEW.approved := false;
    NEW.verified_buyer := false;
    NEW.admin_reply := NULL; NEW.admin_reply_at := NULL;
    NEW.pending_rating := NULL; NEW.pending_comment := NULL; NEW.pending_at := NULL; NEW.pending_title := NULL;
    NEW.title := nullif(left(trim(coalesce(NEW.title, '')), 120), '');
    NEW.orig_lang := NULL; NEW.title_tr := NULL; NEW.comment_tr := NULL; NEW.translated_at := NULL;
    IF NEW.store_order_id IS NULL THEN
      NEW.product_id := NULL;
      NEW.about := 'فحص Turnitin (اقتباس + ذكاء اصطناعي)';
      NEW.about_en := 'Turnitin check (Plag + AI)';
    ELSE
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
$function$;

-- Hidden identity: the public name is "PK Verified User" with no picture (admins still see the account).
-- Changed text: its old translation is cleared so it is translated again.
CREATE OR REPLACE FUNCTION public.review_prepare_row()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
BEGIN
  IF NEW.anonymous THEN
    NEW.full_name := 'PK Verified User';
    NEW.avatar_url := NULL;
  END IF;
  IF TG_OP = 'UPDATE' AND (NEW.title IS DISTINCT FROM OLD.title OR NEW.comment IS DISTINCT FROM OLD.comment) THEN
    NEW.title_tr := NULL; NEW.comment_tr := NULL; NEW.orig_lang := NULL; NEW.translated_at := NULL;
  END IF;
  RETURN NEW;
END;
$function$;
DROP TRIGGER IF EXISTS trg_review_prepare_row ON public.public_reviews;
CREATE TRIGGER trg_review_prepare_row BEFORE INSERT OR UPDATE ON public.public_reviews
  FOR EACH ROW EXECUTE FUNCTION public.review_prepare_row();

-- New or changed text is sent to the translate-review function (after the change is saved).
CREATE OR REPLACE FUNCTION public.review_request_translation()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF TG_OP = 'INSERT'
     OR NEW.title IS DISTINCT FROM OLD.title OR NEW.comment IS DISTINCT FROM OLD.comment
     OR (NEW.about IS DISTINCT FROM OLD.about AND coalesce(trim(NEW.about_en), '') = '') THEN
    PERFORM net.http_post(
      url := 'https://ixpgqhwausnfjphitsty.supabase.co/functions/v1/translate-review',
      headers := jsonb_build_object('Content-Type', 'application/json', 'x-internal-secret', public.get_internal_cron_secret()),
      body := jsonb_build_object('action', 'one', 'id', NEW.id),
      timeout_milliseconds := 60000);
  END IF;
  RETURN NULL;
END;
$function$;
DROP TRIGGER IF EXISTS trg_review_request_translation ON public.public_reviews;
CREATE TRIGGER trg_review_request_translation AFTER INSERT OR UPDATE ON public.public_reviews
  FOR EACH ROW EXECUTE FUNCTION public.review_request_translation();

-- Customer edit: title too; hiding or showing the identity applies at once (no approval needed).
DROP FUNCTION IF EXISTS public.update_my_review(integer, text);
CREATE OR REPLACE FUNCTION public.update_my_review(p_rating integer, p_comment text, p_title text DEFAULT NULL, p_anonymous boolean DEFAULT NULL)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE r record; v text := nullif(trim(coalesce(p_comment, '')), ''); vt text := nullif(left(trim(coalesce(p_title, '')), 120), ''); pf record;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'not signed in'; END IF;
  IF p_rating IS NULL OR p_rating NOT BETWEEN 1 AND 5 THEN RAISE EXCEPTION 'rating must be 1-5'; END IF;
  IF v IS NOT NULL AND length(v) > 1500 THEN RAISE EXCEPTION 'comment too long'; END IF;
  SELECT * INTO r FROM public_reviews WHERE user_id = auth.uid() AND source = 'customer' AND store_order_id IS NULL ORDER BY created_at DESC LIMIT 1;
  IF NOT FOUND THEN RAISE EXCEPTION 'no review'; END IF;
  IF NOT r.approved THEN
    UPDATE public_reviews SET rating = p_rating, comment = v, title = vt, pending_rating = NULL, pending_comment = NULL, pending_title = NULL, pending_at = NULL WHERE id = r.id;
  ELSE
    UPDATE public_reviews SET pending_rating = p_rating, pending_comment = v, pending_title = vt, pending_at = now() WHERE id = r.id;
  END IF;
  IF p_anonymous IS NOT NULL AND p_anonymous IS DISTINCT FROM r.anonymous THEN
    IF p_anonymous THEN
      UPDATE public_reviews SET anonymous = true WHERE id = r.id;
    ELSE
      SELECT full_name, avatar_url INTO pf FROM users_profile_numbered WHERE user_id = auth.uid();
      UPDATE public_reviews SET anonymous = false, full_name = pf.full_name, avatar_url = pf.avatar_url WHERE id = r.id;
    END IF;
  END IF;
END;
$function$;
REVOKE ALL ON FUNCTION public.update_my_review(integer, text, text, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_my_review(integer, text, text, boolean) TO authenticated;

-- An approved edit brings its title along.
CREATE OR REPLACE FUNCTION public.admin_review_decide(p_review_id uuid, p_action text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
    UPDATE public_reviews SET rating = r.pending_rating, comment = r.pending_comment, title = r.pending_title,
      pending_rating = NULL, pending_comment = NULL, pending_title = NULL, pending_at = NULL WHERE id = r.id;
    IF r.user_id IS NOT NULL THEN
      INSERT INTO notifications (user_id, type, title_ar, title_en, body_ar, body_en)
      VALUES (r.user_id, 'review_status', 'تعديل تقييمك اتنشر ⭐', 'Your review edit is published ⭐',
              'التعديل ظاهر دلوقتي في تاب التقييمات.', 'Your edit is now visible in the Reviews tab.');
    END IF;
  ELSIF p_action = 'reject_edit' THEN
    UPDATE public_reviews SET pending_rating = NULL, pending_comment = NULL, pending_title = NULL, pending_at = NULL WHERE id = r.id;
  ELSE
    RAISE EXCEPTION 'unknown action';
  END IF;
END;
$function$;

-- The feed carries the translations, the title and the hidden-identity flag.
CREATE OR REPLACE FUNCTION public.reviews_feed()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_demo boolean := false; v_mine jsonb;
BEGIN
  IF auth.uid() IS NOT NULL THEN
    v_demo := public.is_admin() OR EXISTS (SELECT 1 FROM tester_accounts t WHERE t.user_id = auth.uid());
    SELECT jsonb_build_object('id', id, 'name', full_name, 'avatar', avatar_url, 'rating', rating, 'title', title, 'comment', comment,
             'at', created_at, 'approved', approved, 'reply', admin_reply, 'about', about, 'about_en', about_en,
             'anonymous', anonymous, 'pending', pending_at IS NOT NULL, 'pending_rating', pending_rating,
             'pending_comment', pending_comment, 'pending_title', pending_title)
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
          'anonymous', anonymous, 'orig_lang', orig_lang, 'title_tr', title_tr, 'comment_tr', comment_tr,
          'verified', source = 'customer' OR verified_buyer, 'demo', source = 'demo') ORDER BY created_at DESC) FROM r), '[]'::jsonb)
    ));
END;
$function$;
