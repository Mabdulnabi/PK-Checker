-- AI Humanizer v2 (decided by the owner):
--  * Gift: every check package gives words_per_check (500) words per check, valid 30 days from the purchase, no carry-over.
--  * Every run takes its own word count from the balance (gift first, then word packs). No run limits.
--  * Checks are no longer turned into words.
--  * Free trial: one run, up to free_max_words (500), once per account.
--  * Word packs without expiry; unlimited packs (7 / 30 / 90 days) with a fair-use cap per day (Cairo date).
--  * Max 10,000 words per run (unchanged).
-- v2 runs for test accounts first; hz_settings.v2_live turns it on for everyone. Nothing is deleted:
-- the old packs stay in the table (v2 = false) and the old rules keep working until v2 is live.

alter table hz_settings add column if not exists words_per_check int not null default 500,
                        add column if not exists unlimited_daily_cap int not null default 50000,
                        add column if not exists v2_live boolean not null default false;

alter table hz_word_packs add column if not exists kind text not null default 'words',
                          add column if not exists unlimited_days int,
                          add column if not exists v2 boolean not null default false;
alter table hz_word_packs drop constraint if exists hz_word_packs_kind_check;
alter table hz_word_packs add constraint hz_word_packs_kind_check check (kind in ('words', 'unlimited'));
alter table hz_word_packs drop constraint if exists hz_word_packs_words_check;
alter table hz_word_packs add constraint hz_word_packs_words_check check (words > 0 or kind = 'unlimited');
alter table hz_word_packs drop constraint if exists hz_word_packs_unl_days_check;
alter table hz_word_packs add constraint hz_word_packs_unl_days_check check (kind = 'words' or unlimited_days > 0);

insert into hz_word_packs (id, words, price_egp, expiry_days, name_ar, name_en, tag, sort_order, is_active, kind, unlimited_days, v2) values
  ('hz2_10k', 10000, 99, null, 'باقة 10,000 كلمة', '10,000 words', null, 11, true, 'words', null, true),
  ('hz2_30k', 30000, 249, null, 'باقة 30,000 كلمة', '30,000 words', 'popular', 12, true, 'words', null, true),
  ('hz2_50k', 50000, 349, null, 'باقة 50,000 كلمة', '50,000 words', null, 13, true, 'words', null, true),
  ('hz2_unl_7d', 0, 179, null, 'غير محدود لمدة أسبوع', 'Unlimited for a week', null, 21, true, 'unlimited', 7, true),
  ('hz2_unl_30d', 0, 449, null, 'غير محدود لمدة شهر', 'Unlimited for a month', 'best', 22, true, 'unlimited', 30, true),
  ('hz2_unl_90d', 0, 999, null, 'غير محدود لمدة 3 شهور', 'Unlimited for 3 months', null, 23, true, 'unlimited', 90, true)
on conflict (id) do nothing;

alter table hz_word_grants drop constraint if exists hz_word_grants_source_check;
alter table hz_word_grants add constraint hz_word_grants_source_check check (source in ('purchase', 'admin', 'redeem', 'gift'));
alter table hz_runs drop constraint if exists hz_runs_charge_source_check;
alter table hz_runs add constraint hz_runs_charge_source_check check (charge_source in ('plan', 'words', 'slots', 'unlimited'));

create table if not exists hz_unlimited (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  pack_id text references hz_word_packs(id) on delete set null,
  days int not null,
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  price_egp numeric not null default 0,
  source text not null default 'purchase' check (source in ('purchase', 'admin')),
  source_ref text,
  created_at timestamptz not null default now());
create index if not exists hz_unlimited_user on hz_unlimited (user_id, ends_at);
alter table hz_unlimited enable row level security;
drop policy if exists hz_unl_own on hz_unlimited;
create policy hz_unl_own on hz_unlimited for select using (user_id = auth.uid());

-- v2 rules for this customer?
create or replace function public.hz_v2(p_user uuid) returns boolean
language sql stable security definer set search_path to 'public' as $$
  select coalesce((select v2_live from hz_settings where id = 1), false)
      or exists (select 1 from tester_accounts t where t.user_id = p_user);
$$;

-- Gift words only count under v2.
create or replace function public.hz_words_balance(p_user uuid) returns integer
language sql stable security definer set search_path to 'public' as $$
  select coalesce(sum(words_total - words_used), 0)::int from hz_word_grants
   where user_id = p_user and (expires_at is null or expires_at > now())
     and (source <> 'gift' or hz_v2(p_user));
$$;

-- Gift for every check package (purchase, code or admin grant).
create or replace function public.hz_gift_on_slots() returns trigger
language plpgsql security definer set search_path to 'public' as $$
declare v_wpc int;
begin
  if new.source in ('purchase', 'redeem', 'admin') and coalesce(new.slots_total, 0) > 0 then
    select words_per_check into v_wpc from hz_settings where id = 1;
    if coalesce(v_wpc, 0) > 0 then
      insert into hz_word_grants (user_id, words_total, granted_at, expires_at, source, source_ref)
      values (new.user_id, new.slots_total * v_wpc, coalesce(new.granted_at, now()), coalesce(new.granted_at, now()) + interval '30 days',
              'gift', 'slot_grant:' || new.id)
      on conflict (source, source_ref) do nothing;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists hz_gift_on_slots on customer_slot_grants;
create trigger hz_gift_on_slots after insert on customer_slot_grants for each row execute function hz_gift_on_slots();

-- Packages bought in the last 30 days get their gift now.
insert into hz_word_grants (user_id, words_total, granted_at, expires_at, source, source_ref)
select g.user_id, g.slots_total * s.words_per_check, g.granted_at, g.granted_at + interval '30 days', 'gift', 'slot_grant:' || g.id
  from customer_slot_grants g cross join hz_settings s
 where s.id = 1 and g.source in ('purchase', 'redeem', 'admin') and g.slots_total > 0 and g.granted_at > now() - interval '30 days'
on conflict (source, source_ref) do nothing;

-- What the customer can use under v2: unlimited pass (with today's cap) or the one free run.
create or replace function public.hz_plan_v2(p_user uuid) returns jsonb
language plpgsql stable security definer set search_path to 'public' as $$
declare s hz_settings%rowtype; v_until timestamptz; v_used_w int; v_free int; v_slots30 int;
begin
  select * into s from hz_settings where id = 1;
  select coalesce(sum(g.slots_total), 0) into v_slots30 from customer_slot_grants g
   where g.user_id = p_user and g.source in ('purchase', 'redeem', 'admin') and g.granted_at > now() - interval '30 days';
  select max(ends_at) into v_until from hz_unlimited where user_id = p_user and starts_at <= now() and ends_at > now();
  if v_until is not null then
    select coalesce(sum(input_words), 0) into v_used_w from hz_runs
     where user_id = p_user and charge_source = 'unlimited' and not refunded
       and (created_at at time zone 'Africa/Cairo')::date = (now() at time zone 'Africa/Cairo')::date;
    return jsonb_build_object('kind', 'unlimited', 'runs_per_day', null, 'used_today', 0,
      'max_words', least(s.max_words, greatest(0, s.unlimited_daily_cap - v_used_w)),
      'unlimited_until', (select max(ends_at) from hz_unlimited where user_id = p_user and ends_at > now()),
      'daily_cap', s.unlimited_daily_cap, 'cap_used', v_used_w, 'slots_30d', v_slots30, 'v2', true);
  end if;
  select count(*) into v_free from hz_runs r
   where r.user_id = p_user and r.charge_source = 'plan' and coalesce(r.plan_kind, 'free') = 'free' and not r.refunded;
  return jsonb_build_object('kind', 'free', 'runs_per_day', 1, 'used_today', least(v_free, 1),
    'max_words', least(s.free_max_words, s.max_words), 'slots_30d', v_slots30, 'scope', 'once', 'v2', true);
end $$;

create or replace function public.hz_status() returns jsonb
language plpgsql stable security definer set search_path to 'public' as $$
declare v_uid uuid := auth.uid(); s hz_settings%rowtype; v_slots int;
begin
  if v_uid is null then raise exception 'NOT_AUTHENTICATED'; end if;
  select * into s from hz_settings where id = 1;
  if hz_v2(v_uid) then
    return jsonb_build_object(
      'v2', true,
      'plan', hz_plan_v2(v_uid),
      'words_balance', hz_words_balance(v_uid),
      'gift_words', (select coalesce(sum(words_total - words_used), 0) from hz_word_grants where user_id = v_uid and source = 'gift' and expires_at > now()),
      'gift_next_expiry', (select min(expires_at) from hz_word_grants where user_id = v_uid and source = 'gift' and words_used < words_total and expires_at > now()),
      'pack_words', (select coalesce(sum(words_total - words_used), 0) from hz_word_grants where user_id = v_uid and source <> 'gift' and (expires_at is null or expires_at > now())),
      'words_next_expiry', (select min(expires_at) from hz_word_grants where user_id = v_uid and words_used < words_total and expires_at > now()),
      'slots_balance', 0,
      'words_per_slot', s.words_per_slot,
      'words_per_check', s.words_per_check,
      'daily_cap', s.unlimited_daily_cap,
      'max_words', s.max_words,
      'free_runs_per_day', 1,
      'free_max_words', s.free_max_words);
  end if;
  select coalesce(sum(greatest(0, g.slots_total - (select count(*) from slot_usages u where u.grant_id = g.id and u.status = 'reserved'))), 0)
    into v_slots from customer_slot_grants g
   where g.user_id = v_uid and g.slot_type = 'plag_ai' and (g.expires_at is null or g.expires_at > now());
  return jsonb_build_object(
    'plan', hz_plan(v_uid),
    'words_balance', hz_words_balance(v_uid),
    'words_next_expiry', (select min(expires_at) from hz_word_grants where user_id = v_uid and source <> 'gift' and words_used < words_total and expires_at > now()),
    'slots_balance', v_slots,
    'words_per_slot', s.words_per_slot,
    'max_words', s.max_words,
    'free_runs_per_day', s.free_runs_per_day,
    'free_max_words', s.free_max_words);
end $$;

create or replace function public.hz_start(p_user uuid, p_words integer, p_text text, p_kind text default 'text', p_title text default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare
  s hz_settings%rowtype; v_plan jsonb; v_run uuid := gen_random_uuid(); v_v2 boolean;
  v_need int; v_take int; v_charges jsonb := '[]'::jsonb; g record;
  v_slots_needed int; v_keys text[] := '{}'; i int; v_key text;
begin
  select * into s from hz_settings where id = 1;
  if p_words < 30 then return jsonb_build_object('error', 'TEXT_TOO_SHORT'); end if;
  if p_words > s.max_words then return jsonb_build_object('error', 'WORD_LIMIT_EXCEEDED', 'max_words', s.max_words); end if;
  perform pg_advisory_xact_lock(hashtext('hz:' || p_user::text));
  if exists (select 1 from hz_runs where user_id = p_user and status = 'running' and created_at > now() - interval '15 minutes') then
    return jsonb_build_object('error', 'RUN_IN_PROGRESS');
  end if;
  v_v2 := hz_v2(p_user);

  if v_v2 then
    v_plan := hz_plan_v2(p_user);
    if v_plan->>'kind' = 'unlimited' and p_words <= (v_plan->>'max_words')::int then
      insert into hz_runs (id, user_id, kind, title, input_text, input_words, charge_source, plan_kind)
      values (v_run, p_user, p_kind, p_title, p_text, p_words, 'unlimited', 'unlimited');
      return jsonb_build_object('run_id', v_run, 'charge', 'unlimited');
    end if;
    if v_plan->>'kind' = 'free' and (v_plan->>'used_today')::int < 1 and p_words <= (v_plan->>'max_words')::int then
      insert into hz_runs (id, user_id, kind, title, input_text, input_words, charge_source, plan_kind)
      values (v_run, p_user, p_kind, p_title, p_text, p_words, 'plan', 'free');
      return jsonb_build_object('run_id', v_run, 'charge', 'plan', 'plan_kind', 'free');
    end if;
  else
    v_plan := hz_plan(p_user);
    if p_words <= (v_plan->>'max_words')::int
       and ((v_plan->>'runs_per_day') is null or (v_plan->>'used_today')::int < (v_plan->>'runs_per_day')::int) then
      insert into hz_runs (id, user_id, kind, title, input_text, input_words, charge_source, plan_kind)
      values (v_run, p_user, p_kind, p_title, p_text, p_words, 'plan', v_plan->>'kind');
      return jsonb_build_object('run_id', v_run, 'charge', 'plan', 'plan_kind', v_plan->>'kind');
    end if;
  end if;

  if hz_words_balance(p_user) >= p_words then
    v_need := p_words;
    for g in select id, words_total - words_used as left_ from hz_word_grants
              where user_id = p_user and words_used < words_total and (expires_at is null or expires_at > now())
                and (source <> 'gift' or v_v2)
              order by expires_at asc nulls last, granted_at for update loop
      exit when v_need <= 0;
      v_take := least(v_need, g.left_);
      update hz_word_grants set words_used = words_used + v_take where id = g.id;
      v_charges := v_charges || jsonb_build_object('grant', g.id, 'words', v_take);
      v_need := v_need - v_take;
    end loop;
    insert into hz_runs (id, user_id, kind, title, input_text, input_words, charge_source, word_charges)
    values (v_run, p_user, p_kind, p_title, p_text, p_words, 'words', v_charges);
    return jsonb_build_object('run_id', v_run, 'charge', 'words', 'words', p_words);
  end if;

  if v_v2 then   -- checks are not turned into words any more
    return jsonb_build_object('error', case when v_plan->>'kind' = 'unlimited' then 'DAILY_CAP' else 'NO_BALANCE' end,
                              'plan', v_plan, 'words_balance', hz_words_balance(p_user));
  end if;

  v_slots_needed := ceil(p_words::numeric / s.words_per_slot)::int;
  begin
    for i in 1..v_slots_needed loop
      v_key := 'hz:' || v_run::text || ':' || i;
      perform reserve_slot(p_user, 'plag_ai', v_key, null, null);
      v_keys := v_keys || v_key;
    end loop;
  exception when others then
    return jsonb_build_object('error', 'NO_BALANCE', 'slots_needed', v_slots_needed, 'plan', v_plan,
                              'words_balance', hz_words_balance(p_user));
  end;
  insert into hz_runs (id, user_id, kind, title, input_text, input_words, charge_source, slot_keys, slots_charged)
  values (v_run, p_user, p_kind, p_title, p_text, p_words, 'slots', v_keys, v_slots_needed);
  return jsonb_build_object('run_id', v_run, 'charge', 'slots', 'slots', v_slots_needed);
end $$;

create or replace function public.hz_buy_pack(p_pack text) returns jsonb
language plpgsql security definer set search_path to 'public' as $$
declare
  v_uid uuid := auth.uid(); pk hz_word_packs%rowtype; v_bal numeric; v_tx bigint; v_grant uuid; v_from timestamptz; v_until timestamptz;
begin
  if v_uid is null then raise exception 'NOT_AUTHENTICATED'; end if;
  select * into pk from hz_word_packs where id = p_pack and is_active and v2 = hz_v2(v_uid);
  if not found then return jsonb_build_object('error', 'PACK_NOT_FOUND'); end if;
  insert into store_wallet (user_id, balance_egp) values (v_uid, 0) on conflict (user_id) do nothing;
  select balance_egp into v_bal from store_wallet where user_id = v_uid for update;
  if v_bal < pk.price_egp then
    return jsonb_build_object('error', 'INSUFFICIENT_BALANCE', 'balance_egp', v_bal, 'price_egp', pk.price_egp);
  end if;
  update store_wallet set balance_egp = balance_egp - pk.price_egp, updated_at = now() where user_id = v_uid;
  insert into store_wallet_tx (user_id, amount_egp, kind, note)
  values (v_uid, -pk.price_egp, 'purchase', 'AI Humanizer - ' || pk.name_en)
  returning id into v_tx;
  if pk.kind = 'unlimited' then
    -- A second pass starts when the current one ends.
    select greatest(now(), coalesce(max(ends_at), now())) into v_from from hz_unlimited where user_id = v_uid and ends_at > now();
    v_until := v_from + make_interval(days => pk.unlimited_days);
    insert into hz_unlimited (user_id, pack_id, days, starts_at, ends_at, price_egp, source, source_ref)
    values (v_uid, pk.id, pk.unlimited_days, v_from, v_until, pk.price_egp, 'purchase', 'wallet_tx:' || v_tx);
    return jsonb_build_object('ok', true, 'kind', 'unlimited', 'days', pk.unlimited_days, 'starts_at', v_from, 'until', v_until,
                              'balance_egp', v_bal - pk.price_egp);
  end if;
  insert into hz_word_grants (user_id, pack_id, words_total, granted_at, expires_at, source, source_ref)
  values (v_uid, pk.id, pk.words, now(),
          case when pk.expiry_days is null then null else now() + make_interval(days => pk.expiry_days) end,
          'purchase', 'wallet_tx:' || v_tx)
  returning id into v_grant;
  return jsonb_build_object('ok', true, 'kind', 'words', 'grant_id', v_grant, 'words', pk.words,
                            'balance_egp', v_bal - pk.price_egp, 'words_balance', hz_words_balance(v_uid));
end $$;

-- ---------- admin ----------
create or replace function public.admin_hz_set_v2(p_words_per_check int, p_daily_cap int, p_free_words int)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  if p_words_per_check is null or p_words_per_check < 0 or p_words_per_check > 10000 then raise exception 'INVALID_WORDS_PER_CHECK'; end if;
  if p_daily_cap is null or p_daily_cap < 1000 or p_daily_cap > 1000000 then raise exception 'INVALID_CAP'; end if;
  if p_free_words is null or p_free_words < 30 or p_free_words > 10000 then raise exception 'INVALID_WORDS'; end if;
  update hz_settings set words_per_check = p_words_per_check, unlimited_daily_cap = p_daily_cap, free_max_words = p_free_words, updated_at = now() where id = 1;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.admin_hz_set_v2_live(p_on boolean)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  update hz_settings set v2_live = coalesce(p_on, false), updated_at = now() where id = 1;
  return jsonb_build_object('ok', true);
end $$;

-- Balances under the v2 rules (gift, word packs, unlimited pass, free run).
create or replace function public.admin_hz_balances(p_search text default null)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare v_q text := nullif(trim(coalesce(p_search, '')), ''); v_num text;
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  v_num := nullif(regexp_replace(coalesce(v_q, ''), '^[Pp][Kk]', ''), '');
  return coalesce((select jsonb_agg(to_jsonb(x) order by (x.unlimited_until is not null) desc, x.total_words desc, x.last_run desc nulls last) from (
    select y.*, y.gift_words + y.pack_words as total_words from (
      select u.user_id, p.pk_number, p.full_name, p.email,
             exists (select 1 from tester_accounts t where t.user_id = u.user_id) as tester,
             (select coalesce(sum(g.slots_total), 0) from customer_slot_grants g
               where g.user_id = u.user_id and g.source in ('purchase', 'redeem', 'admin') and g.granted_at > now() - interval '30 days')::int as checks_30d,
             (select coalesce(sum(words_total - words_used), 0) from hz_word_grants w where w.user_id = u.user_id and w.source = 'gift' and w.expires_at > now())::int as gift_words,
             (select min(expires_at) from hz_word_grants w where w.user_id = u.user_id and w.source = 'gift' and w.words_used < w.words_total and w.expires_at > now()) as gift_next_expiry,
             (select coalesce(sum(words_total - words_used), 0) from hz_word_grants w where w.user_id = u.user_id and w.source <> 'gift' and (w.expires_at is null or w.expires_at > now()))::int as pack_words,
             (select max(ends_at) from hz_unlimited x where x.user_id = u.user_id and x.ends_at > now()) as unlimited_until,
             not exists (select 1 from hz_runs r where r.user_id = u.user_id and r.charge_source = 'plan' and coalesce(r.plan_kind, 'free') = 'free' and not r.refunded) as free_left,
             (select count(*) from hz_runs r where r.user_id = u.user_id)::int as runs,
             (select count(*) from hz_runs r where r.user_id = u.user_id and r.status = 'failed')::int as failed,
             (select coalesce(sum(input_words), 0) from hz_runs r where r.user_id = u.user_id and r.status = 'done' and not r.refunded)::int as words_done,
             (select max(created_at) from hz_runs r where r.user_id = u.user_id) as last_run
        from (select user_id from customer_slot_grants where source in ('purchase', 'redeem', 'admin') and granted_at > now() - interval '30 days'
              union select user_id from hz_runs union select user_id from hz_word_grants union select user_id from hz_unlimited) u
        left join users_profile_numbered p on p.user_id = u.user_id
       where v_q is null or p.pk_number::text = v_num or p.full_name ilike '%' || v_q || '%' or p.email ilike '%' || v_q || '%'
       limit 500) y) x), '[]'::jsonb);
end $$;

-- Purchases list: word grants (packs, gifts, admin, codes) and unlimited passes.
create or replace function public.admin_hz_purchases(p_limit integer default 200)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  return coalesce((select jsonb_agg(x order by x.granted_at desc) from (
    (select g.id, g.user_id, p.pk_number, p.full_name, p.email, g.pack_id, pk.name_ar as pack, pk.price_egp,
            g.words_total, g.words_used, g.granted_at, g.expires_at, g.source, g.source_ref,
            (g.expires_at is not null and g.expires_at <= now()) as expired, null::timestamptz as unlimited_until
       from hz_word_grants g
       left join users_profile_numbered p on p.user_id = g.user_id
       left join hz_word_packs pk on pk.id = g.pack_id
      order by g.granted_at desc limit least(greatest(coalesce(p_limit, 200), 1), 1000))
    union all
    (select u.id, u.user_id, p.pk_number, p.full_name, p.email, u.pack_id, pk.name_ar, u.price_egp,
            null, null, u.created_at, u.ends_at, 'unlimited', u.source_ref, u.ends_at <= now(), u.ends_at
       from hz_unlimited u
       left join users_profile_numbered p on p.user_id = u.user_id
       left join hz_word_packs pk on pk.id = u.pack_id
      order by u.created_at desc limit least(greatest(coalesce(p_limit, 200), 1), 1000))) x), '[]'::jsonb);
end $$;

revoke all on function public.hz_v2(uuid) from public, anon;
revoke all on function public.hz_plan_v2(uuid) from public, anon;
revoke all on function public.hz_gift_on_slots() from public, anon, authenticated;
revoke all on function public.admin_hz_set_v2(int, int, int) from public, anon;
revoke all on function public.admin_hz_set_v2_live(boolean) from public, anon;
grant execute on function public.admin_hz_set_v2(int, int, int) to authenticated;
grant execute on function public.admin_hz_set_v2_live(boolean) to authenticated;

-- Overview: unlimited passes count in sales.
do $$
declare d text;
begin
  select pg_get_functiondef('public.admin_hz_overview'::regproc) into d;
  if position('hz_unlimited' in d) = 0 then
    d := replace(d, $r$+ (select coalesce(sum(amount_egp), 0) from hz_admin_adjustments where amount_egp <> 0 and created_at > now() - interval '30 days'),$r$,
                    $r$+ (select coalesce(sum(amount_egp), 0) from hz_admin_adjustments where amount_egp <> 0 and created_at > now() - interval '30 days')
               + (select coalesce(sum(price_egp), 0) from hz_unlimited where source = 'purchase' and created_at > now() - interval '30 days'),$r$);
    d := replace(d, $r$'sales_count_30d', (select count(*) from hz_word_grants where source = 'purchase' and granted_at > now() - interval '30 days'),$r$,
                    $r$'sales_count_30d', (select count(*) from hz_word_grants where source = 'purchase' and granted_at > now() - interval '30 days')
                       + (select count(*) from hz_unlimited where source = 'purchase' and created_at > now() - interval '30 days'),$r$);
    execute d;
  end if;
end $$;
