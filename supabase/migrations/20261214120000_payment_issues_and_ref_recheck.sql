-- Payment problems for the admin, and automatic re-checking of InstaPay / Vodafone Cash references.
--
-- 1) payment_issues: every failed payment confirmation (an error the customer saw, a reference
--    that was not found in time, a wrong amount, ...) is saved here. Each new row sends the admin
--    a push notification and shows in the admin "Problem orders" list with the payment code and
--    the error text.
-- 2) A reference that is not in the Google Sheet yet no longer fails: the payment waits
--    (failure_reason = 'awaiting_ref', the reference in pending_ref) and verify-sms checks it
--    again every 10 seconds. It expires when no match is found in time (see 20261214140000_awaiting_ref_one_hour.sql).

alter table public.payments add column if not exists pending_ref text;

create table if not exists public.payment_issues (
  id uuid primary key default gen_random_uuid(),
  payment_id uuid references public.payments(id) on delete cascade,
  user_id uuid,
  gateway text,
  ref text,
  error text not null,
  created_at timestamptz not null default now(),
  resolved_at timestamptz,
  resolved_by uuid
);
create index if not exists payment_issues_open_idx on public.payment_issues (created_at desc) where resolved_at is null;
-- One open issue per payment and error text, so retries do not repeat the same notification.
create unique index if not exists payment_issues_open_uniq
  on public.payment_issues (payment_id, error) where resolved_at is null and payment_id is not null;

alter table public.payment_issues enable row level security;
drop policy if exists "Admins read payment issues" on public.payment_issues;
create policy "Admins read payment issues" on public.payment_issues for select using (public.is_admin());
drop policy if exists "Admins update payment issues" on public.payment_issues;
create policy "Admins update payment issues" on public.payment_issues for update using (public.is_admin()) with check (public.is_admin());

do $$ begin
  alter publication supabase_realtime add table public.payment_issues;
exception when others then null; end $$;

-- Saves one issue (used by the database and by verify-sms). Returns the new id, or null when the
-- same open issue already exists.
create or replace function public.log_payment_issue(p_payment_id uuid, p_user_id uuid, p_gateway text, p_ref text, p_error text)
returns uuid
language plpgsql security definer set search_path to 'public'
as $$
declare v_id uuid;
begin
  insert into payment_issues (payment_id, user_id, gateway, ref, error)
  values (p_payment_id, p_user_id, nullif(left(coalesce(p_gateway, ''), 60), ''), nullif(left(coalesce(p_ref, ''), 120), ''),
          left(coalesce(nullif(trim(p_error), ''), 'Unknown error'), 500))
  on conflict do nothing
  returning id into v_id;
  return v_id;
end;
$$;
revoke all on function public.log_payment_issue(uuid, uuid, text, text, text) from public, anon, authenticated;

-- Called by the customer's page when confirming a payment failed.
create or replace function public.report_payment_issue(p_payment_id uuid, p_gateway text, p_ref text, p_error text)
returns void
language plpgsql security definer set search_path to 'public'
as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'NOT_AUTHENTICATED'; end if;
  if p_payment_id is not null and not exists (select 1 from payments where id = p_payment_id and user_id = v_uid) then
    raise exception 'PAYMENT_NOT_FOUND';
  end if;
  -- At most 20 reports per customer per hour.
  if (select count(*) from payment_issues where user_id = v_uid and created_at > now() - interval '1 hour') >= 20 then
    return;
  end if;
  perform log_payment_issue(p_payment_id, v_uid, p_gateway, p_ref, p_error);
end;
$$;
revoke all on function public.report_payment_issue(uuid, text, text, text) from public, anon;
grant execute on function public.report_payment_issue(uuid, text, text, text) to authenticated;

-- Push notification to the admins for each new issue.
create or replace function public.push_on_payment_issue()
returns trigger
language plpgsql security definer set search_path to 'public'
as $$
declare v_code text := case when new.payment_id is null then 'PKC-?' else 'PKC-' || upper(left(replace(new.payment_id::text, '-', ''), 8)) end;
begin
  perform push_admins('⚠️ Payment confirmation failed', v_code || ' · ' || coalesce(new.gateway, '') || ' · ' || left(new.error, 120),
                      '/admin-dashboard.html', 'payissue-' || new.id::text);
  return new;
end;
$$;
drop trigger if exists trg_push_payment_issue on public.payment_issues;
create trigger trg_push_payment_issue after insert on public.payment_issues
  for each row execute function public.push_on_payment_issue();

-- Waiting references: expire after 24 hours, otherwise ask verify-sms to check them again.
create or replace function public.recheck_awaiting_refs()
returns void
language plpgsql security definer set search_path to 'public'
as $$
declare r record;
begin
  for r in
    update payments
       set status = 'expired', failure_reason = 'expired: reference not found after 24 hours', updated_at = now()
     where status = 'pending' and failure_reason = 'awaiting_ref' and created_at < now() - interval '24 hours'
    returning id, user_id, gateway, pending_ref
  loop
    perform log_payment_issue(r.id, r.user_id, r.gateway, r.pending_ref, 'Reference not found in the sheet after 24 hours (expired)');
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

-- Unpaid top-ups: a payment that is still waiting for its reference is handled by recheck_awaiting_refs.
create or replace function public.expire_abandoned_topups()
returns integer
language plpgsql security definer set search_path to 'public'
as $$
declare n integer;
begin
  update payments
     set status = 'expired', failure_reason = 'expired: no transaction number after 24 hours', updated_at = now()
   where status = 'pending'
     and coalesce(transaction_id, '') = ''
     and coalesce(failure_reason, '') <> 'awaiting_ref'
     and created_at < now() - interval '24 hours';
  get diagnostics n = row_count;
  delete from open_topups where updated_at < now() - interval '24 hours';
  return n;
end;
$$;

select cron.unschedule('recheck-awaiting-refs') where exists (select 1 from cron.job where jobname = 'recheck-awaiting-refs');
select cron.schedule('recheck-awaiting-refs', '10 seconds', $$ select public.recheck_awaiting_refs(); $$);
