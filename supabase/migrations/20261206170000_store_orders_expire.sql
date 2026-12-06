-- Store purchase orders that were never paid no longer stay "awaiting payment" for ever: like abandoned
-- top-ups, they expire after 24 hours. An order with a gateway payment still pending (e.g. a transaction
-- number under review) waits for that payment; once the payment expires too, the order expires on the next run.
-- A payment that completes later still lands in the store wallet (confirm_topup), so no money is lost.

ALTER TABLE public.store_orders DROP CONSTRAINT IF EXISTS store_orders_status_check;
ALTER TABLE public.store_orders ADD CONSTRAINT store_orders_status_check
  CHECK (status = ANY (ARRAY['pending_payment', 'paid', 'delivered', 'refunded', 'expired']));

CREATE OR REPLACE FUNCTION public.expire_abandoned_store_orders()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE n integer;
BEGIN
  UPDATE public.store_orders o
     SET status = 'expired'
   WHERE o.status = 'pending_payment'
     AND o.created_at < now() - interval '24 hours'
     AND NOT EXISTS (SELECT 1 FROM public.payments p
                     WHERE p.pack_id = 'store-order:' || o.id::text AND p.status = 'pending');
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END;
$function$;
REVOKE EXECUTE ON FUNCTION public.expire_abandoned_store_orders() FROM PUBLIC, anon, authenticated;

-- Paying from the wallet on a checkout left open past the deadline reopens the order and completes it.
CREATE OR REPLACE FUNCTION public.store_pay_order(p_order_id uuid)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE o record;
BEGIN
  SELECT * INTO o FROM public.store_orders WHERE id = p_order_id AND user_id = auth.uid();
  IF NOT FOUND THEN RAISE EXCEPTION 'order not found'; END IF;
  IF o.status = 'expired' THEN
    UPDATE public.store_orders SET status = 'pending_payment' WHERE id = o.id;
    o.status := 'pending_payment';
  END IF;
  IF o.status = 'pending_payment' AND o.payment_method IS NULL THEN
    UPDATE public.store_orders
    SET payment_method = CASE WHEN o.price_egp = 0 AND o.coupon_code IS NOT NULL THEN 'coupon:' || o.coupon_code ELSE 'wallet' END
    WHERE id = o.id;
  END IF;
  RETURN public.store_fulfil_order(p_order_id);
END;
$function$;

DO $$ BEGIN PERFORM cron.unschedule('expire-abandoned-store-orders'); EXCEPTION WHEN OTHERS THEN NULL; END $$;
SELECT cron.schedule('expire-abandoned-store-orders', '19 * * * *', $c$ SELECT public.expire_abandoned_store_orders(); $c$);

-- Starting a gateway payment on a checkout left open past the deadline reopens the order too.
CREATE OR REPLACE FUNCTION public.set_payment_price()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_cur text; v_egp numeric; v_usd numeric; v_pkg record; v_order record; v_qty integer := 1; v_rate numeric;
BEGIN
  IF auth.uid() IS NULL OR public.is_admin() THEN RETURN NEW; END IF;

  NEW.status := 'pending';
  NEW.verified_at := NULL;
  v_cur := CASE WHEN upper(coalesce(NEW.currency, '')) = 'EGP' THEN 'EGP' ELSE 'USD' END;
  NEW.currency := v_cur;

  IF NEW.pack_id = 'store-topup' THEN
    NEW.quantity := 1;
    NEW.fx_rate := public.store_usd_rate();
    IF NEW.amount IS NULL OR NEW.amount <= 0
       OR (v_cur = 'USD' AND (NEW.amount < 1 OR NEW.amount > 1000))
       OR (v_cur = 'EGP' AND (NEW.amount < 10 OR NEW.amount > 50000)) THEN
      RAISE EXCEPTION 'INVALID_AMOUNT';
    END IF;
    RETURN NEW;
  ELSIF coalesce(NEW.pack_id, '') LIKE 'store-order:%' THEN
    NEW.quantity := 1;
    SELECT * INTO v_order FROM public.store_orders
    WHERE id::text = substring(NEW.pack_id from 13) AND user_id = auth.uid();
    IF FOUND AND v_order.status = 'expired' THEN
      UPDATE public.store_orders SET status = 'pending_payment' WHERE id = v_order.id;
      v_order.status := 'pending_payment';
    END IF;
    IF NOT FOUND OR v_order.status <> 'pending_payment' THEN RAISE EXCEPTION 'ORDER_NOT_PAYABLE'; END IF;
    v_egp := v_order.price_egp;
    IF v_egp IS NULL OR v_egp <= 0 THEN RAISE EXCEPTION 'NOTHING_TO_PAY'; END IF;
    v_rate := public.store_usd_rate();
    NEW.fx_rate := v_rate;
    NEW.amount := CASE WHEN v_cur = 'EGP' THEN round(v_egp) ELSE ceil(v_egp / v_rate * 100) / 100 END;
    RETURN NEW;
  ELSE
    NEW.fx_rate := NULL;
    SELECT * INTO v_pkg FROM public.slot_packages
    WHERE legacy_pack_id = NEW.pack_id OR id::text = NEW.pack_id
    ORDER BY (legacy_pack_id = NEW.pack_id) DESC LIMIT 1;
    IF NOT FOUND OR NOT v_pkg.is_active THEN RAISE EXCEPTION 'PACKAGE_NOT_AVAILABLE'; END IF;
    v_qty := least(10, greatest(1, coalesce(NEW.quantity, 1)));
    NEW.quantity := v_qty;
    v_egp := v_pkg.price_egp;
    v_usd := v_pkg.price_usd;
  END IF;

  IF v_egp IS NULL OR v_egp <= 0 THEN RAISE EXCEPTION 'NOTHING_TO_PAY'; END IF;
  NEW.amount := CASE WHEN v_cur = 'EGP' THEN round(v_egp)
                     ELSE coalesce(v_usd, ceil(v_egp / 50 * 10) / 10) END * v_qty;
  RETURN NEW;
END;
$function$;

-- Expired orders are not purchases in the popup statistics.
CREATE OR REPLACE FUNCTION public.admin_upsell_stats()
 RETURNS TABLE(kind text, product_id uuid, product_name text, shown bigint, clicked bigint, buyers bigint, orders bigint, revenue_egp numeric)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT e.kind, e.product_id, coalesce(p.name_en, p.name_ar, '—'),
         count(DISTINCT e.user_id) FILTER (WHERE e.event = 'shown'),
         count(DISTINCT e.user_id) FILTER (WHERE e.event = 'click'),
         count(DISTINCT o.user_id) FILTER (WHERE o.status NOT IN ('pending_payment', 'refunded', 'cancelled', 'expired')),
         count(DISTINCT o.id) FILTER (WHERE o.status NOT IN ('pending_payment', 'refunded', 'cancelled', 'expired')),
         coalesce(sum(o.price_egp) FILTER (WHERE o.status NOT IN ('pending_payment', 'refunded', 'cancelled', 'expired')), 0)
  FROM public.upsell_events e
  LEFT JOIN public.store_products p ON p.id = e.product_id
  LEFT JOIN public.store_orders o ON o.id = e.order_id AND e.event = 'order'
  WHERE public.has_permission('manage_store')
  GROUP BY e.kind, e.product_id, p.name_en, p.name_ar
  ORDER BY e.kind, 6 DESC;
$function$;
