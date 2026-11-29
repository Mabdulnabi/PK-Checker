-- Developer API, phase 2 (same shape as TurniScan's developer page):
--  * one production key per account, shown again with the eye icon (stored encrypted, server key below),
--    "Regenerate" replaces it;
--  * request counters (total and today);
--  * webhook: a URL saved on the account (or sent with each file) receives scan.completed / scan.failed;
--  * orders keep the per-file webhook URL and the delivery result.

-- Server-only encryption key for the API keys (no client role can read this table).
CREATE TABLE IF NOT EXISTS public.api_private (
  id integer PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  enc_key text NOT NULL
);
ALTER TABLE public.api_private ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.api_private FROM PUBLIC, anon, authenticated;
INSERT INTO public.api_private (id, enc_key) VALUES (1, encode(extensions.gen_random_bytes(32), 'hex'))
ON CONFLICT (id) DO NOTHING;

ALTER TABLE public.api_keys ADD COLUMN IF NOT EXISTS key_enc text;

-- A new key, encrypted copy kept so its owner can see it again. Older keys of the account are revoked.
CREATE OR REPLACE FUNCTION public.regenerate_api_key()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'extensions'
AS $$
DECLARE v_key text; v_id uuid; v_secret text;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'NOT_SIGNED_IN'; END IF;
  IF NOT public.api_access_allowed(auth.uid()) THEN RAISE EXCEPTION 'API_NOT_AVAILABLE'; END IF;
  SELECT enc_key INTO v_secret FROM api_private WHERE id = 1;
  UPDATE api_keys SET revoked_at = now() WHERE user_id = auth.uid() AND revoked_at IS NULL;
  v_key := 'pk_live_' || encode(gen_random_bytes(24), 'hex');
  INSERT INTO api_keys (user_id, name, key_hash, key_prefix, key_enc)
  VALUES (auth.uid(), 'Production key', encode(digest(v_key, 'sha256'), 'hex'), left(v_key, 14),
          armor(pgp_sym_encrypt(v_key, v_secret)))
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('id', v_id, 'key', v_key, 'prefix', left(v_key, 14));
END;
$$;
REVOKE ALL ON FUNCTION public.regenerate_api_key() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.regenerate_api_key() TO authenticated;

-- The account's current key, in full (owner only, for the eye icon).
CREATE OR REPLACE FUNCTION public.reveal_api_key()
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'extensions'
AS $$
DECLARE v_enc text; v_secret text;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'NOT_SIGNED_IN'; END IF;
  SELECT key_enc INTO v_enc FROM api_keys
   WHERE user_id = auth.uid() AND revoked_at IS NULL ORDER BY created_at DESC LIMIT 1;
  IF v_enc IS NULL THEN RETURN NULL; END IF;
  SELECT enc_key INTO v_secret FROM api_private WHERE id = 1;
  RETURN pgp_sym_decrypt(dearmor(v_enc), v_secret);
END;
$$;
REVOKE ALL ON FUNCTION public.reveal_api_key() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reveal_api_key() TO authenticated;

-- Requests per key and day (kept; api_rate only keeps the last hour).
CREATE TABLE IF NOT EXISTS public.api_usage_daily (
  key_id uuid NOT NULL REFERENCES public.api_keys(id) ON DELETE CASCADE,
  day    date NOT NULL,
  hits   integer NOT NULL DEFAULT 0,
  PRIMARY KEY (key_id, day)
);
ALTER TABLE public.api_usage_daily ENABLE ROW LEVEL SECURITY;   -- server only

CREATE OR REPLACE FUNCTION public.api_key_check(p_key text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'extensions'
AS $$
DECLARE v record; v_hits integer;
BEGIN
  SELECT id, user_id INTO v FROM api_keys
   WHERE key_hash = encode(digest(p_key, 'sha256'), 'hex') AND revoked_at IS NULL;
  IF NOT FOUND OR NOT public.api_access_allowed(v.user_id) THEN RETURN NULL; END IF;
  INSERT INTO api_rate (key_id, minute, hits) VALUES (v.id, date_trunc('minute', now()), 1)
  ON CONFLICT (key_id, minute) DO UPDATE SET hits = api_rate.hits + 1
  RETURNING hits INTO v_hits;
  INSERT INTO api_usage_daily (key_id, day, hits) VALUES (v.id, current_date, 1)
  ON CONFLICT (key_id, day) DO UPDATE SET hits = api_usage_daily.hits + 1;
  UPDATE api_keys SET last_used_at = now() WHERE id = v.id;
  DELETE FROM api_rate WHERE minute < now() - interval '1 hour';
  RETURN jsonb_build_object('key_id', v.id, 'user_id', v.user_id, 'rate', v_hits > 60);
END;
$$;
REVOKE ALL ON FUNCTION public.api_key_check(text) FROM PUBLIC, anon, authenticated;

-- Total calls and today's calls for the signed-in customer (all of their keys).
CREATE OR REPLACE FUNCTION public.api_stats()
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $$
  SELECT jsonb_build_object(
    'total', coalesce(sum(d.hits), 0)::bigint,
    'today', coalesce(sum(d.hits) FILTER (WHERE d.day = current_date), 0)::bigint)
  FROM api_usage_daily d JOIN api_keys k ON k.id = d.key_id
  WHERE k.user_id = auth.uid();
$$;
REVOKE ALL ON FUNCTION public.api_stats() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.api_stats() TO authenticated;

-- Account webhook URL.
CREATE TABLE IF NOT EXISTS public.api_webhooks (
  user_id     uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  webhook_url text,
  updated_at  timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.api_webhooks ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS api_webhooks_read_own ON public.api_webhooks;
CREATE POLICY api_webhooks_read_own ON public.api_webhooks
  FOR SELECT TO authenticated USING (user_id = auth.uid() OR public.is_admin());

CREATE OR REPLACE FUNCTION public.set_api_webhook(p_url text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE v text := nullif(trim(coalesce(p_url, '')), '');
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'NOT_SIGNED_IN'; END IF;
  IF NOT public.api_access_allowed(auth.uid()) THEN RAISE EXCEPTION 'API_NOT_AVAILABLE'; END IF;
  IF v IS NOT NULL AND (length(v) > 500 OR v !~* '^https://[a-z0-9.-]+(:[0-9]+)?(/[^\s]*)?$') THEN
    RAISE EXCEPTION 'INVALID_WEBHOOK_URL';
  END IF;
  INSERT INTO api_webhooks (user_id, webhook_url, updated_at) VALUES (auth.uid(), v, now())
  ON CONFLICT (user_id) DO UPDATE SET webhook_url = EXCLUDED.webhook_url, updated_at = now();
  RETURN v;
END;
$$;
REVOKE ALL ON FUNCTION public.set_api_webhook(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_api_webhook(text) TO authenticated;

-- Per-file webhook (webhook_url sent with the file) and the delivery result.
ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS webhook_url text;
ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS webhook_sent_at timestamptz;
ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS webhook_status integer;

-- Orders made from the site can never carry API fields (only pk-api, on the server, sets them).
CREATE OR REPLACE FUNCTION public.guard_customer_order_highlights()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.is_admin() THEN
    IF TG_OP = 'INSERT' THEN
      NEW.ai_highlights_url := NULL;
      NEW.ai_highlights_tries := 0;
      NEW.source := 'web';
      NEW.api_key_id := NULL;
      NEW.webhook_url := NULL;
      NEW.webhook_sent_at := NULL;
      NEW.webhook_status := NULL;
    ELSIF NEW.ai_highlights_url IS DISTINCT FROM OLD.ai_highlights_url
       OR NEW.ai_highlights_tries IS DISTINCT FROM OLD.ai_highlights_tries
       OR NEW.ai_highlights IS DISTINCT FROM OLD.ai_highlights THEN
      RAISE EXCEPTION 'NOT_ALLOWED: this order field is read-only for customers';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
