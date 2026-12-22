-- Applied as orders_ai_highlights_not_eligible.
-- TurniScan answers ai_highlights_status = "not_eligible" when there is nothing to highlight (e.g. the real AI score is 0).
-- Saved here so the Generate button goes away instead of waiting forever.
alter table public.orders add column if not exists ai_highlights_not_eligible boolean not null default false;
create or replace function public.order_can_generate_highlights(o orders) returns boolean language sql stable as $function$
  SELECT o.status = 'completed' AND o.check_type <> 'sim_only'
     AND o.ai_report_url IS NOT NULL AND o.ai_highlights_url IS NULL
     AND o.external_order_id IS NOT NULL AND o.provider_deleted_at IS NULL AND o.purged_at IS NULL
     AND (o.ai_score IS NULL OR o.ai_score BETWEEN 1 AND 19)
     AND (o.word_count IS NULL OR o.word_count < 22000)
     AND NOT o.ai_highlights_not_eligible
$function$;
update public.orders set ai_highlights_not_eligible = true, ai_highlights = false where external_order_id = 'FL-6b29ba1bcc5a1';
