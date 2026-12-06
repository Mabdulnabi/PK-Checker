-- Developer API Sandbox mode: the customer tests the connection to PK Checker. A Sandbox file is checked
-- by our API (key, fields, format, size) but is NEVER sent to TurniScan, uses no credit and is not stored:
-- only a small record is kept (api_sandbox_files) so status, download, highlights, delete and the webhook
-- answer like a real file, with fixed sample results and sample PDF reports. Sandbox files never become
-- orders, so they do not show in the customer's files or the admin's Orders.
-- Sandbox is on for a customer (switch on the Developer API page) or for one request (header X-Sandbox: 1).

-- The customer's switch.
CREATE TABLE IF NOT EXISTS public.api_customer_settings (
  user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  sandbox boolean NOT NULL DEFAULT false,
  updated_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.api_customer_settings ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Own api settings" ON public.api_customer_settings;
CREATE POLICY "Own api settings" ON public.api_customer_settings FOR SELECT USING (user_id = auth.uid());
DROP POLICY IF EXISTS "Admins read api settings" ON public.api_customer_settings;
CREATE POLICY "Admins read api settings" ON public.api_customer_settings FOR SELECT USING (public.is_admin());

CREATE OR REPLACE FUNCTION public.api_set_sandbox(p_on boolean)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  INSERT INTO api_customer_settings (user_id, sandbox) VALUES (auth.uid(), coalesce(p_on, false))
  ON CONFLICT (user_id) DO UPDATE SET sandbox = EXCLUDED.sandbox, updated_at = now();
  RETURN coalesce(p_on, false);
END;
$$;
REVOKE ALL ON FUNCTION public.api_set_sandbox(boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.api_set_sandbox(boolean) TO authenticated;

-- Sandbox files (kept 7 days). Read only by pk-api (service role) and admins.
CREATE TABLE IF NOT EXISTS public.api_sandbox_files (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  display_id text NOT NULL UNIQUE,
  user_id uuid NOT NULL,
  key_id uuid,
  file_name text NOT NULL,
  custom_id text,
  check_type text NOT NULL,
  word_count integer,
  options jsonb NOT NULL DEFAULT '{}'::jsonb,
  ai_highlights boolean NOT NULL DEFAULT false,
  highlights_requested_at timestamptz,
  webhook_url text,
  webhook_sent_at timestamptz,
  webhook_status integer,
  deleted_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS api_sandbox_files_user_idx ON public.api_sandbox_files (user_id, created_at DESC);
ALTER TABLE public.api_sandbox_files ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Admins read sandbox files" ON public.api_sandbox_files;
CREATE POLICY "Admins read sandbox files" ON public.api_sandbox_files FOR SELECT USING (public.is_admin());
SELECT cron.schedule('prune-api-sandbox-files', '47 2 * * *', $$DELETE FROM public.api_sandbox_files WHERE created_at < now() - interval '7 days'$$);

-- The request log marks Sandbox requests (admin Dev API tab).
ALTER TABLE public.api_requests ADD COLUMN IF NOT EXISTS sandbox boolean NOT NULL DEFAULT false;

-- The key check also says whether the customer's Sandbox switch is on.
CREATE OR REPLACE FUNCTION public.api_key_check(p_key text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'extensions'
AS $function$
DECLARE v record; v_hits integer; v_limit integer; v_sandbox boolean;
BEGIN
  SELECT id, user_id, paused_at INTO v FROM api_keys
   WHERE key_hash = encode(digest(p_key, 'sha256'), 'hex') AND revoked_at IS NULL;
  IF NOT FOUND OR NOT public.api_access_allowed(v.user_id) THEN RETURN NULL; END IF;
  IF v.paused_at IS NOT NULL THEN
    RETURN jsonb_build_object('key_id', v.id, 'user_id', v.user_id, 'paused', true);
  END IF;
  v_limit := coalesce((SELECT per_minute FROM api_limits WHERE user_id = v.user_id), 60);
  v_sandbox := coalesce((SELECT sandbox FROM api_customer_settings WHERE user_id = v.user_id), false);
  INSERT INTO api_rate (key_id, minute, hits) VALUES (v.id, date_trunc('minute', now()), 1)
  ON CONFLICT (key_id, minute) DO UPDATE SET hits = api_rate.hits + 1
  RETURNING hits INTO v_hits;
  INSERT INTO api_usage_daily (key_id, day, hits) VALUES (v.id, current_date, 1)
  ON CONFLICT (key_id, day) DO UPDATE SET hits = api_usage_daily.hits + 1;
  UPDATE api_keys SET last_used_at = now() WHERE id = v.id;
  DELETE FROM api_rate WHERE minute < now() - interval '1 hour';
  RETURN jsonb_build_object('key_id', v.id, 'user_id', v.user_id, 'rate', v_hits > v_limit, 'limit', v_limit, 'sandbox', v_sandbox);
END;
$function$;
REVOKE ALL ON FUNCTION public.api_key_check(text) FROM PUBLIC, anon, authenticated;
