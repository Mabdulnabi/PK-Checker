-- Admin push notifications in English. Customer notifications (push_user, notifications rows) keep
-- both languages and are not changed.

CREATE OR REPLACE FUNCTION public.push_on_chat_message()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
BEGIN
  IF NEW.sender_type IS DISTINCT FROM 'user' THEN RETURN NEW; END IF;
  PERFORM push_admins('💬 New message from ' || COALESCE(NULLIF(NEW.sender_name, ''), 'a customer'), COALESCE(left(NEW.message, 120), 'Attachment'), '/admin-dashboard.html', 'chat-' || NEW.conversation_id::text);
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.push_on_new_member()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
BEGIN
  PERFORM push_admins('👤 New customer', COALESCE(NULLIF(NEW.full_name, ''), 'A new user') || ' joined the site', '/admin-dashboard.html', 'new-member');
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.push_on_order_status()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_ai text;
BEGIN
  IF NEW.status = 'run' THEN
    PERFORM push_admins('📤 File sent for checking', COALESCE(NEW.file_name, 'File'), '/admin-dashboard.html', 'order-' || NEW.id::text);
  ELSIF NEW.status = 'completed' THEN
    v_ai := CASE
      WHEN NEW.ai_report_url IS NULL THEN ''
      WHEN NEW.ai_score IS NULL THEN ' · AI *%'
      ELSE ' · AI ' || round(NEW.ai_score)::text || '%'
    END;
    PERFORM push_admins('✅ Check completed',
      COALESCE(NEW.file_name, 'File') || ' · Similarity ' || COALESCE(round(NEW.similarity_score)::text, '?') || '%' || v_ai,
      '/admin-dashboard.html', 'order-' || NEW.id::text);
  ELSIF NEW.status IN ('error', 'rejected', 'failed_invalid') THEN
    PERFORM push_admins('❌ Check failed', COALESCE(NEW.file_name, 'File') || ' — ' || COALESCE(NEW.error_reason, 'no reason given'), '/admin-dashboard.html', 'order-' || NEW.id::text);
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.push_on_payment()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_what text := CASE
  WHEN NEW.pack_id = 'store-topup' THEN ' · Store wallet top-up'
  WHEN coalesce(NEW.pack_id, '') LIKE 'store-order:%' THEN ' · Store order'
  ELSE '' END;
BEGIN
  IF NEW.status = 'pending' THEN
    PERFORM push_admins('💳 New top-up request', NEW.amount::text || ' ' || COALESCE(NEW.currency, '') || ' · ' || COALESCE(NEW.gateway, '') || v_what, '/admin-dashboard.html', 'pay-' || NEW.id::text);
  ELSIF NEW.status = 'completed' AND OLD.status IS DISTINCT FROM 'completed' THEN
    PERFORM push_admins('✅ Top-up confirmed', NEW.amount::text || ' ' || COALESCE(NEW.currency, '') || ' · ' || COALESCE(NEW.gateway, '') || v_what, '/admin-dashboard.html', 'pay-' || NEW.id::text);
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.push_on_ticket()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
BEGIN
  PERFORM push_admins('🎫 New support ticket', COALESCE(NEW.title, 'No title'), '/admin-dashboard.html', 'ticket-' || NEW.id::text);
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.notify_on_store_order()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_old text := CASE WHEN TG_OP = 'INSERT' THEN NULL ELSE OLD.status END;
  v_name text := coalesce(NEW.product_name, '') || CASE WHEN coalesce(NEW.plan_name, '') <> '' THEN ' - ' || NEW.plan_name ELSE '' END;
BEGIN
  IF NEW.status IS NOT DISTINCT FROM v_old THEN RETURN NEW; END IF;

  IF NEW.status = 'paid' AND (v_old IS NULL OR v_old = 'pending_payment') THEN
    INSERT INTO public.notifications (user_id, type, title_ar, title_en, body_ar, body_en)
    VALUES (NEW.user_id, 'store_order', 'تم استلام طلبك 🛒', 'Order received 🛒',
            v_name || ' — هنجهزه ونبعتلك البيانات قريب في الأدوات الأكاديمية ← طلباتي.',
            v_name || ' — we are preparing it and will send the details soon in Academic Tools → My orders.');
    PERFORM push_user(NEW.user_id, '🛒 تم استلام طلبك', '🛒 Order received',
            v_name || ' — هنبعتلك البيانات قريب', v_name || ' — we will send the details soon',
            '/dashboard.html', 'store-' || NEW.id::text);
    PERFORM push_admins('🛒 Store order to deliver', v_name || ' · ' || NEW.price_egp::text || ' EGP', '/admin-dashboard.html', 'store-' || NEW.id::text);

  ELSIF NEW.status = 'delivered' AND (v_old IS NULL OR v_old = 'pending_payment') THEN
    INSERT INTO public.notifications (user_id, type, title_ar, title_en, body_ar, body_en)
    VALUES (NEW.user_id, 'store_delivery', 'طلبك جاهز ✅', 'Your order is ready ✅',
            v_name || ' — افتح الأدوات الأكاديمية ← طلباتي لعرض البيانات.',
            v_name || ' — open Academic Tools → My orders to view the details.');
    PERFORM push_user(NEW.user_id, '✅ طلبك جاهز', '✅ Your order is ready',
            v_name || ' — البيانات في الأدوات الأكاديمية ← طلباتي', v_name || ' — the details are in Academic Tools → My orders',
            '/dashboard.html', 'store-' || NEW.id::text);

  ELSIF NEW.status = 'delivered' AND v_old = 'paid' THEN
    PERFORM push_user(NEW.user_id, '✅ تم تسليم طلبك', '✅ Your order was delivered',
            v_name || ' — البيانات في الأدوات الأكاديمية ← طلباتي', v_name || ' — the details are in Academic Tools → My orders',
            '/dashboard.html', 'store-' || NEW.id::text);
  END IF;
  RETURN NEW;
END;
$function$;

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
      '⚠️ TurniScan took a credit without accepting the file',
      'Order ' || coalesce(v_code, left(NEW.order_id::text, 8)) || ': balance ' || NEW.api_before || ' → ' || NEW.api_after
        || '. The customer got the check back. Ask TurniScan to refund the credit (API log in the admin dashboard).',
      '/admin-dashboard.html', 'lost-api-credit-' || NEW.id);
  END IF;
  RETURN NEW;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'push_on_lost_api_credit failed: %', SQLERRM;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.push_api_balance_after_check()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v_code text; v_left numeric;
BEGIN
  IF NEW.event = 'submit' AND coalesce(NEW.note, '') LIKE 'accepted%' AND NEW.api_after IS NOT NULL THEN
    SELECT display_id INTO v_code FROM public.orders WHERE id = NEW.order_id;
    v_left := NEW.api_after;
    PERFORM push_admins(
      CASE WHEN v_left <= 5 THEN '⚠️ TurniScan balance is running low: ' || v_left || CASE WHEN v_left = 1 THEN ' check' ELSE ' checks' END
           ELSE 'TurniScan balance left: ' || v_left || ' checks' END,
      'Order ' || coalesce(v_code, left(NEW.order_id::text, 8)) || ' was sent for checking'
        || CASE WHEN NEW.api_before IS NOT NULL THEN ' (balance ' || NEW.api_before || ' → ' || v_left || ')' ELSE '' END || '.',
      '/admin-dashboard.html', 'api-balance-' || NEW.id);
  END IF;
  RETURN NEW;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'push_api_balance_after_check failed: %', SQLERRM;
  RETURN NEW;
END;
$function$;
