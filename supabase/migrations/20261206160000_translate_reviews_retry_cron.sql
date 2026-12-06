-- Hourly retry for reviews whose automatic translation has not finished (e.g. Google rate-limited the first try).
do $$ begin perform cron.unschedule('translate-reviews-retry'); exception when others then null; end $$;
select cron.schedule('translate-reviews-retry', '35 * * * *', $c$
  select net.http_post(
    url := 'https://ixpgqhwausnfjphitsty.supabase.co/functions/v1/translate-review',
    headers := jsonb_build_object('Content-Type','application/json','x-internal-secret', public.get_internal_cron_secret()),
    body := '{"action":"backfill"}'::jsonb,
    timeout_milliseconds := 120000)
  where exists (select 1 from public.public_reviews where translated_at is null);
$c$);
