-- My Files: orders whose files were deleted (purged after 24 hours) stay in the list for every customer,
-- as data only (name, order number, date, scores): purged = true, and the page shows them faded and
-- not clickable. Before, only tester accounts saw them. Everything else is unchanged.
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
           o.file_size,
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
             AND coalesce(o.ai_highlights_requested_at, o.completed_at) > now() - interval '2 hours'
             OR public.order_can_generate_highlights(o) AND o.ai_highlights_manual_at > now() - interval '24 hours') AS hl_pending,
           (o.status = 'completed' AND o.external_order_id IS NOT NULL AND o.purged_at IS NULL
             AND coalesce(o.sent_at, o.submitted_at) > now() - interval '24 hours') AS viewer_ok,
           (o.purged_at IS NOT NULL) AS purged,
           o.error_reason,
           o.word_count,
           o.provider_word_count,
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

  ) x;
$function$;
