-- Developer API, phase 3:
--  1) Signed webhooks: every account has a signing secret (whsec_...). Each delivery carries
--     X-PKChecker-Signature: t=<unix time>,v1=<HMAC-SHA256 of "<t>.<body>" with the secret>.
--  2) Retries: a delivery that did not get a 2xx answer is sent again every 15 minutes, 4 tries in all.
--  3) Admin: one overview of the accounts that use the API, and the webhooks that failed.
--  4) My Files: API orders are marked, with the customer's own custom_id.

ALTER TABLE public.api_webhooks ADD COLUMN IF NOT EXISTS signing_secret text;
ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS webhook_attempts smallint NOT NULL DEFAULT 0;

-- Saving a webhook URL also makes sure the account has a signing secret.
CREATE OR REPLACE FUNCTION public.set_api_webhook(p_url text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'extensions'
AS $$
DECLARE v text := nullif(trim(coalesce(p_url, '')), '');
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'NOT_SIGNED_IN'; END IF;
  IF NOT public.api_access_allowed(auth.uid()) THEN RAISE EXCEPTION 'API_NOT_AVAILABLE'; END IF;
  IF v IS NOT NULL AND (length(v) > 500 OR v !~* '^https://[a-z0-9.-]+(:[0-9]+)?(/[^\s]*)?$') THEN
    RAISE EXCEPTION 'INVALID_WEBHOOK_URL';
  END IF;
  INSERT INTO api_webhooks (user_id, webhook_url, signing_secret, updated_at)
  VALUES (auth.uid(), v, 'whsec_' || encode(gen_random_bytes(24), 'hex'), now())
  ON CONFLICT (user_id) DO UPDATE SET webhook_url = EXCLUDED.webhook_url,
    signing_secret = coalesce(api_webhooks.signing_secret, EXCLUDED.signing_secret), updated_at = now();
  RETURN v;
END;
$$;

-- The account's signing secret (made on first use). p_roll = true replaces it.
CREATE OR REPLACE FUNCTION public.api_webhook_secret(p_roll boolean DEFAULT false)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'extensions'
AS $$
DECLARE v text;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'NOT_SIGNED_IN'; END IF;
  IF NOT public.api_access_allowed(auth.uid()) THEN RAISE EXCEPTION 'API_NOT_AVAILABLE'; END IF;
  INSERT INTO api_webhooks (user_id, signing_secret, updated_at)
  VALUES (auth.uid(), 'whsec_' || encode(gen_random_bytes(24), 'hex'), now())
  ON CONFLICT (user_id) DO UPDATE SET
    signing_secret = CASE WHEN p_roll OR api_webhooks.signing_secret IS NULL THEN EXCLUDED.signing_secret ELSE api_webhooks.signing_secret END,
    updated_at = now()
  RETURNING signing_secret INTO v;
  RETURN v;
END;
$$;
REVOKE ALL ON FUNCTION public.api_webhook_secret(boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.api_webhook_secret(boolean) TO authenticated;

-- Deliveries to try again (no 2xx yet, fewer than 4 tries, last try 15+ minutes ago, within a day).
CREATE OR REPLACE FUNCTION public.orders_webhook_retry()
RETURNS TABLE(id uuid)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT o.id FROM orders o
  WHERE o.source = 'api' AND o.webhook_attempts BETWEEN 1 AND 3
    AND (o.webhook_status IS NULL OR o.webhook_status NOT BETWEEN 200 AND 299)
    AND o.webhook_sent_at < now() - interval '14 minutes'
    AND o.completed_at > now() - interval '24 hours'
  ORDER BY o.webhook_sent_at LIMIT 20;
$$;
REVOKE EXECUTE ON FUNCTION public.orders_webhook_retry() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.orders_webhook_retry() TO service_role;

SELECT cron.unschedule('fetch-ai-highlights') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'fetch-ai-highlights');
SELECT cron.schedule(
  'fetch-ai-highlights',
  '*/15 * * * *',
  $$ SELECT net.http_post(
       url := 'https://ixpgqhwausnfjphitsty.supabase.co/functions/v1/turnitin-webhook',
       headers := jsonb_build_object('Content-Type', 'application/json', 'x-internal-secret', public.get_internal_cron_secret()),
       body := '{"action": "highlights_sweep"}'::jsonb,
       timeout_milliseconds := 120000
     )
     WHERE EXISTS (SELECT 1 FROM public.orders_waiting_highlights())
        OR EXISTS (SELECT 1 FROM public.orders_due_provider_delete())
        OR EXISTS (SELECT 1 FROM public.orders_webhook_retry()); $$
);

-- Admin: every account that has (or had) an API key.
CREATE OR REPLACE FUNCTION public.admin_api_overview()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  RETURN coalesce((
    SELECT jsonb_agg(r ORDER BY r.last_used DESC NULLS LAST) FROM (
      SELECT u.user_id,
             p.pk_number, p.full_name, p.email,
             public.api_access_allowed(u.user_id) AS allowed,
             k.id AS key_id, k.key_prefix, k.created_at AS key_created,
             (SELECT max(last_used_at) FROM api_keys x WHERE x.user_id = u.user_id) AS last_used,
             (SELECT coalesce(sum(d.hits), 0) FROM api_usage_daily d JOIN api_keys x ON x.id = d.key_id WHERE x.user_id = u.user_id) AS total_calls,
             (SELECT coalesce(sum(d.hits), 0) FROM api_usage_daily d JOIN api_keys x ON x.id = d.key_id WHERE x.user_id = u.user_id AND d.day = current_date) AS today_calls,
             w.webhook_url,
             (SELECT count(*) FROM orders o WHERE o.user_id = u.user_id AND o.source = 'api' AND o.submitted_at > now() - interval '30 days') AS files_30d,
             (SELECT count(*) FROM orders o WHERE o.user_id = u.user_id AND o.source = 'api' AND o.webhook_attempts > 0
                AND (o.webhook_status IS NULL OR o.webhook_status NOT BETWEEN 200 AND 299) AND o.completed_at > now() - interval '7 days') AS failed_webhooks_7d
      FROM (SELECT DISTINCT user_id FROM api_keys) u
      LEFT JOIN users_profile_numbered p ON p.user_id = u.user_id
      LEFT JOIN LATERAL (SELECT id, key_prefix, created_at FROM api_keys WHERE user_id = u.user_id AND revoked_at IS NULL ORDER BY created_at DESC LIMIT 1) k ON true
      LEFT JOIN api_webhooks w ON w.user_id = u.user_id
    ) r), '[]'::jsonb);
END;
$$;
REVOKE ALL ON FUNCTION public.admin_api_overview() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_api_overview() TO authenticated;

-- Admin: webhook deliveries of the last 7 days that never got a 2xx answer.
CREATE OR REPLACE FUNCTION public.admin_api_failed_webhooks()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  RETURN coalesce((
    SELECT jsonb_agg(r ORDER BY r.webhook_sent_at DESC) FROM (
      SELECT o.display_id, o.custom_id, o.status, o.webhook_status, o.webhook_attempts, o.webhook_sent_at,
             coalesce(o.webhook_url, w.webhook_url) AS url, p.pk_number, p.full_name
      FROM orders o
      LEFT JOIN api_webhooks w ON w.user_id = o.user_id
      LEFT JOIN users_profile_numbered p ON p.user_id = o.user_id
      WHERE o.source = 'api' AND o.webhook_attempts > 0
        AND (o.webhook_status IS NULL OR o.webhook_status NOT BETWEEN 200 AND 299)
        AND o.completed_at > now() - interval '7 days'
      LIMIT 100) r), '[]'::jsonb);
END;
$$;
REVOKE ALL ON FUNCTION public.admin_api_failed_webhooks() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_api_failed_webhooks() TO authenticated;

-- My Files: mark API orders and show their custom_id.
DO $mig$
DECLARE d text;
BEGIN
  d := pg_get_functiondef('public.my_checked_files'::regproc);
  IF position('o.custom_id' in d) = 0 THEN
    d := replace(d, '           o.doc_lang,', '           o.doc_lang,
           o.source,
           o.custom_id,');
    IF position('o.custom_id' in d) = 0 THEN RAISE EXCEPTION 'my_checked_files: expected text not found'; END IF;
    EXECUTE d;
  END IF;
END
$mig$;
