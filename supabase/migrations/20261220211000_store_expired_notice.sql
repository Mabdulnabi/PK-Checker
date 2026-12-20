-- Store: tell the customer when a subscription ends (bell notification + phone push), once per order.
-- Also the existing store notification texts now name the tab "Store" (was "Academic Tools").
ALTER TABLE public.store_orders ADD COLUMN IF NOT EXISTS expiry_notified_at timestamptz;

-- Orders that ended long ago are marked as already told, so customers don't get a pile of old notices.
UPDATE public.store_orders SET expiry_notified_at = now()
 WHERE expiry_notified_at IS NULL AND end_date IS NOT NULL AND end_date <= now() - interval '7 days';

CREATE OR REPLACE FUNCTION public.notify_store_expired()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE o record; v_name text; n int := 0;
BEGIN
  FOR o IN SELECT * FROM public.store_orders
            WHERE expiry_notified_at IS NULL AND end_date IS NOT NULL AND end_date <= now()
              AND deliver_at IS NOT NULL AND status <> 'refunded'
            FOR UPDATE SKIP LOCKED LOOP
    v_name := coalesce(o.product_name, '') || CASE WHEN coalesce(o.plan_name, '') <> '' THEN ' - ' || o.plan_name ELSE '' END;
    INSERT INTO public.notifications (user_id, type, title_ar, title_en, body_ar, body_en)
    VALUES (o.user_id, 'store_expired', 'انتهى اشتراكك ⏰', 'Your subscription has ended ⏰',
            v_name || ' — انتهت مدة الاشتراك. جدّده من المتجر ← طلباتي عشان تكمل استخدامه.',
            v_name || ' — the subscription has ended. Renew it from Store → My orders to keep using it.');
    BEGIN
      PERFORM push_user(o.user_id, '⏰ انتهى اشتراكك', '⏰ Your subscription has ended',
              v_name || ' — جدّده من المتجر', v_name || ' — renew it from the Store',
              '/dashboard.html', 'store-exp-' || o.id::text);
    EXCEPTION WHEN others THEN NULL;   -- the bell notice is enough if the push fails
    END;
    UPDATE public.store_orders SET expiry_notified_at = now() WHERE id = o.id;
    n := n + 1;
  END LOOP;
  RETURN n;
END;
$function$;
REVOKE ALL ON FUNCTION public.notify_store_expired() FROM public, anon, authenticated;

-- The hourly job (cron 'notify-store-expired') is switched on in a later migration, once the texts are approved.

-- Rename the tab in the existing store notification texts.
DO $r$
DECLARE f text; d text;
BEGIN
  FOREACH f IN ARRAY ARRAY['notify_on_store_order', 'store_admin_deliver_subscription'] LOOP
    SELECT pg_get_functiondef(p.oid) INTO d FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public' AND p.proname = f;
    IF d IS NOT NULL AND (d LIKE '%الأدوات الأكاديمية%' OR d LIKE '%Academic Tools%') THEN
      EXECUTE replace(replace(d, 'الأدوات الأكاديمية', 'المتجر'), 'Academic Tools', 'Store');
    END IF;
  END LOOP;
END $r$;
