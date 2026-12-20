-- Texts approved: switch on the hourly store-subscription expiry notice (bell + push).
SELECT cron.unschedule('notify-store-expired') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'notify-store-expired');
SELECT cron.schedule('notify-store-expired', '23 * * * *', $$ SELECT public.notify_store_expired(); $$);
