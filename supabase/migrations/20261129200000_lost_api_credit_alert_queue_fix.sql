-- The "credit taken without being accepted" push fired for every queued file that TurniScan finally
-- accepted: those are logged as 'accepted (from queue)', and only the exact note 'accepted' was skipped.
-- An accepted file (sent directly or from the queue) is a normal deduction, never an alert.
CREATE OR REPLACE FUNCTION public.push_on_lost_api_credit()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_code text;
BEGIN
  IF NEW.event = 'submit' AND NEW.api_delta IS NOT NULL AND NEW.api_delta < 0
     AND coalesce(NEW.note, '') NOT LIKE 'accepted%'
     AND coalesce(NEW.note, '') <> 'outcome unknown' THEN
    SELECT display_id INTO v_code FROM public.orders WHERE id = NEW.order_id;
    PERFORM push_admins(
      '⚠️ اتخصم فحص من TurniScan بدون ما يتقبل',
      'طلب ' || coalesce(v_code, left(NEW.order_id::text, 8)) || ': الرصيد ' || NEW.api_before || ' ← ' || NEW.api_after
        || '. العميل اترجعله الفحص. اطلب استرجاع الفحص من TurniScan (سجل الـ API في لوحة التحكم).',
      '/admin-dashboard.html', 'lost-api-credit-' || NEW.id);
  END IF;
  RETURN NEW;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'push_on_lost_api_credit failed: %', SQLERRM;
  RETURN NEW;
END;
$function$;
