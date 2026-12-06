-- AI Highlights is open to all customers: TurniScan makes it for completed checks whose AI score is *%
-- (stored as null) or 1-19%, under 22,000 words. The sweep keeps asking for it (POST /v1/scan/highlights)
-- and polling until it is there (8 tries, every 15 minutes).
CREATE OR REPLACE FUNCTION public.orders_waiting_highlights()
 RETURNS TABLE(id uuid, external_order_id text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT o.id, o.external_order_id FROM orders o
  WHERE o.ai_highlights AND o.status = 'completed' AND o.ai_highlights_url IS NULL
    AND o.purged_at IS NULL AND o.external_order_id IS NOT NULL AND o.check_type <> 'sim_only'
    AND o.ai_highlights_tries < 8 AND (o.ai_score IS NULL OR o.ai_score BETWEEN 1 AND 19)
    AND o.completed_at > now() - interval '47 hours'
  ORDER BY o.completed_at LIMIT 20;
$function$;

-- Sandbox mode for test accounts (admin switch, off by default): files from accounts in tester_accounts
-- are sent to TurniScan with X-Sandbox: 1, so tests use no TurniScan credit. Customers are never affected.
ALTER TABLE public.check_settings ADD COLUMN IF NOT EXISTS sandbox_testers boolean NOT NULL DEFAULT false;
