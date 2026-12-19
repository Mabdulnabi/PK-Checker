-- AI Humanizer: admin tab (runs sent to / back from TurniScan, each customer's words balance,
-- word-pack purchases, add / deduct words, refund a run, free-plan settings).
-- Every function checks is_admin().

create table if not exists public.hz_admin_adjustments (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  user_id uuid not null references auth.users(id) on delete cascade,
  admin_id uuid,
  action text not null check (action in ('add_words', 'deduct_words', 'refund_run', 'settings')),
  words int,
  run_id uuid,
  note text
);
alter table public.hz_admin_adjustments enable row level security;
create index if not exists hz_admin_adjustments_user on public.hz_admin_adjustments (user_id, created_at desc);

-- KPIs, runs per day (last 14 days, Cairo time), settings.
create or replace function public.admin_hz_overview()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_today date := (now() at time zone 'Africa/Cairo')::date; s hz_settings%rowtype;
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  select * into s from hz_settings where id = 1;
  return jsonb_build_object(
    'runs_today', (select count(*) from hz_runs where (created_at at time zone 'Africa/Cairo')::date = v_today),
    'runs_30d', (select count(*) from hz_runs where created_at > now() - interval '30 days'),
    'done_30d', (select count(*) from hz_runs where status = 'done' and created_at > now() - interval '30 days'),
    'failed_30d', (select count(*) from hz_runs where status = 'failed' and created_at > now() - interval '30 days'),
    'running', (select count(*) from hz_runs where status = 'running'),
    'words_30d', (select coalesce(sum(input_words), 0) from hz_runs where status = 'done' and created_at > now() - interval '30 days'),
    'users_30d', (select count(distinct user_id) from hz_runs where created_at > now() - interval '30 days'),
    'avg_secs_30d', (select round(avg(extract(epoch from finished_at - created_at))) from hz_runs where status = 'done' and finished_at is not null and created_at > now() - interval '30 days'),
    'sales_30d', (select coalesce(sum(p.price_egp), 0) from hz_word_grants g join hz_word_packs p on p.id = g.pack_id
                   where g.source = 'purchase' and g.granted_at > now() - interval '30 days'),
    'sales_count_30d', (select count(*) from hz_word_grants where source = 'purchase' and granted_at > now() - interval '30 days'),
    'words_outstanding', (select coalesce(sum(words_total - words_used), 0) from hz_word_grants where words_used < words_total and (expires_at is null or expires_at > now())),
    'by_charge', (select coalesce(jsonb_object_agg(charge_source, n), '{}'::jsonb) from
                   (select charge_source, count(*) n from hz_runs where created_at > now() - interval '30 days' and not refunded group by 1) x),
    'by_day', (select coalesce(jsonb_agg(jsonb_build_object('day', d::date, 'done', coalesce(done, 0), 'failed', coalesce(failed, 0)) order by d), '[]'::jsonb)
                from generate_series(v_today - 13, v_today, interval '1 day') d
                left join (select (created_at at time zone 'Africa/Cairo')::date dd,
                                  count(*) filter (where status = 'done') done, count(*) filter (where status = 'failed') failed
                             from hz_runs where created_at > now() - interval '15 days' group by 1) r on r.dd = d::date),
    'errors_30d', (select coalesce(jsonb_object_agg(coalesce(error_code, '?'), n), '{}'::jsonb) from
                   (select error_code, count(*) n from hz_runs where status = 'failed' and created_at > now() - interval '30 days' group by 1) x),
    'settings', jsonb_build_object('free_runs_per_day', s.free_runs_per_day, 'free_max_words', s.free_max_words,
                                   'words_per_slot', s.words_per_slot, 'max_words', s.max_words, 'is_public', s.is_public,
                                   'updated_at', s.updated_at),
    'testers', (select count(*) from tester_accounts));
end $$;

-- Runs list with filters. p_user can be a PK number (PK12 / 12), a name or an email part.
create or replace function public.admin_hz_runs(p_status text default null, p_kind text default null, p_charge text default null,
                                                p_search text default null, p_limit int default 50, p_offset int default 0)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_q text := nullif(trim(coalesce(p_search, '')), ''); v_num text;
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  v_num := nullif(regexp_replace(coalesce(v_q, ''), '^[Pp][Kk]', ''), '');
  return jsonb_build_object(
    'total', (select count(*) from hz_runs r left join users_profile_numbered p on p.user_id = r.user_id
               where (p_status is null or r.status = p_status) and (p_kind is null or r.kind = p_kind)
                 and (p_charge is null or r.charge_source = p_charge)
                 and (v_q is null or p.pk_number::text = v_num or p.full_name ilike '%' || v_q || '%' or p.email ilike '%' || v_q || '%'
                      or r.provider_id = v_q or r.id::text = v_q)),
    'rows', coalesce((select jsonb_agg(x order by x.created_at desc) from (
      select r.id, r.user_id, p.pk_number, p.full_name, p.email, r.kind, r.title, r.status, r.input_words, r.output_words,
             r.charge_source, r.plan_kind, r.slots_charged, r.refunded, r.hidden, r.provider_id, r.error_code,
             r.created_at, r.finished_at,
             (select coalesce(sum((c->>'words')::int), 0) from jsonb_array_elements(r.word_charges) c) as words_charged,
             left(regexp_replace(r.input_text, '\s+', ' ', 'g'), 120) as preview
        from hz_runs r left join users_profile_numbered p on p.user_id = r.user_id
       where (p_status is null or r.status = p_status) and (p_kind is null or r.kind = p_kind)
         and (p_charge is null or r.charge_source = p_charge)
         and (v_q is null or p.pk_number::text = v_num or p.full_name ilike '%' || v_q || '%' or p.email ilike '%' || v_q || '%'
              or r.provider_id = v_q or r.id::text = v_q)
       order by r.created_at desc
       limit least(greatest(coalesce(p_limit, 50), 1), 200) offset greatest(coalesce(p_offset, 0), 0)) x), '[]'::jsonb));
end $$;

-- One run in full (input and output text) for support.
create or replace function public.admin_hz_run(p_run uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  return (select to_jsonb(r) || jsonb_build_object('pk_number', p.pk_number, 'full_name', p.full_name, 'email', p.email)
            from hz_runs r left join users_profile_numbered p on p.user_id = r.user_id where r.id = p_run);
end $$;

-- Customers who used the humanizer or hold words: balance, plan, runs, purchases.
create or replace function public.admin_hz_customers(p_search text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_q text := nullif(trim(coalesce(p_search, '')), ''); v_num text;
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  v_num := nullif(regexp_replace(coalesce(v_q, ''), '^[Pp][Kk]', ''), '');
  return coalesce((select jsonb_agg(x order by x.last_run desc nulls last, x.words_balance desc) from (
    select u.user_id, p.pk_number, p.full_name, p.email,
           hz_words_balance(u.user_id) as words_balance,
           (select min(expires_at) from hz_word_grants g where g.user_id = u.user_id and g.words_used < g.words_total and g.expires_at > now()) as next_expiry,
           (select coalesce(sum(words_total), 0) from hz_word_grants g where g.user_id = u.user_id and g.source = 'purchase') as words_bought,
           (select coalesce(sum(pk.price_egp), 0) from hz_word_grants g join hz_word_packs pk on pk.id = g.pack_id
             where g.user_id = u.user_id and g.source = 'purchase') as spent_egp,
           (select count(*) from hz_runs r where r.user_id = u.user_id) as runs,
           (select count(*) from hz_runs r where r.user_id = u.user_id and r.status = 'failed') as failed,
           (select coalesce(sum(input_words), 0) from hz_runs r where r.user_id = u.user_id and r.status = 'done') as words_done,
           (select max(created_at) from hz_runs r where r.user_id = u.user_id) as last_run,
           hz_plan(u.user_id) as plan,
           exists (select 1 from tester_accounts t where t.user_id = u.user_id) as tester
      from (select user_id from hz_runs union select user_id from hz_word_grants) u
      left join users_profile_numbered p on p.user_id = u.user_id
     where v_q is null or p.pk_number::text = v_num or p.full_name ilike '%' || v_q || '%' or p.email ilike '%' || v_q || '%'
     limit 300) x), '[]'::jsonb);
end $$;

-- Find any customer (not only humanizer users) to add words to.
create or replace function public.admin_hz_find_user(p_search text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_q text := nullif(trim(coalesce(p_search, '')), ''); v_num text;
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  if v_q is null then return '[]'::jsonb; end if;
  v_num := nullif(regexp_replace(v_q, '^[Pp][Kk]', ''), '');
  return coalesce((select jsonb_agg(x) from (
    select p.user_id, p.pk_number, p.full_name, p.email, hz_words_balance(p.user_id) as words_balance
      from users_profile_numbered p
     where p.pk_number::text = v_num or p.full_name ilike '%' || v_q || '%' or p.email ilike '%' || v_q || '%'
     order by (p.pk_number::text = v_num) desc, p.pk_number limit 10) x), '[]'::jsonb);
end $$;

-- One customer: grants (purchases, admin, redeem), adjustments log, last runs.
create or replace function public.admin_hz_customer(p_user uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  return jsonb_build_object(
    'profile', (select to_jsonb(p) from (select user_id, pk_number, full_name, email from users_profile_numbered where user_id = p_user) p),
    'words_balance', hz_words_balance(p_user),
    'plan', hz_plan(p_user),
    'grants', coalesce((select jsonb_agg(jsonb_build_object('id', g.id, 'pack_id', g.pack_id, 'pack', pk.name_ar, 'price_egp', pk.price_egp,
                         'words_total', g.words_total, 'words_used', g.words_used, 'granted_at', g.granted_at, 'expires_at', g.expires_at,
                         'source', g.source, 'source_ref', g.source_ref) order by g.granted_at desc)
                        from hz_word_grants g left join hz_word_packs pk on pk.id = g.pack_id where g.user_id = p_user), '[]'::jsonb),
    'adjustments', coalesce((select jsonb_agg(jsonb_build_object('created_at', a.created_at, 'action', a.action, 'words', a.words,
                         'run_id', a.run_id, 'note', a.note, 'admin', coalesce(ad.name, ad.email)) order by a.created_at desc)
                        from hz_admin_adjustments a left join admins ad on ad.id = a.admin_id where a.user_id = p_user), '[]'::jsonb),
    'runs', coalesce((select jsonb_agg(x order by x.created_at desc) from (
                        select id, kind, title, status, input_words, charge_source, slots_charged, refunded, error_code, created_at, finished_at
                          from hz_runs where user_id = p_user order by created_at desc limit 30) x), '[]'::jsonb));
end $$;

-- All word grants (purchases from the wallet, admin additions, redeem codes).
create or replace function public.admin_hz_purchases(p_limit int default 200)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  return coalesce((select jsonb_agg(x order by x.granted_at desc) from (
    select g.id, g.user_id, p.pk_number, p.full_name, p.email, g.pack_id, pk.name_ar as pack, pk.price_egp,
           g.words_total, g.words_used, g.granted_at, g.expires_at, g.source, g.source_ref,
           (g.expires_at is not null and g.expires_at <= now()) as expired
      from hz_word_grants g
      left join users_profile_numbered p on p.user_id = g.user_id
      left join hz_word_packs pk on pk.id = g.pack_id
     order by g.granted_at desc limit least(greatest(coalesce(p_limit, 200), 1), 1000)) x), '[]'::jsonb);
end $$;

-- Add words (positive) or deduct words (negative) from a customer.
-- Adding creates a grant valid p_days days (default 30). Deducting takes from the grants that expire first.
create or replace function public.admin_hz_adjust_words(p_user uuid, p_words int, p_note text default null, p_days int default 30)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_need int; g record; v_take int; v_id uuid := gen_random_uuid();
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  if p_user is null or p_words is null or p_words = 0 then raise exception 'INVALID_WORDS'; end if;
  if abs(p_words) > 10000000 then raise exception 'INVALID_WORDS'; end if;
  if not exists (select 1 from auth.users where id = p_user) then raise exception 'USER_NOT_FOUND'; end if;
  if p_words > 0 then
    insert into hz_word_grants (id, user_id, pack_id, words_total, granted_at, expires_at, source, source_ref)
    values (v_id, p_user, null, p_words, now(),
            case when coalesce(p_days, 30) > 0 then now() + make_interval(days => coalesce(p_days, 30)) else null end,
            'admin', 'admin:' || v_id::text);
    insert into hz_admin_adjustments (user_id, admin_id, action, words, note) values (p_user, auth.uid(), 'add_words', p_words, nullif(trim(p_note), ''));
  else
    perform pg_advisory_xact_lock(hashtext('hz:' || p_user::text));
    v_need := -p_words;
    if hz_words_balance(p_user) < v_need then raise exception 'NOT_ENOUGH_WORDS'; end if;
    for g in select id, words_total - words_used as left_ from hz_word_grants
              where user_id = p_user and words_used < words_total and (expires_at is null or expires_at > now())
              order by expires_at asc nulls last, granted_at for update loop
      exit when v_need <= 0;
      v_take := least(g.left_, v_need);
      update hz_word_grants set words_used = words_used + v_take where id = g.id;
      v_need := v_need - v_take;
    end loop;
    insert into hz_admin_adjustments (user_id, admin_id, action, words, note) values (p_user, auth.uid(), 'deduct_words', -p_words, nullif(trim(p_note), ''));
  end if;
  return jsonb_build_object('ok', true, 'words_balance', hz_words_balance(p_user));
end $$;

-- Give back what a finished run took (words, slots, or the free run of the day). For a bad result.
create or replace function public.admin_hz_refund_run(p_run uuid, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r hz_runs%rowtype; c jsonb; k text;
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  select * into r from hz_runs where id = p_run for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  if r.status = 'running' then raise exception 'RUN_IN_PROGRESS'; end if;
  if r.refunded then raise exception 'ALREADY_REFUNDED'; end if;
  for c in select * from jsonb_array_elements(r.word_charges) loop
    update hz_word_grants set words_used = greatest(0, words_used - (c->>'words')::int) where id = (c->>'grant')::uuid;
  end loop;
  foreach k in array r.slot_keys loop perform release_slot(k); end loop;
  update hz_runs set refunded = true where id = p_run;
  insert into hz_admin_adjustments (user_id, admin_id, action, words, run_id, note)
  values (r.user_id, auth.uid(), 'refund_run', r.input_words, p_run, nullif(trim(p_note), ''));
  return jsonb_build_object('ok', true);
end $$;

-- Free-plan settings (the paid tier ladder stays in hz_plan).
create or replace function public.admin_hz_set_settings(p_free_runs int, p_free_words int)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  if p_free_runs is null or p_free_runs < 0 or p_free_runs > 100 then raise exception 'INVALID_RUNS'; end if;
  if p_free_words is null or p_free_words < 30 or p_free_words > 10000 then raise exception 'INVALID_WORDS'; end if;
  update hz_settings set free_runs_per_day = p_free_runs, free_max_words = p_free_words, updated_at = now() where id = 1;
  return jsonb_build_object('ok', true);
end $$;

revoke all on function public.admin_hz_overview() from public, anon;
revoke all on function public.admin_hz_runs(text, text, text, text, int, int) from public, anon;
revoke all on function public.admin_hz_run(uuid) from public, anon;
revoke all on function public.admin_hz_customers(text) from public, anon;
revoke all on function public.admin_hz_find_user(text) from public, anon;
revoke all on function public.admin_hz_customer(uuid) from public, anon;
revoke all on function public.admin_hz_purchases(int) from public, anon;
revoke all on function public.admin_hz_adjust_words(uuid, int, text, int) from public, anon;
revoke all on function public.admin_hz_refund_run(uuid, text) from public, anon;
revoke all on function public.admin_hz_set_settings(int, int) from public, anon;
grant execute on function public.admin_hz_overview(), public.admin_hz_runs(text, text, text, text, int, int), public.admin_hz_run(uuid),
  public.admin_hz_customers(text), public.admin_hz_find_user(text), public.admin_hz_customer(uuid), public.admin_hz_purchases(int),
  public.admin_hz_adjust_words(uuid, int, text, int), public.admin_hz_refund_run(uuid, text), public.admin_hz_set_settings(int, int)
  to authenticated;

-- Show the AI Humanizer tab to every signed-in customer (true) or to test accounts only (false).
create or replace function public.admin_hz_set_public(p_public boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  update hz_settings set is_public = coalesce(p_public, false), updated_at = now() where id = 1;
  return jsonb_build_object('ok', true, 'is_public', coalesce(p_public, false));
end $$;
revoke all on function public.admin_hz_set_public(boolean) from public, anon;
grant execute on function public.admin_hz_set_public(boolean) to authenticated;

-- 2026-12-19: launched for every signed-in customer (run once, the admin tab switch changes it later):
-- update public.hz_settings set is_public = true where id = 1;
