-- Bigger check packages (50 / 100 / 200 files) and an optional dollar price per package.
-- A package with price_usd is charged exactly that in USD (cards, crypto, PayPal); a package without it
-- keeps the old rule (price_egp / 50, rounded up to 0.10 USD), so the existing packages do not change.
-- The new packages are priced at the National Bank of Egypt rate of 29 Nov 2026 (1 USD = 54.67 EGP).

ALTER TABLE public.slot_packages ADD COLUMN IF NOT EXISTS price_usd numeric
  CHECK (price_usd IS NULL OR price_usd > 0);

INSERT INTO public.slot_packages (slot_type, slots, price_egp, price_usd, expiry_days, name_ar, name_en, is_active, sort_order, legacy_pack_id, provider_cost_usd)
SELECT v.* FROM (VALUES
  ('plag_ai', 50,  4400::numeric,  80.50::numeric,  20, 'باقة 50 فحص',  '50 checks',  true, 5, 'pack_50',  0.79::numeric),
  ('plag_ai', 100, 8500::numeric,  155.50::numeric, 30, 'باقة 100 فحص', '100 checks', true, 6, 'pack_100', 0.75::numeric),
  ('plag_ai', 200, 16000::numeric, 292.70::numeric, 30, 'باقة 200 فحص', '200 checks', true, 7, 'pack_200', 0.70::numeric)
) AS v(slot_type, slots, price_egp, price_usd, expiry_days, name_ar, name_en, is_active, sort_order, legacy_pack_id, provider_cost_usd)
WHERE NOT EXISTS (SELECT 1 FROM public.slot_packages s WHERE s.legacy_pack_id = v.legacy_pack_id);

CREATE OR REPLACE FUNCTION public.list_slot_packages()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'pack_key', COALESCE(sp.legacy_pack_id, sp.id::text),
           'legacy_pack_id', sp.legacy_pack_id,
           'slots', sp.slots,
           'price_egp', sp.price_egp,
           'price_usd', sp.price_usd,
           'expiry_days', sp.expiry_days,
           'name_ar', sp.name_ar,
           'name_en', sp.name_en
         ) ORDER BY sp.sort_order), '[]'::jsonb)
  FROM slot_packages sp
  WHERE sp.is_active
    AND sp.slot_type = 'plag_ai';
$function$;

-- The amount of a customer's payment is set here from the package (never from the browser).
CREATE OR REPLACE FUNCTION public.set_payment_price()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_cur text; v_egp numeric; v_usd numeric; v_pkg record; v_order record; v_qty integer := 1;
BEGIN
  IF auth.uid() IS NULL OR public.is_admin() THEN RETURN NEW; END IF;

  NEW.status := 'pending';
  NEW.verified_at := NULL;
  v_cur := CASE WHEN upper(coalesce(NEW.currency, '')) = 'EGP' THEN 'EGP' ELSE 'USD' END;
  NEW.currency := v_cur;

  IF NEW.pack_id = 'store-topup' THEN
    NEW.quantity := 1;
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
    IF NOT FOUND OR v_order.status <> 'pending_payment' THEN RAISE EXCEPTION 'ORDER_NOT_PAYABLE'; END IF;
    v_egp := v_order.price_egp;
  ELSE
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
