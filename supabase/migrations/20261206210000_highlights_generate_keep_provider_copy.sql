-- 1) Files are no longer removed from TurniScan 150 minutes after delivery. They are removed there only
--    when the customer deletes the file (manage-files "delete"); TurniScan itself purges after 24 hours.
--    Keeping the copy lets the AI Highlights report be generated later.
CREATE OR REPLACE FUNCTION public.orders_due_provider_delete()
 RETURNS TABLE(id uuid, external_order_id text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT o.id, o.external_order_id FROM orders o WHERE false;
$function$;

-- 2) AI Highlights on demand: the customer's "Generate" button (My Files), for any completed check whose
--    AI score is *% or 1-19%, under 22,000 words, while the file is still at TurniScan.
ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS ai_highlights_requested_at timestamptz;

CREATE OR REPLACE FUNCTION public.order_can_generate_highlights(o public.orders)
 RETURNS boolean LANGUAGE sql STABLE
AS $function$
  SELECT o.status = 'completed' AND o.check_type <> 'sim_only'
     AND o.ai_report_url IS NOT NULL AND o.ai_highlights_url IS NULL
     AND o.external_order_id IS NOT NULL AND o.provider_deleted_at IS NULL AND o.purged_at IS NULL
     AND (o.ai_score IS NULL OR o.ai_score BETWEEN 1 AND 19)
     AND (o.word_count IS NULL OR o.word_count < 22000)
$function$;

-- The sweep (every 15 minutes) keeps polling an asked-for report for 2 hours after it was asked for.
CREATE OR REPLACE FUNCTION public.orders_waiting_highlights()
 RETURNS TABLE(id uuid, external_order_id text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT o.id, o.external_order_id FROM orders o
  WHERE o.ai_highlights AND public.order_can_generate_highlights(o)
    AND o.ai_highlights_tries < 8
    AND coalesce(o.ai_highlights_requested_at, o.completed_at) > now() - interval '2 hours'
  ORDER BY o.completed_at LIMIT 20;
$function$;

-- My Files: can_gen_highlights (show "Generate") and hl_pending (asked for, being made).
CREATE OR REPLACE FUNCTION public.my_checked_files()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT COALESCE(jsonb_agg(to_jsonb(x) ORDER BY x.submitted_at DESC), '[]'::jsonb)
  FROM (
    SELECT o.id,
           o.display_id,
           o.file_name,
           o.check_type,
           o.status,
           o.submitted_at,
           o.sent_at,
           o.completed_at,
           o.similarity_score,
           o.ai_score,
           (o.report_url IS NOT NULL) AS has_sim_report,
           (o.ai_report_url IS NOT NULL) AS has_ai_report,
           (o.ai_highlights_url IS NOT NULL) AS has_ai_highlights,
           public.order_can_generate_highlights(o) AS can_gen_highlights,
           (public.order_can_generate_highlights(o) AND o.ai_highlights AND o.ai_highlights_tries < 8
             AND coalesce(o.ai_highlights_requested_at, o.completed_at) > now() - interval '2 hours') AS hl_pending,
           o.error_reason,
           o.word_count,
           o.doc_lang,
           o.source,
           o.custom_id,
           g.slot_type,
           p.name_ar,
           p.name_en
    FROM orders o
    LEFT JOIN LATERAL (
      SELECT u.grant_id FROM slot_usages u
      WHERE u.order_id = o.id AND u.user_id = o.user_id AND u.status = 'reserved'
      ORDER BY u.created_at LIMIT 1
    ) su ON true
    LEFT JOIN customer_slot_grants g ON g.id = su.grant_id
    LEFT JOIN slot_packages p ON p.id = g.package_id
    WHERE o.user_id = auth.uid() AND o.customer_deleted_at IS NULL
      AND (o.purged_at IS NULL OR EXISTS (SELECT 1 FROM tester_accounts t WHERE t.user_id = auth.uid()))
  ) x;
$function$;

-- For the edge function (service role): the same rule, by order id.
CREATE OR REPLACE FUNCTION public.order_can_generate_highlights_by_id(p_order_id uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT coalesce((SELECT public.order_can_generate_highlights(o) FROM public.orders o WHERE o.id = p_order_id), false)
$function$;
REVOKE EXECUTE ON FUNCTION public.order_can_generate_highlights_by_id(uuid) FROM PUBLIC, anon, authenticated;
