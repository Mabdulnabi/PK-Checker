-- Admins get a push with TurniScan's remaining balance each time a file is accepted there
-- (sent directly or from the queue): the moment the provider takes a credit.
-- 5 checks or fewer left: the title says so.
CREATE OR REPLACE FUNCTION public.push_api_balance_after_check()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_code text; v_left numeric;
BEGIN
  IF NEW.event = 'submit' AND coalesce(NEW.note, '') LIKE 'accepted%' AND NEW.api_after IS NOT NULL THEN
    SELECT display_id INTO v_code FROM public.orders WHERE id = NEW.order_id;
    v_left := NEW.api_after;
    PERFORM push_admins(
      CASE WHEN v_left <= 5 THEN '⚠️ رصيد TurniScan قرب يخلص: ' || v_left || ' فحص'
           ELSE 'رصيد TurniScan المتبقي: ' || v_left || ' فحص' END,
      'طلب ' || coalesce(v_code, left(NEW.order_id::text, 8)) || ' اتبعت للفحص'
        || CASE WHEN NEW.api_before IS NOT NULL THEN ' (الرصيد ' || NEW.api_before || ' ← ' || v_left || ')' ELSE '' END || '.',
      '/admin-dashboard.html', 'api-balance-' || NEW.id);
  END IF;
  RETURN NEW;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'push_api_balance_after_check failed: %', SQLERRM;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_push_api_balance ON public.api_credit_log;
CREATE TRIGGER trg_push_api_balance AFTER INSERT ON public.api_credit_log
  FOR EACH ROW EXECUTE FUNCTION public.push_api_balance_after_check();
