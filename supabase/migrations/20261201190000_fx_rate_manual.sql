-- The store's dollar rate can be set by hand from the admin store settings. While a manual rate is set,
-- the daily fetch still records today's rate (auto_rate) but does not replace the manual one.
ALTER TABLE public.fx_rates ADD COLUMN IF NOT EXISTS manual boolean NOT NULL DEFAULT false;
ALTER TABLE public.fx_rates ADD COLUMN IF NOT EXISTS auto_rate numeric;
ALTER TABLE public.fx_rates ADD COLUMN IF NOT EXISTS auto_fetched_at timestamptz;
ALTER TABLE public.fx_rates ADD COLUMN IF NOT EXISTS updated_by uuid;
UPDATE public.fx_rates SET auto_rate = rate, auto_fetched_at = fetched_at WHERE auto_rate IS NULL AND NOT manual;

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
          SELECT coalesce(auto_rate, rate) INTO prev FROM public.fx_rates WHERE code = 'USD_EGP';
          -- Sanity: a plausible rate, and no jump of more than 25% from the last one fetched.
          IF v BETWEEN 5 AND 1000 AND (prev IS NULL OR abs(v - prev) / prev <= 0.25) THEN
            INSERT INTO public.fx_rates (code, rate, fetched_at, source, auto_rate, auto_fetched_at)
            VALUES ('USD_EGP', round(v, 4), now(), 'open.er-api.com', round(v, 4), now())
            ON CONFLICT (code) DO UPDATE SET
              auto_rate = EXCLUDED.auto_rate, auto_fetched_at = EXCLUDED.auto_fetched_at,
              rate = CASE WHEN fx_rates.manual THEN fx_rates.rate ELSE EXCLUDED.rate END,
              fetched_at = CASE WHEN fx_rates.manual THEN fx_rates.fetched_at ELSE EXCLUDED.fetched_at END,
              source = CASE WHEN fx_rates.manual THEN fx_rates.source ELSE EXCLUDED.source END;
          END IF;
        END IF;
      EXCEPTION WHEN OTHERS THEN NULL;   -- a bad answer: keep the last rate
      END;
    END IF;
  END LOOP;
  IF NOT EXISTS (SELECT 1 FROM public.fx_rates WHERE code = 'USD_EGP' AND auto_fetched_at > now() - interval '20 hours')
     AND NOT EXISTS (SELECT 1 FROM public.fx_requests WHERE sent_at > now() - interval '50 minutes') THEN
    INSERT INTO public.fx_requests (request_id)
    VALUES (net.http_get('https://open.er-api.com/v6/latest/USD', timeout_milliseconds := 15000));
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.fx_tick() FROM PUBLIC, anon, authenticated;

-- Admin: a manual rate, or NULL to go back to today's fetched rate.
CREATE OR REPLACE FUNCTION public.admin_set_store_usd_rate(p_rate numeric)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
BEGIN
  IF NOT public.has_permission('manage_store') THEN RAISE EXCEPTION 'not allowed'; END IF;
  IF p_rate IS NULL THEN
    UPDATE public.fx_rates SET manual = false, rate = coalesce(auto_rate, rate), fetched_at = coalesce(auto_fetched_at, fetched_at),
      source = 'open.er-api.com', updated_by = auth.uid() WHERE code = 'USD_EGP';
  ELSE
    IF p_rate < 5 OR p_rate > 1000 THEN RAISE EXCEPTION 'rate must be between 5 and 1000'; END IF;
    INSERT INTO public.fx_rates (code, rate, fetched_at, source, manual, updated_by)
    VALUES ('USD_EGP', round(p_rate, 4), now(), 'manual', true, auth.uid())
    ON CONFLICT (code) DO UPDATE SET rate = EXCLUDED.rate, fetched_at = EXCLUDED.fetched_at, source = 'manual',
      manual = true, updated_by = EXCLUDED.updated_by;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.admin_set_store_usd_rate(numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_set_store_usd_rate(numeric) TO authenticated;
