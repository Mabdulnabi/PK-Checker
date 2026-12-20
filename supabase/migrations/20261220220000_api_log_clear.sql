-- "Clear log" button in the admin API tab. Nothing is deleted: the rows get cleared_at and the
-- log list stops showing them. The usage numbers and the customer page still count them, and the
-- existing 30-day prune job removes them on its usual schedule.
ALTER TABLE public.api_requests ADD COLUMN IF NOT EXISTS cleared_at timestamptz;

CREATE OR REPLACE FUNCTION public.admin_api_log_clear()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE n integer;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'NOT_ADMIN'; END IF;
  UPDATE public.api_requests SET cleared_at = now() WHERE cleared_at IS NULL;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION public.admin_api_log_clear() FROM public, anon;
GRANT EXECUTE ON FUNCTION public.admin_api_log_clear() TO authenticated;
