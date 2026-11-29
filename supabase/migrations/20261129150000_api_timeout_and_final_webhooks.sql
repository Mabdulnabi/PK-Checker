-- Developer API:
--  1) A file sent through the API that still has no result 1 hour after it was sent to TurniScan is
--     asked about once more and, if still unfinished, failed with its check returned (timed_out_at).
--     A late result for such a file is ignored.
--  2) The customer's webhook is sent whoever finishes the order: the provider, the site's own status
--     check, an admin by hand, or the 1-hour limit. Any API order that reaches a final status gets
--     webhook_due_at; the 15-minute job delivers the ones not sent yet.
--  Only orders the API accepted (api_accepted_at) get webhooks: a file refused at submit time already
--  got its answer in the HTTP response.

ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS api_accepted_at timestamptz;
ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS webhook_due_at timestamptz;
ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS timed_out_at timestamptz;

CREATE OR REPLACE FUNCTION public.trg_api_webhook_due()
RETURNS trigger LANGUAGE plpgsql SET search_path = public
AS $$
BEGIN
  IF NEW.source = 'api'
     AND NEW.status IN ('completed', 'error', 'rejected', 'failed_invalid', 'cancelled')
     AND NEW.status IS DISTINCT FROM OLD.status THEN
    NEW.webhook_due_at := now();
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS trg_api_webhook_due ON public.orders;
CREATE TRIGGER trg_api_webhook_due BEFORE UPDATE OF status ON public.orders
  FOR EACH ROW EXECUTE FUNCTION public.trg_api_webhook_due();

-- Finished API orders whose webhook has not been sent at all yet (and that have an address to send to).
CREATE OR REPLACE FUNCTION public.orders_webhook_first()
RETURNS TABLE(id uuid)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT o.id FROM orders o
  LEFT JOIN api_webhooks w ON w.user_id = o.user_id
  WHERE o.source = 'api' AND o.api_accepted_at IS NOT NULL
    AND o.webhook_attempts = 0
    AND o.webhook_due_at < now() - interval '1 minute'
    AND o.webhook_due_at > now() - interval '24 hours'
    AND coalesce(o.webhook_url, w.webhook_url) IS NOT NULL
  ORDER BY o.webhook_due_at LIMIT 20;
$$;
REVOKE EXECUTE ON FUNCTION public.orders_webhook_first() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.orders_webhook_first() TO service_role;

-- API files at TurniScan for more than 1 hour without a result.
CREATE OR REPLACE FUNCTION public.orders_api_overdue()
RETURNS TABLE(id uuid, external_order_id text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT o.id, o.external_order_id FROM orders o
  WHERE o.source = 'api' AND o.status IN ('run', 'processing')
    AND o.timed_out_at IS NULL AND o.external_order_id IS NOT NULL
    AND coalesce(o.sent_at, o.submitted_at) < now() - interval '1 hour'
  ORDER BY o.submitted_at LIMIT 10;
$$;
REVOKE EXECUTE ON FUNCTION public.orders_api_overdue() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.orders_api_overdue() TO service_role;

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
        OR EXISTS (SELECT 1 FROM public.orders_webhook_retry())
        OR EXISTS (SELECT 1 FROM public.orders_webhook_first())
        OR EXISTS (SELECT 1 FROM public.orders_api_overdue()); $$
);
