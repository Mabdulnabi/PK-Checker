-- Store (Academic Tools) prices in USD follow today's dollar rate instead of a fixed 1 USD = 50 EGP.
-- Check packages keep their own pricing (unchanged).
--  * fx_rates: the latest USD -> EGP rate, fetched by the server once a day (pg_cron + pg_net) from
--    open.er-api.com (free, no key). Readable by everyone (the site shows it).
--  * A store payment records the rate it was priced at (payments.fx_rate); the wallet is credited with
--    that same rate when it is confirmed, so a rate change in between never changes what was agreed.
--  * If no rate was ever fetched, 50 is used (the previous fixed rate).

CREATE TABLE IF NOT EXISTS public.fx_rates (
  code text PRIMARY KEY,
  rate numeric NOT NULL CHECK (rate > 0),
  fetched_at timestamptz NOT NULL DEFAULT now(),
  source text
);
ALTER TABLE public.fx_rates ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Anyone reads fx rates" ON public.fx_rates;
CREATE POLICY "Anyone reads fx rates" ON public.fx_rates FOR SELECT USING (true);
GRANT SELECT ON public.fx_rates TO anon, authenticated;

-- Pending web requests for the rate (pg_net answers later).
CREATE TABLE IF NOT EXISTS public.fx_requests (
  request_id bigint PRIMARY KEY,
  sent_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.fx_requests ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.store_usd_rate()
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $$ SELECT coalesce((SELECT rate FROM public.fx_rates WHERE code = 'USD_EGP'), 50); $$;
GRANT EXECUTE ON FUNCTION public.store_usd_rate() TO anon, authenticated;

-- Runs every hour: reads answers that arrived, then asks again when the stored rate is older than 20 hours.
CREATE OR REPLACE FUNCTION public.fx_tick()
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'extensions'
AS $$
DECLARE q record; r record; v numeric; prev numeric;
BEGIN
  FOR q IN SELECT * FROM public.fx_requests ORDER BY sent_at LOOP
    SELECT * INTO r FROM net._http_response WHERE id = q.request_id;
    IF NOT FOUND THEN
      IF q.sent_at < now() - interval '1 hour' THEN DELETE FROM public.fx_requests WHERE request_id = q.request_id; END IF;
      CONTINUE;
    END IF;
    DELETE FROM public.fx_requests WHERE request_id = q.request_id;
    IF r.status_code = 200 THEN
      BEGIN
        IF (r.content::jsonb)->>'result' = 'success' THEN
          v := ((r.content::jsonb)->'rates'->>'EGP')::numeric;
          SELECT rate INTO prev FROM public.fx_rates WHERE code = 'USD_EGP';
          -- Sanity: a plausible rate, and no jump of more than 25% from the last one.
          IF v BETWEEN 5 AND 1000 AND (prev IS NULL OR abs(v - prev) / prev <= 0.25) THEN
            INSERT INTO public.fx_rates (code, rate, fetched_at, source) VALUES ('USD_EGP', round(v, 4), now(), 'open.er-api.com')
            ON CONFLICT (code) DO UPDATE SET rate = EXCLUDED.rate, fetched_at = EXCLUDED.fetched_at, source = EXCLUDED.source;
          END IF;
        END IF;
      EXCEPTION WHEN OTHERS THEN NULL;   -- a bad answer: keep the last rate
      END;
    END IF;
  END LOOP;
  IF NOT EXISTS (SELECT 1 FROM public.fx_rates WHERE code = 'USD_EGP' AND fetched_at > now() - interval '20 hours')
     AND NOT EXISTS (SELECT 1 FROM public.fx_requests WHERE sent_at > now() - interval '50 minutes') THEN
    INSERT INTO public.fx_requests (request_id)
    VALUES (net.http_get('https://open.er-api.com/v6/latest/USD', timeout_milliseconds := 15000));
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.fx_tick() FROM PUBLIC, anon, authenticated;

DO $$ BEGIN PERFORM cron.unschedule('fx-usd-egp'); EXCEPTION WHEN OTHERS THEN NULL; END $$;
SELECT cron.schedule('fx-usd-egp', '7 * * * *', 'SELECT public.fx_tick();');

-- Store payments remember their rate.
ALTER TABLE public.payments ADD COLUMN IF NOT EXISTS fx_rate numeric;

CREATE OR REPLACE FUNCTION public.set_payment_price()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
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
    IF NOT FOUND OR v_order.status <> 'pending_payment' THEN RAISE EXCEPTION 'ORDER_NOT_PAYABLE'; END IF;
    v_egp := v_order.price_egp;
    IF v_egp IS NULL OR v_egp <= 0 THEN RAISE EXCEPTION 'NOTHING_TO_PAY'; END IF;
    v_rate := public.store_usd_rate();
    NEW.fx_rate := v_rate;
    -- Today's rate, rounded up to the cent (the same as the price shown in the store).
    NEW.amount := CASE WHEN v_cur = 'EGP' THEN round(v_egp) ELSE ceil(v_egp / v_rate * 100) / 100 END;
    RETURN NEW;
  ELSE
    NEW.fx_rate := NULL;   -- check packages keep their own pricing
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

-- Wallet credit for a store payment: at the rate the payment was priced at.
DO $do$
DECLARE d text;
BEGIN
  d := pg_get_functiondef('public.confirm_topup(uuid,uuid,integer,text,text)'::regprocedure);
  IF position('round(v_pay.amount * 50, 2)' in d) = 0 THEN RAISE EXCEPTION 'confirm_topup: expected text not found'; END IF;
  d := replace(d, 'round(v_pay.amount * 50, 2)', 'round(v_pay.amount * coalesce(v_pay.fx_rate, public.store_usd_rate()), 2)');
  EXECUTE d;

  d := pg_get_functiondef('public.cpush_on_payment()'::regprocedure);
  IF position('round(NEW.amount * 50, 2)' in d) = 0 THEN RAISE EXCEPTION 'cpush_on_payment: expected text not found'; END IF;
  d := replace(d, 'round(NEW.amount * 50, 2)', 'round(NEW.amount * coalesce(NEW.fx_rate, public.store_usd_rate()), 2)');
  EXECUTE d;

  -- Sales report: store payments in USD at their own rate.
  d := pg_get_functiondef('public.admin_sales_ledger()'::regprocedure);
  IF position('COALESCE(sp.price_egp * coalesce(p.quantity, 1), p.amount * 50)' in d) = 0 THEN RAISE EXCEPTION 'admin_sales_ledger: expected text not found'; END IF;
  d := replace(d, 'COALESCE(sp.price_egp * coalesce(p.quantity, 1), p.amount * 50)', 'COALESCE(sp.price_egp * coalesce(p.quantity, 1), p.amount * coalesce(p.fx_rate, 50))');
  EXECUTE d;
END $do$;

-- First fetch right away.
SELECT public.fx_tick();
