-- Public "checked files" counter shown next to the visitor counter. It starts at a set number (1109)
-- and from then on adds every check that completes (test accounts not counted).
CREATE TABLE IF NOT EXISTS public.site_files_counter (
  id int PRIMARY KEY CHECK (id = 1),
  base bigint NOT NULL,
  since timestamptz NOT NULL
);
ALTER TABLE public.site_files_counter ENABLE ROW LEVEL SECURITY;   -- read only through the functions below
INSERT INTO public.site_files_counter (id, base, since) VALUES (1, 1109, now()) ON CONFLICT (id) DO NOTHING;

CREATE INDEX IF NOT EXISTS orders_completed_at_idx ON public.orders (completed_at) WHERE status = 'completed';

CREATE OR REPLACE FUNCTION public.files_checked_count()
RETURNS bigint LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT c.base + (SELECT count(*) FROM public.orders o
                   WHERE o.status = 'completed' AND o.completed_at >= c.since
                     AND NOT EXISTS (SELECT 1 FROM public.tester_accounts t WHERE t.user_id = o.user_id))
  FROM public.site_files_counter c WHERE c.id = 1
$function$;

-- Both public counters in one call (the badges refresh them every few seconds).
CREATE OR REPLACE FUNCTION public.site_counters_get()
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT jsonb_build_object('visitors', public.visitor_count_get(), 'files', public.files_checked_count())
$function$;

REVOKE EXECUTE ON FUNCTION public.files_checked_count() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.site_counters_get() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.files_checked_count() TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.site_counters_get() TO anon, authenticated;
