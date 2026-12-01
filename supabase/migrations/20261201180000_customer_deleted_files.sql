-- A file the customer deleted from My Files stays gone, also on testing accounts (which otherwise keep
-- seeing files whose reports were removed automatically after 48 hours).
ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS customer_deleted_at timestamptz;

DO $mig$
DECLARE d text;
BEGIN
  d := pg_get_functiondef('public.my_checked_files'::regproc);
  IF position('customer_deleted_at' in d) = 0 THEN
    IF position('    WHERE o.user_id = auth.uid()' in d) = 0 THEN RAISE EXCEPTION 'my_checked_files: expected text not found'; END IF;
    d := replace(d, '    WHERE o.user_id = auth.uid()', '    WHERE o.user_id = auth.uid() AND o.customer_deleted_at IS NULL');
    EXECUTE d;
  END IF;
END $mig$;
