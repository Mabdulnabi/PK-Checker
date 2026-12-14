-- A reference that is waiting for the sheet now expires after 1 hour (was 24 hours).
-- The hour counts from when the customer sent the reference (pending_ref_at), not from when
-- the payment row was created, because a payment row can be reused from an earlier attempt.

alter table public.payments add column if not exists pending_ref_at timestamptz;

create or replace function public.set_pending_ref_at()
returns trigger
language plpgsql set search_path to 'public'
as $$
begin
  if new.pending_ref is distinct from old.pending_ref and new.pending_ref is not null then
    new.pending_ref_at := now();
  end if;
  return new;
end;
$$;
drop trigger if exists trg_set_pending_ref_at on public.payments;
create trigger trg_set_pending_ref_at before update of pending_ref on public.payments
  for each row execute function public.set_pending_ref_at();

update public.payments set pending_ref_at = coalesce(updated_at, created_at)
 where pending_ref is not null and pending_ref_at is null;

create or replace function public.recheck_awaiting_refs()
returns void
language plpgsql security definer set search_path to 'public'
as $$
declare r record;
begin
  for r in
    update payments
       set status = 'expired', failure_reason = 'expired: reference not found after 1 hour', updated_at = now()
     where status = 'pending' and failure_reason = 'awaiting_ref'
       and coalesce(pending_ref_at, created_at) < now() - interval '1 hour'
    returning id, user_id, gateway, pending_ref
  loop
    perform log_payment_issue(r.id, r.user_id, r.gateway, r.pending_ref, 'Reference not found in the sheet after 1 hour (expired)');
  end loop;

  if exists (select 1 from payments where status = 'pending' and failure_reason = 'awaiting_ref') then
    perform net.http_post(
      url := 'https://ixpgqhwausnfjphitsty.supabase.co/functions/v1/verify-sms',
      headers := jsonb_build_object('Content-Type', 'application/json', 'x-internal-secret', public.get_internal_cron_secret()),
      body := '{"action": "recheck"}'::jsonb,
      timeout_milliseconds := 60000
    );
  end if;
end;
$$;
revoke all on function public.recheck_awaiting_refs() from public, anon, authenticated;
