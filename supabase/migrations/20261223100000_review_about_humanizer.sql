-- Reviews: "About" can be the AI Humanizer service (admin form, and customers who used the humanizer).
alter table public.public_reviews drop constraint if exists public_reviews_check_service_check;
alter table public.public_reviews add constraint public_reviews_check_service_check
  check (check_service = any (array['turnitin', 'ithenticate', 'humanizer']));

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
      SELECT coalesce(bool_or(sim_only_visible), false) INTO v_it FROM public.check_settings;
      IF NEW.check_service = 'humanizer'
         AND EXISTS (SELECT 1 FROM public.hz_runs WHERE user_id = auth.uid() AND status = 'done') THEN
        NEW.about := 'خدمة أنسنة النصوص (AI Humanizer)';
        NEW.about_en := 'AI Humanizer';
      ELSIF NEW.check_service = 'ithenticate' AND v_it THEN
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
