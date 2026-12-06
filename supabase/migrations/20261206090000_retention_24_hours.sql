-- Reports and the customer's original upload are kept 24 hours after the check finishes (was 48).
-- Applies to past orders too: the next hourly run (manage-files purge_due) removes everything older.
CREATE OR REPLACE FUNCTION public.orders_due_for_purge()
 RETURNS TABLE(id uuid)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT o.id
  FROM orders o
  WHERE o.purged_at IS NULL
    AND o.status IN ('completed', 'error', 'rejected', 'failed_invalid', 'cancelled')
    AND COALESCE(o.completed_at, o.updated_at) < now() - interval '24 hours'
  LIMIT 200;
$function$;
REVOKE EXECUTE ON FUNCTION public.orders_due_for_purge() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.orders_due_for_purge() TO service_role;
