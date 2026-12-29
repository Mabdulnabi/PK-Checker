-- Research Assistant (SciSpace API): points, packs bought from the store wallet, runs, and the
-- estimated SciSpace balance for the admin (the API has no balance endpoint).
-- Charging: the free trial grant first, then the packs expiring soonest. A failed run gives its points back.

create table if not exists public.rs_settings (
  id int primary key default 1 check (id = 1),
  is_public boolean not null default false,          -- off: test accounts only
  trial_points int not null default 0,  -- free trial off (owner decision); set it from the admin to turn it back on
  trial_days int not null default 30,
  usd_rate numeric not null default 55,              -- EGP per USD, for the admin's cost/margin figures
  low_balance_usd numeric not null default 10,       -- admin alert under this estimated balance
  updated_at timestamptz not null default now()
);
insert into public.rs_settings (id) values (1) on conflict do nothing;

create table if not exists public.rs_tools (
  id text primary key,
  points int not null check (points >= 0),
  is_active boolean not null default true,
  sort_order int not null default 0
);
insert into public.rs_tools (id, points, sort_order) values
  ('search', 2, 1), ('summary', 4, 2), ('compare', 8, 3), ('review', 70, 4), ('litreview', 100, 5), ('cite', 4, 6)
on conflict (id) do nothing;

create table if not exists public.rs_packs (
  id text primary key,
  points int not null check (points > 0),
  price_egp numeric not null check (price_egp >= 0),
  expiry_days int check (expiry_days is null or expiry_days > 0),
  name_ar text not null,
  name_en text not null,
  tag text,
  sort_order int not null default 0,
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);
insert into public.rs_packs (id, points, price_egp, expiry_days, name_ar, name_en, tag, sort_order) values
  ('rsp_60', 60, 99, 180, 'الباقة الأساسية', 'Basic', null, 1),
  ('rsp_200', 200, 279, 180, 'الباقة المتقدمة', 'Advanced', 'popular', 2),
  ('rsp_500', 500, 599, 180, 'الباقة الاحترافية', 'Professional', 'best', 3)
on conflict (id) do nothing;

create table if not exists public.rs_grants (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  pack_id text references public.rs_packs(id) on delete set null,
  points_total int not null check (points_total > 0),
  points_used int not null default 0 check (points_used >= 0),
  granted_at timestamptz not null default now(),
  expires_at timestamptz,
  source text not null check (source in ('trial', 'purchase', 'admin', 'redeem')),
  source_ref text not null,
  unique (source, source_ref),
  check (points_used <= points_total)
);
create index if not exists rs_grants_user on public.rs_grants (user_id, expires_at);

create table if not exists public.rs_runs (
  id uuid primary key default gen_random_uuid(),
  display_id text unique,
  user_id uuid not null references auth.users(id) on delete cascade,
  tool text not null references public.rs_tools(id),
  status text not null default 'running' check (status in ('running', 'done', 'failed')),
  title text,
  input jsonb not null default '{}'::jsonb,          -- query, file name, citation style, language
  points int not null default 0,
  charges jsonb not null default '[]'::jsonb,        -- [{grant, points}]
  refunded boolean not null default false,
  provider_task_id text,
  output_text text,
  output jsonb,                                      -- papers (search), citations, artifacts
  cost_usd numeric,
  error_code text,
  hidden boolean not null default false,
  created_at timestamptz not null default now(),
  finished_at timestamptz
);
create index if not exists rs_runs_user_created on public.rs_runs (user_id, created_at desc);
create index if not exists rs_runs_running on public.rs_runs (created_at) where status = 'running';

-- SciSpace balance book (admin): 'sync' = the real balance read from the SciSpace dashboard, 'topup' = money added after it.
create table if not exists public.rs_ledger (
  id bigserial primary key,
  kind text not null check (kind in ('sync', 'topup')),
  amount_usd numeric not null,
  note text,
  admin_id uuid,
  created_at timestamptz not null default now()
);

alter table public.rs_settings enable row level security;
alter table public.rs_tools enable row level security;
alter table public.rs_packs enable row level security;
alter table public.rs_grants enable row level security;
alter table public.rs_runs enable row level security;
alter table public.rs_ledger enable row level security;
drop policy if exists rs_settings_read on public.rs_settings;
create policy rs_settings_read on public.rs_settings for select to authenticated using (true);
drop policy if exists rs_tools_read on public.rs_tools;
create policy rs_tools_read on public.rs_tools for select to authenticated using (true);
drop policy if exists rs_packs_read on public.rs_packs;
create policy rs_packs_read on public.rs_packs for select to anon, authenticated using (is_active);
drop policy if exists rs_grants_own on public.rs_grants;
create policy rs_grants_own on public.rs_grants for select to authenticated using (user_id = auth.uid());

-- Run code: PKR-YYMMDD-N (UTC day), like the humanizer's PKH codes.
create or replace function public.rs_runs_display_id() returns trigger
language plpgsql security definer set search_path to 'public' as $$
declare v_day text := to_char(coalesce(new.created_at, now()) at time zone 'UTC', 'YYMMDD'); v_next int;
begin
  if new.display_id is not null then return new; end if;
  perform pg_advisory_xact_lock(hashtext('rs_display_id'));
  select coalesce(max(substring(r.display_id from '^PKR-' || v_day || '-([0-9]+)$')::int), 0) + 1 into v_next
    from rs_runs r where r.display_id like 'PKR-' || v_day || '-%';
  new.display_id := 'PKR-' || v_day || '-' || v_next;
  return new;
end $$;
drop trigger if exists set_rs_run_display_id on public.rs_runs;
create trigger set_rs_run_display_id before insert on public.rs_runs for each row execute function public.rs_runs_display_id();

create or replace function public.rs_points_balance(p_user uuid)
returns int language sql stable security definer set search_path = public as $$
  select coalesce(sum(points_total - points_used), 0)::int from rs_grants
   where user_id = p_user and (expires_at is null or expires_at > now());
$$;

-- What the customer sees: balance, plan kind, tools and prices. Gives the free trial once per account.
create or replace function public.rs_status()
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); s rs_settings%rowtype; v_kind text;
begin
  if v_uid is null then raise exception 'NOT_AUTHENTICATED'; end if;
  select * into s from rs_settings where id = 1;
  if s.trial_points > 0 and (s.is_public or exists (select 1 from tester_accounts where user_id = v_uid)) then
    insert into rs_grants (user_id, points_total, expires_at, source, source_ref)
    values (v_uid, s.trial_points, now() + make_interval(days => s.trial_days), 'trial', v_uid::text)
    on conflict (source, source_ref) do nothing;
  end if;
  -- Plan kind: the grant that will pay next (paid packs win over trial/gift when both are left).
  select case when bool_or(source = 'purchase') then 'paid' when bool_or(source in ('admin', 'redeem')) then 'gift'
              when bool_or(source = 'trial') then 'trial' else null end into v_kind
    from rs_grants where user_id = v_uid and points_used < points_total and (expires_at is null or expires_at > now());
  return jsonb_build_object(
    'points', rs_points_balance(v_uid),
    'kind', v_kind,
    'next_expiry', (select min(expires_at) from rs_grants where user_id = v_uid and points_used < points_total and expires_at > now()),
    'tools', (select coalesce(jsonb_object_agg(id, jsonb_build_object('points', points, 'on', is_active)), '{}'::jsonb) from rs_tools),
    'done', (select count(*) from rs_runs where user_id = v_uid and status = 'done'),
    'failed', (select count(*) from rs_runs where user_id = v_uid and status = 'failed'));
end $$;
revoke all on function public.rs_status() from public, anon;
grant execute on function public.rs_status() to authenticated;

-- Packs are paid from the store wallet, like the humanizer's word packs.
create or replace function public.rs_buy_pack(p_pack text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); pk rs_packs%rowtype; v_bal numeric; v_tx bigint; v_grant uuid;
begin
  if v_uid is null then raise exception 'NOT_AUTHENTICATED'; end if;
  select * into pk from rs_packs where id = p_pack and is_active;
  if not found then return jsonb_build_object('error', 'PACK_NOT_FOUND'); end if;
  insert into store_wallet (user_id, balance_egp) values (v_uid, 0) on conflict (user_id) do nothing;
  select balance_egp into v_bal from store_wallet where user_id = v_uid for update;
  if v_bal < pk.price_egp then
    return jsonb_build_object('error', 'INSUFFICIENT_BALANCE', 'balance_egp', v_bal, 'price_egp', pk.price_egp);
  end if;
  update store_wallet set balance_egp = balance_egp - pk.price_egp, updated_at = now() where user_id = v_uid;
  insert into store_wallet_tx (user_id, amount_egp, kind, note)
  values (v_uid, -pk.price_egp, 'purchase', 'Research Assistant - ' || pk.name_en || ' (' || pk.points || ' points)')
  returning id into v_tx;
  insert into rs_grants (user_id, pack_id, points_total, expires_at, source, source_ref)
  values (v_uid, pk.id, pk.points,
          case when pk.expiry_days is null then null else now() + make_interval(days => pk.expiry_days) end,
          'purchase', 'wallet_tx:' || v_tx)
  returning id into v_grant;
  return jsonb_build_object('ok', true, 'grant_id', v_grant, 'points', pk.points,
                            'balance_egp', v_bal - pk.price_egp, 'points_balance', rs_points_balance(v_uid));
end $$;
revoke all on function public.rs_buy_pack(text) from public, anon;
grant execute on function public.rs_buy_pack(text) to authenticated;

-- Takes the points and opens a run. Called by the research edge function only (service role).
create or replace function public.rs_start(p_user uuid, p_tool text, p_title text, p_input jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare t rs_tools%rowtype; v_run uuid := gen_random_uuid(); v_need int; v_take int; v_charges jsonb := '[]'::jsonb; g record;
begin
  select * into t from rs_tools where id = p_tool;
  if not found or not t.is_active then return jsonb_build_object('error', 'TOOL_OFF'); end if;
  perform pg_advisory_xact_lock(hashtext('rs:' || p_user::text));
  if (select count(*) from rs_runs where user_id = p_user and status = 'running' and created_at > now() - interval '60 minutes') >= 3 then
    return jsonb_build_object('error', 'RUN_IN_PROGRESS');
  end if;
  if rs_points_balance(p_user) < t.points then
    return jsonb_build_object('error', 'NO_BALANCE', 'points_needed', t.points, 'points', rs_points_balance(p_user));
  end if;
  v_need := t.points;
  for g in select id, points_total - points_used as left_ from rs_grants
            where user_id = p_user and points_used < points_total and (expires_at is null or expires_at > now())
            order by (source = 'purchase'), expires_at asc nulls last, granted_at for update loop
    exit when v_need <= 0;
    v_take := least(v_need, g.left_);
    update rs_grants set points_used = points_used + v_take where id = g.id;
    v_charges := v_charges || jsonb_build_object('grant', g.id, 'points', v_take);
    v_need := v_need - v_take;
  end loop;
  insert into rs_runs (id, user_id, tool, title, input, points, charges)
  values (v_run, p_user, p_tool, p_title, coalesce(p_input, '{}'::jsonb), t.points, v_charges);
  return jsonb_build_object('run_id', v_run, 'points', t.points);
end $$;

-- Closes a run (service role). A failure gives back the points it took.
create or replace function public.rs_finish(p_run uuid, p_ok boolean, p_text text, p_output jsonb, p_cost numeric, p_error text)
returns void language plpgsql security definer set search_path = public as $$
declare r rs_runs%rowtype; c jsonb;
begin
  select * into r from rs_runs where id = p_run for update;
  if not found or r.status <> 'running' then return; end if;
  if not p_ok then
    for c in select * from jsonb_array_elements(r.charges) loop
      update rs_grants set points_used = greatest(0, points_used - (c->>'points')::int) where id = (c->>'grant')::uuid;
    end loop;
  end if;
  update rs_runs set status = case when p_ok then 'done' else 'failed' end, refunded = not p_ok,
         output_text = p_text, output = p_output, cost_usd = coalesce(p_cost, cost_usd), error_code = p_error, finished_at = now()
   where id = p_run;
end $$;

create or replace function public.rs_set_task(p_run uuid, p_task text, p_input jsonb)
returns void language sql security definer set search_path = public as $$
  update rs_runs set provider_task_id = p_task, input = input || coalesce(p_input, '{}'::jsonb) where id = p_run;
$$;

revoke all on function public.rs_start(uuid, text, text, jsonb) from public, anon, authenticated;
revoke all on function public.rs_finish(uuid, boolean, text, jsonb, numeric, text) from public, anon, authenticated;
revoke all on function public.rs_set_task(uuid, text, jsonb) from public, anon, authenticated;
revoke all on function public.rs_points_balance(uuid) from public, anon, authenticated;

-- The customer's runs (without the long text) and one run in full.
create or replace function public.rs_my_runs(p_limit int default 30)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x order by x.created_at desc), '[]'::jsonb) from (
    select id, display_id, tool, status, title, points, refunded, error_code, created_at, finished_at,
           input->>'file_name' as file_name
      from rs_runs where user_id = auth.uid() and not hidden
     order by created_at desc limit least(greatest(coalesce(p_limit, 30), 1), 100)) x;
$$;
create or replace function public.rs_get_run(p_run uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select to_jsonb(x) from (
    select id, display_id, tool, status, title, input, points, refunded, error_code, output_text, output, created_at, finished_at
      from rs_runs where id = p_run and user_id = auth.uid()) x;
$$;
create or replace function public.rs_hide_run(p_run uuid)
returns void language sql security definer set search_path = public as $$
  update rs_runs set hidden = true where id = p_run and user_id = auth.uid() and status <> 'running';
$$;
revoke all on function public.rs_my_runs(int) from public, anon;
revoke all on function public.rs_get_run(uuid) from public, anon;
revoke all on function public.rs_hide_run(uuid) from public, anon;
grant execute on function public.rs_my_runs(int) to authenticated;
grant execute on function public.rs_get_run(uuid) to authenticated;
grant execute on function public.rs_hide_run(uuid) to authenticated;

-- ===== Admin =====
-- Estimated SciSpace balance = last 'sync' + top-ups after it - run costs after it.
create or replace function public.rs_est_balance()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_sync rs_ledger%rowtype; v_top numeric; v_cost numeric;
begin
  select * into v_sync from rs_ledger where kind = 'sync' order by created_at desc, id desc limit 1;
  select coalesce(sum(amount_usd), 0) into v_top from rs_ledger
   where kind = 'topup' and (v_sync.id is null or created_at > v_sync.created_at);
  select coalesce(sum(cost_usd), 0) into v_cost from rs_runs
   where cost_usd is not null and (v_sync.id is null or coalesce(finished_at, created_at) > v_sync.created_at);
  return jsonb_build_object('known', v_sync.id is not null, 'balance_usd', round(coalesce(v_sync.amount_usd, 0) + v_top - v_cost, 4),
                            'synced_at', v_sync.created_at, 'synced_usd', v_sync.amount_usd, 'topups_usd', v_top, 'spent_usd', round(v_cost, 4));
end $$;
revoke all on function public.rs_est_balance() from public, anon, authenticated;

create or replace function public.admin_rs_overview()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_today date := (now() at time zone 'Africa/Cairo')::date; s rs_settings%rowtype;
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  select * into s from rs_settings where id = 1;
  return jsonb_build_object(
    'balance', rs_est_balance(),
    'settings', to_jsonb(s),
    'tools', (select coalesce(jsonb_agg(to_jsonb(t) order by t.sort_order), '[]'::jsonb) from rs_tools t),
    'packs', (select coalesce(jsonb_agg(to_jsonb(p) order by p.sort_order), '[]'::jsonb) from rs_packs p),
    'ledger', (select coalesce(jsonb_agg(to_jsonb(l) order by l.created_at desc), '[]'::jsonb) from (select * from rs_ledger order by created_at desc limit 20) l),
    'spent_today', (select coalesce(sum(cost_usd), 0) from rs_runs where (created_at at time zone 'Africa/Cairo')::date = v_today),
    'spent_30d', (select coalesce(sum(cost_usd), 0) from rs_runs where created_at > now() - interval '30 days'),
    'runs_today', (select count(*) from rs_runs where (created_at at time zone 'Africa/Cairo')::date = v_today),
    'runs_30d', (select count(*) from rs_runs where created_at > now() - interval '30 days'),
    'failed_30d', (select count(*) from rs_runs where status = 'failed' and created_at > now() - interval '30 days'),
    'running', (select count(*) from rs_runs where status = 'running'),
    'sales_30d', (select coalesce(sum(p.price_egp), 0) from rs_grants g join rs_packs p on p.id = g.pack_id
                   where g.source = 'purchase' and g.granted_at > now() - interval '30 days'),
    'by_tool', (select coalesce(jsonb_object_agg(tool, jsonb_build_object('runs', n, 'avg_cost', avg_c, 'max_cost', max_c)), '{}'::jsonb) from
                 (select tool, count(*) n, round(avg(cost_usd), 4) avg_c, round(max(cost_usd), 4) max_c
                    from rs_runs where status = 'done' and created_at > now() - interval '30 days' group by 1) x),
    'testers', (select count(*) from tester_accounts));
end $$;

create or replace function public.admin_rs_runs(p_search text default null, p_limit int default 50)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_q text := nullif(trim(coalesce(p_search, '')), ''); v_num text;
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  v_num := nullif(regexp_replace(coalesce(v_q, ''), '^[Pp][Kk]', ''), '');
  return coalesce((select jsonb_agg(x order by x.created_at desc) from (
    select r.id, r.display_id, r.user_id, p.pk_number, p.full_name, r.tool, r.status, r.title, r.points, r.refunded,
           r.cost_usd, r.error_code, r.provider_task_id, r.created_at, r.finished_at, r.input->>'file_name' as file_name
      from rs_runs r left join users_profile_numbered p on p.user_id = r.user_id
     where v_q is null or p.pk_number::text = v_num or p.full_name ilike '%' || v_q || '%' or r.display_id ilike v_q or r.provider_task_id = v_q
     order by r.created_at desc limit least(greatest(coalesce(p_limit, 50), 1), 200)) x), '[]'::jsonb);
end $$;

-- Settings, tool points and pack prices (only the keys sent are changed).
create or replace function public.admin_rs_save(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare k text; v jsonb;
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  if p ? 'settings' then
    update rs_settings set
      is_public = coalesce((p->'settings'->>'is_public')::boolean, is_public),
      trial_points = coalesce((p->'settings'->>'trial_points')::int, trial_points),
      trial_days = coalesce((p->'settings'->>'trial_days')::int, trial_days),
      usd_rate = coalesce((p->'settings'->>'usd_rate')::numeric, usd_rate),
      low_balance_usd = coalesce((p->'settings'->>'low_balance_usd')::numeric, low_balance_usd),
      updated_at = now()
     where id = 1;
  end if;
  if p ? 'tools' then
    for k, v in select * from jsonb_each(p->'tools') loop
      update rs_tools set points = coalesce((v->>'points')::int, points), is_active = coalesce((v->>'on')::boolean, is_active) where id = k;
    end loop;
  end if;
  if p ? 'packs' then
    for k, v in select * from jsonb_each(p->'packs') loop
      update rs_packs set points = coalesce((v->>'points')::int, points), price_egp = coalesce((v->>'price_egp')::numeric, price_egp),
             is_active = coalesce((v->>'on')::boolean, is_active) where id = k;
    end loop;
  end if;
  return admin_rs_overview();
end $$;

-- 'sync' = real balance from the SciSpace dashboard; 'topup' = money added.
create or replace function public.admin_rs_ledger_add(p_kind text, p_amount numeric, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  if p_kind not in ('sync', 'topup') or p_amount is null then raise exception 'BAD_INPUT'; end if;
  insert into rs_ledger (kind, amount_usd, note, admin_id) values (p_kind, p_amount, p_note, auth.uid());
  return rs_est_balance();
end $$;

-- Give points to a customer (gift).
create or replace function public.admin_rs_gift(p_user uuid, p_points int, p_days int default 30, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  if p_points is null or p_points <= 0 then raise exception 'BAD_INPUT'; end if;
  insert into rs_grants (user_id, points_total, expires_at, source, source_ref)
  values (p_user, p_points, case when p_days is null then null else now() + make_interval(days => p_days) end, 'admin', gen_random_uuid()::text);
  return jsonb_build_object('ok', true, 'points', rs_points_balance(p_user));
end $$;

revoke all on function public.admin_rs_overview() from public, anon;
revoke all on function public.admin_rs_runs(text, int) from public, anon;
revoke all on function public.admin_rs_save(jsonb) from public, anon;
revoke all on function public.admin_rs_ledger_add(text, numeric, text) from public, anon;
revoke all on function public.admin_rs_gift(uuid, int, int, text) from public, anon;
grant execute on function public.admin_rs_overview() to authenticated;
grant execute on function public.admin_rs_runs(text, int) to authenticated;
grant execute on function public.admin_rs_save(jsonb) to authenticated;
grant execute on function public.admin_rs_ledger_add(text, numeric, text) to authenticated;
grant execute on function public.admin_rs_gift(uuid, int, int, text) to authenticated;
