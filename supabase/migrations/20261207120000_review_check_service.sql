-- Reviews: which check service a check review is about (Turnitin / iThenticate).
-- Shown as a logo badge in the review's "About" line. Product reviews keep the product name.
ALTER TABLE public.public_reviews ADD COLUMN IF NOT EXISTS check_service text
  CHECK (check_service IN ('turnitin', 'ithenticate'));

UPDATE public.public_reviews SET check_service = 'turnitin'
 WHERE check_service IS NULL AND store_order_id IS NULL AND about ILIKE '%turnitin%';

CREATE OR REPLACE FUNCTION public.guard_public_review_insert()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE o record; pr record; v_it boolean;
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
      -- iThenticate can be picked only while the admin iThenticate switch is on; Turnitin otherwise.
      SELECT coalesce(bool_or(sim_only_visible), false) INTO v_it FROM public.check_settings;
      IF NEW.check_service = 'ithenticate' AND v_it THEN
        NEW.about := 'فحص iThenticate (اقتباس + ذكاء اصطناعي)';
        NEW.about_en := 'iThenticate check (Plag + AI)';
      ELSE
        NEW.check_service := 'turnitin';
        NEW.about := 'فحص Turnitin (اقتباس + ذكاء اصطناعي)';
        NEW.about_en := 'Turnitin check (Plag + AI)';
      END IF;
    ELSE
      SELECT * INTO o FROM public.store_orders WHERE id = NEW.store_order_id AND user_id = auth.uid();
      IF NOT FOUND OR o.status IN ('pending_payment', 'refunded') OR o.deliver_at IS NULL OR o.deliver_at > now() THEN
        RAISE EXCEPTION 'order not reviewable';
      END IF;
      SELECT * INTO pr FROM public.store_products WHERE id = o.product_id;
      NEW.check_service := NULL;
      NEW.product_id := o.product_id;
      NEW.about := coalesce(pr.name_ar, pr.name_en, o.product_name);
      NEW.about_en := coalesce(pr.name_en, pr.name_ar, o.product_name);
    END IF;
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.reviews_feed()
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_demo boolean := false; v_mine jsonb;
BEGIN
  IF auth.uid() IS NOT NULL THEN
    v_demo := public.is_admin() OR EXISTS (SELECT 1 FROM tester_accounts t WHERE t.user_id = auth.uid());
    SELECT jsonb_build_object('id', id, 'name', full_name, 'avatar', avatar_url, 'rating', rating, 'title', title, 'comment', comment,
             'at', created_at, 'approved', approved, 'reply', admin_reply, 'about', about, 'about_en', about_en, 'check_service', check_service,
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
          'about', about, 'about_en', about_en, 'check_service', check_service, 'at', created_at, 'reply', admin_reply, 'reply_at', admin_reply_at,
          'anonymous', anonymous, 'orig_lang', orig_lang, 'title_tr', title_tr, 'comment_tr', comment_tr,
          'verified', source = 'customer' OR verified_buyer, 'demo', source = 'demo') ORDER BY created_at DESC) FROM r), '[]'::jsonb)
    ));
END;
$function$;
