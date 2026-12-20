-- "Clear log" button on the admin dashboard's API credit log. Nothing is deleted: the rows get
-- cleared_at and the list stops showing them (on every device, not only in one browser).
ALTER TABLE public.api_credit_log ADD COLUMN IF NOT EXISTS cleared_at timestamptz;

CREATE OR REPLACE FUNCTION public.admin_api_credit_log_clear()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE n integer;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'NOT_ADMIN'; END IF;
  UPDATE public.api_credit_log SET cleared_at = now() WHERE cleared_at IS NULL;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION public.admin_api_credit_log_clear() FROM public, anon;
GRANT EXECUTE ON FUNCTION public.admin_api_credit_log_clear() TO authenticated;
