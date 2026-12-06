-- The public "checked files" counter stands still while the service is down (check_settings.service_enabled
-- off, or the master service under maintenance): files that complete during an outage are never added, so
-- the number does not move during it nor jump when the service comes back.
CREATE OR REPLACE FUNCTION public.files_checked_count()
RETURNS bigint LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT c.base + (SELECT count(*) FROM public.orders o
                   WHERE o.status = 'completed' AND o.completed_at >= c.since
                     AND NOT EXISTS (SELECT 1 FROM public.tester_accounts t WHERE t.user_id = o.user_id)
                     AND NOT EXISTS (SELECT 1 FROM public.service_outages so
                                     WHERE o.completed_at >= so.started_at
                                       AND (so.ended_at IS NULL OR o.completed_at < so.ended_at)))
  FROM public.site_files_counter c WHERE c.id = 1
$function$;
