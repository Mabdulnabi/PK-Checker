-- Developer API, admin follow-up:
--  1. api_requests: one row per API request (who, which key, endpoint, answer code, time taken, error,
--     IP, file). Written by pk-api after it answers; kept 30 days. Admins read it.
--  2. Controls: a key can be paused (answers 403 until resumed) or revoked, and a customer can get their
--     own request limit (default 60 a minute).
--  3. admin_api_customer(): everything about one API customer, for their page in the admin Dev API tab.

CREATE TABLE IF NOT EXISTS public.api_requests (
  id bigserial PRIMARY KEY,
  at timestamptz NOT NULL DEFAULT now(),
  user_id uuid,
  key_id uuid,
  key_prefix text,
  method text,
  endpoint text,
  status int,
  ms int,
  error text,
  ip text,
  file_id text,
  custom_id text
);
CREATE INDEX IF NOT EXISTS api_requests_at_idx ON public.api_requests (at DESC);
CREATE INDEX IF NOT EXISTS api_requests_user_at_idx ON public.api_requests (user_id, at DESC);
ALTER TABLE public.api_requests ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Admins read api requests" ON public.api_requests;
CREATE POLICY "Admins read api requests" ON public.api_requests FOR SELECT USING (public.is_admin());

DO $$ BEGIN PERFORM cron.unschedule('prune-api-requests'); EXCEPTION WHEN OTHERS THEN NULL; END $$;
SELECT cron.schedule('prune-api-requests', '41 2 * * *', $$DELETE FROM public.api_requests WHERE at < now() - interval '30 days'$$);

-- Controls
ALTER TABLE public.api_keys ADD COLUMN IF NOT EXISTS paused_at timestamptz;
CREATE TABLE IF NOT EXISTS public.api_limits (
  user_id uuid PRIMARY KEY,
  per_minute int NOT NULL CHECK (per_minute BETWEEN 1 AND 1000),
  updated_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.api_limits ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Admins read api limits" ON public.api_limits;
CREATE POLICY "Admins read api limits" ON public.api_limits FOR SELECT USING (public.is_admin());

-- The key check: a paused key is reported as paused; the limit is the customer's own, else 60.
CREATE OR REPLACE FUNCTION public.api_key_check(p_key text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'extensions'
AS $function$
DECLARE v record; v_hits integer; v_limit integer;
BEGIN
  SELECT id, user_id, paused_at INTO v FROM api_keys
   WHERE key_hash = encode(digest(p_key, 'sha256'), 'hex') AND revoked_at IS NULL;
  IF NOT FOUND OR NOT public.api_access_allowed(v.user_id) THEN RETURN NULL; END IF;
  IF v.paused_at IS NOT NULL THEN
    RETURN jsonb_build_object('key_id', v.id, 'user_id', v.user_id, 'paused', true);
  END IF;
  v_limit := coalesce((SELECT per_minute FROM api_limits WHERE user_id = v.user_id), 60);
  INSERT INTO api_rate (key_id, minute, hits) VALUES (v.id, date_trunc('minute', now()), 1)
  ON CONFLICT (key_id, minute) DO UPDATE SET hits = api_rate.hits + 1
  RETURNING hits INTO v_hits;
  INSERT INTO api_usage_daily (key_id, day, hits) VALUES (v.id, current_date, 1)
  ON CONFLICT (key_id, day) DO UPDATE SET hits = api_usage_daily.hits + 1;
  UPDATE api_keys SET last_used_at = now() WHERE id = v.id;
  DELETE FROM api_rate WHERE minute < now() - interval '1 hour';
  RETURN jsonb_build_object('key_id', v.id, 'user_id', v.user_id, 'rate', v_hits > v_limit, 'limit', v_limit);
END;
$function$;

-- Admin: pause, resume or revoke a key.
CREATE OR REPLACE FUNCTION public.admin_api_key_action(p_key_id uuid, p_action text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  IF p_action = 'pause' THEN
    UPDATE api_keys SET paused_at = now() WHERE id = p_key_id AND revoked_at IS NULL AND paused_at IS NULL;
  ELSIF p_action = 'resume' THEN
    UPDATE api_keys SET paused_at = NULL WHERE id = p_key_id AND revoked_at IS NULL;
  ELSIF p_action = 'revoke' THEN
    UPDATE api_keys SET revoked_at = now() WHERE id = p_key_id AND revoked_at IS NULL;
  ELSE
    RAISE EXCEPTION 'unknown action';
  END IF;
  IF NOT FOUND THEN RAISE EXCEPTION 'key not found or already in that state'; END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.admin_api_key_action(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_api_key_action(uuid, text) TO authenticated;

-- Admin: a customer's own request limit (NULL = back to the standard 60 a minute).
CREATE OR REPLACE FUNCTION public.admin_api_set_limit(p_user uuid, p_per_minute int)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  IF p_per_minute IS NULL THEN
    DELETE FROM api_limits WHERE user_id = p_user;
  ELSE
    IF p_per_minute < 1 OR p_per_minute > 1000 THEN RAISE EXCEPTION 'limit must be 1-1000'; END IF;
    INSERT INTO api_limits (user_id, per_minute) VALUES (p_user, p_per_minute)
    ON CONFLICT (user_id) DO UPDATE SET per_minute = EXCLUDED.per_minute, updated_at = now();
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.admin_api_set_limit(uuid, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_api_set_limit(uuid, int) TO authenticated;

-- Admin: one API customer, for their page.
CREATE OR REPLACE FUNCTION public.admin_api_customer(p_user uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  RETURN jsonb_build_object(
    'profile', (SELECT jsonb_build_object('pk_number', p.pk_number, 'full_name', p.full_name, 'email', p.email)
                FROM users_profile_numbered p WHERE p.user_id = p_user),
    'limit', coalesce((SELECT per_minute FROM api_limits WHERE user_id = p_user), 60),
    'custom_limit', EXISTS (SELECT 1 FROM api_limits WHERE user_id = p_user),
    'webhook_url', (SELECT webhook_url FROM api_webhooks WHERE user_id = p_user),
    'balance', public.api_balance(p_user),
    'keys', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', k.id, 'prefix', k.key_prefix, 'name', k.name, 'created_at', k.created_at, 'last_used_at', k.last_used_at,
        'paused_at', k.paused_at, 'revoked_at', k.revoked_at,
        'last_ip', (SELECT r.ip FROM api_requests r WHERE r.key_id = k.id AND r.ip IS NOT NULL ORDER BY r.at DESC LIMIT 1),
        'calls', (SELECT coalesce(sum(d.hits), 0) FROM api_usage_daily d WHERE d.key_id = k.id))
        ORDER BY k.created_at DESC) FROM api_keys k WHERE k.user_id = p_user), '[]'::jsonb),
    -- Last 30 days, per day: requests that succeeded (2xx) and failed (4xx/5xx).
    'daily', coalesce((SELECT jsonb_agg(jsonb_build_object('day', d.day, 'ok', d.ok, 'fail', d.fail) ORDER BY d.day)
        FROM (SELECT g.day::date AS day,
                     count(r.id) FILTER (WHERE r.status < 400) AS ok,
                     count(r.id) FILTER (WHERE r.status >= 400) AS fail
              FROM generate_series(current_date - 29, current_date, interval '1 day') g(day)
              LEFT JOIN api_requests r ON r.user_id = p_user AND r.at >= g.day AND r.at < g.day + interval '1 day'
              GROUP BY g.day) d), '[]'::jsonb),
    'endpoints', coalesce((SELECT jsonb_agg(x ORDER BY x.n DESC) FROM (
        SELECT endpoint, count(*) AS n, count(*) FILTER (WHERE status >= 400) AS fail, round(avg(ms)) AS avg_ms
        FROM api_requests WHERE user_id = p_user AND at > now() - interval '30 days' GROUP BY endpoint) x), '[]'::jsonb),
    'files', coalesce((SELECT jsonb_agg(f ORDER BY f.submitted_at DESC) FROM (
        SELECT o.display_id, o.file_name, o.custom_id, o.status, o.check_type, o.submitted_at, o.completed_at,
               o.similarity_score, o.ai_score, o.webhook_status, o.webhook_attempts, o.webhook_sent_at
        FROM orders o WHERE o.user_id = p_user AND o.source = 'api' ORDER BY o.submitted_at DESC LIMIT 50) f), '[]'::jsonb)
  );
END;
$$;
REVOKE ALL ON FUNCTION public.admin_api_customer(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_api_customer(uuid) TO authenticated;
