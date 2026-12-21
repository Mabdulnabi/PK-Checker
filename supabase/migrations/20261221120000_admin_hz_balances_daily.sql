-- AI Humanizer admin tab, rebuilt:
-- 1) admin_hz_balances: every current customer with a check package in the last 30 days (their humanizer
--    plan comes from it), a word pack or a run, with what each can still humanize: plan runs/words left,
--    word-pack words, checks (words_per_slot each) and the total. Same rules as hz_plan / hz_status.
-- 2) admin_hz_daily: runs per day (Cairo date) for the Runs card (today / week / month / year, any period).
-- Read only. The old admin_hz_customers / admin_hz_overview stay as they are.

create or replace function public.admin_hz_balances(p_search text default null)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare v_q text := nullif(trim(coalesce(p_search, '')), ''); v_num text; s hz_settings%rowtype;
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  select * into s from hz_settings where id = 1;
  v_num := nullif(regexp_replace(coalesce(v_q, ''), '^[Pp][Kk]', ''), '');
  return coalesce((select jsonb_agg(to_jsonb(x) order by x.unlimited desc, x.total_words desc nulls last, x.last_run desc nulls last) from (
    select y.*,
           (y.plan_runs_left is null and (y.plan->>'kind') = 'tier') as unlimited,
           case when y.plan_runs_left is null then null
                else y.plan_words_left + y.words_balance + y.slots_balance * s.words_per_slot end as total_words
      from (
        select u.user_id, p.pk_number, p.full_name, p.email,
               exists (select 1 from tester_accounts t where t.user_id = u.user_id) as tester,
               pl.plan,
               case when (pl.plan->>'runs_per_day') is null then null
                    else greatest(0, (pl.plan->>'runs_per_day')::int - coalesce((pl.plan->>'used_today')::int, 0)) end as plan_runs_left,
               case when (pl.plan->>'runs_per_day') is null then null
                    else greatest(0, (pl.plan->>'runs_per_day')::int - coalesce((pl.plan->>'used_today')::int, 0)) * coalesce((pl.plan->>'max_words')::int, 0) end as plan_words_left,
               hz_words_balance(u.user_id) as words_balance,
               (select min(expires_at) from hz_word_grants g where g.user_id = u.user_id and g.words_used < g.words_total and g.expires_at > now()) as next_expiry,
               (select coalesce(sum(greatest(0, g.slots_total - (select count(*) from slot_usages su where su.grant_id = g.id and su.status = 'reserved'))), 0)
                  from customer_slot_grants g where g.user_id = u.user_id and g.slot_type = 'plag_ai' and (g.expires_at is null or g.expires_at > now()))::int as slots_balance,
               (select count(*) from hz_runs r where r.user_id = u.user_id)::int as runs,
               (select count(*) from hz_runs r where r.user_id = u.user_id and r.status = 'failed')::int as failed,
               (select coalesce(sum(input_words), 0) from hz_runs r where r.user_id = u.user_id and r.status = 'done' and not r.refunded)::int as words_done,
               (select max(created_at) from hz_runs r where r.user_id = u.user_id) as last_run
          from (select user_id from customer_slot_grants where source in ('purchase', 'redeem', 'admin') and granted_at > now() - interval '30 days'
                union select user_id from hz_runs union select user_id from hz_word_grants) u
          cross join lateral (select hz_plan(u.user_id) as plan) pl
          left join users_profile_numbered p on p.user_id = u.user_id
         where v_q is null or p.pk_number::text = v_num or p.full_name ilike '%' || v_q || '%' or p.email ilike '%' || v_q || '%'
         limit 500) y) x), '[]'::jsonb);
end $$;

create or replace function public.admin_hz_daily()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('day', d, 'runs', n, 'done', done, 'failed', failed, 'words', words) order by d) from (
    select (created_at at time zone 'Africa/Cairo')::date d, count(*) n,
           count(*) filter (where status = 'done') done, count(*) filter (where status = 'failed') failed,
           coalesce(sum(input_words) filter (where status = 'done' and not refunded), 0) words
      from hz_runs group by 1) x), '[]'::jsonb);
end $$;

revoke all on function public.admin_hz_balances(text) from public, anon;
revoke all on function public.admin_hz_daily() from public, anon;
grant execute on function public.admin_hz_balances(text) to authenticated;
grant execute on function public.admin_hz_daily() to authenticated;
