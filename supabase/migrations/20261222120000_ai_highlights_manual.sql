-- Applied as ai_highlights_manual.
-- AI Highlights that TurniScan's API refuses ("not_eligible") but its own site can make: the order is marked for the
-- admin (ai_highlights_manual_at), the customer keeps seeing "Generating", and a 1-minute job pulls the report for 24 hours.
alter table public.orders add column if not exists ai_highlights_manual_at timestamptz;
update public.orders set ai_highlights_not_eligible = false where ai_highlights_not_eligible;

-- The button is no longer hidden by TurniScan's "not_eligible" (its site can still make the report).
create or replace function public.order_can_generate_highlights(o orders) returns boolean language sql stable as $function$
  SELECT o.status = 'completed' AND o.check_type <> 'sim_only'
     AND o.ai_report_url IS NOT NULL AND o.ai_highlights_url IS NULL
     AND o.external_order_id IS NOT NULL AND o.provider_deleted_at IS NULL AND o.purged_at IS NULL
     AND (o.ai_score IS NULL OR o.ai_score BETWEEN 1 AND 19)
     AND (o.word_count IS NULL OR o.word_count < 22000)
$function$;

-- Orders waiting for a manual report (made by the admin on TurniScan's site), for 24 hours.
create or replace function public.orders_manual_highlights() returns table(id uuid, external_order_id text)
language sql stable security definer set search_path to 'public' as $$
  SELECT o.id, o.external_order_id FROM orders o
  WHERE o.ai_highlights_manual_at > now() - interval '24 hours' AND public.order_can_generate_highlights(o)
  ORDER BY o.ai_highlights_manual_at LIMIT 30;
$$;
revoke execute on function public.orders_manual_highlights() from public, anon, authenticated;

-- My files: hl_pending ("Generating") is also true while a manual report is awaited
-- (patched in place: "... OR public.order_can_generate_highlights(o) AND o.ai_highlights_manual_at > now() - interval '24 hours'").

-- Every minute, only while a manual report is awaited.
select cron.schedule('highlights-manual-pull', '* * * * *', $c$
  SELECT net.http_post(
       url := 'https://ixpgqhwausnfjphitsty.supabase.co/functions/v1/turnitin-webhook',
       headers := jsonb_build_object('Content-Type', 'application/json', 'x-internal-secret', public.get_internal_cron_secret()),
       body := '{"action": "highlights_manual_sweep"}'::jsonb,
       timeout_milliseconds := 60000)
  WHERE EXISTS (SELECT 1 FROM public.orders_manual_highlights());
$c$);
