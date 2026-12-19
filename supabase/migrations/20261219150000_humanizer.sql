-- AI Humanizer (TurniScan /v1/humanize). Runs, word packs and the charging rules.
-- Charging order for one run: the daily plan (free, or the higher limits unlocked by slots bought
-- in the last 30 days) -> the customer's word packs -> plag_ai slots (1 slot per words_per_slot words).
-- A failed run gives back everything it took.

create table if not exists public.hz_settings (
  id int primary key default 1 check (id = 1),
  free_runs_per_day int not null default 3,
  free_max_words int not null default 500,
  words_per_slot int not null default 3000,
  max_words int not null default 10000,
  updated_at timestamptz not null default now()
);
insert into public.hz_settings (id) values (1) on conflict do nothing;

create table if not exists public.hz_word_packs (
  id text primary key,
  words int not null check (words > 0),
  price_egp numeric not null check (price_egp >= 0),
  price_usd numeric check (price_usd is null or price_usd > 0),
  expiry_days int check (expiry_days is null or expiry_days > 0),
  name_ar text not null,
  name_en text not null,
  tag text,
  sort_order int not null default 0,
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);
insert into public.hz_word_packs (id, words, price_egp, expiry_days, name_ar, name_en, tag, sort_order) values
  ('hzw_10k', 10000, 99, 30, 'باقة 10,000 كلمة', '10,000 words', null, 1),
  ('hzw_50k', 50000, 399, 30, 'باقة 50,000 كلمة', '50,000 words', 'popular', 2),
  ('hzw_150k', 150000, 999, 30, 'باقة 150,000 كلمة', '150,000 words', 'best', 3)
on conflict (id) do nothing;

create table if not exists public.hz_word_grants (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  pack_id text references public.hz_word_packs(id) on delete set null,
  words_total int not null check (words_total > 0),
  words_used int not null default 0 check (words_used >= 0),
  granted_at timestamptz not null default now(),
  expires_at timestamptz,
  source text not null check (source in ('purchase', 'admin', 'redeem')),
  source_ref text not null,
  unique (source, source_ref),
  check (words_used <= words_total)
);
create index if not exists hz_word_grants_user on public.hz_word_grants (user_id, expires_at);

create table if not exists public.hz_runs (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  kind text not null default 'text' check (kind in ('text', 'doc', 'studio')),
  title text,
  status text not null default 'running' check (status in ('running', 'done', 'failed')),
  input_text text not null,
  output_text text,
  input_words int not null,
  output_words int,
  charge_source text not null check (charge_source in ('plan', 'words', 'slots')),
  plan_kind text,
  word_charges jsonb not null default '[]'::jsonb,
  slot_keys text[] not null default '{}',
  slots_charged int not null default 0,
  refunded boolean not null default false,
  provider_id text,
  error_code text,
  created_at timestamptz not null default now(),
  finished_at timestamptz
);
create index if not exists hz_runs_user_created on public.hz_runs (user_id, created_at desc);
create index if not exists hz_runs_running on public.hz_runs (created_at) where status = 'running';

alter table public.hz_settings enable row level security;
alter table public.hz_word_packs enable row level security;
alter table public.hz_word_grants enable row level security;
alter table public.hz_runs enable row level security;
drop policy if exists hz_settings_read on public.hz_settings;
create policy hz_settings_read on public.hz_settings for select to authenticated using (true);
drop policy if exists hz_packs_read on public.hz_word_packs;
create policy hz_packs_read on public.hz_word_packs for select to anon, authenticated using (is_active);
drop policy if exists hz_grants_own on public.hz_word_grants;
create policy hz_grants_own on public.hz_word_grants for select to authenticated using (user_id = auth.uid());
drop policy if exists hz_runs_own on public.hz_runs;
create policy hz_runs_own on public.hz_runs for select to authenticated using (user_id = auth.uid());

-- The daily plan of one customer: free, or the limits unlocked by slots bought/redeemed in the last 30 days.
create or replace function public.hz_plan(p_user uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  s hz_settings%rowtype;
  v_slots30 int;
  v_runs int; v_words int; v_kind text := 'free';
  v_used int;
  v_day_start timestamptz := date_trunc('day', now() at time zone 'Africa/Cairo') at time zone 'Africa/Cairo';
begin
  select * into s from hz_settings where id = 1;
  select coalesce(sum(g.slots_total), 0) into v_slots30 from customer_slot_grants g
   where g.user_id = p_user and g.source in ('purchase', 'redeem') and g.granted_at > now() - interval '30 days';
  v_runs := s.free_runs_per_day; v_words := s.free_max_words;
  if v_slots30 >= 100 then v_kind := 'tier'; v_runs := null; v_words := 10000;   -- unlimited runs
  elsif v_slots30 >= 50 then v_kind := 'tier'; v_runs := 50; v_words := 5000;
  elsif v_slots30 >= 25 then v_kind := 'tier'; v_runs := 25; v_words := 3000;
  elsif v_slots30 >= 10 then v_kind := 'tier'; v_runs := 10; v_words := 1000;
  elsif v_slots30 >= 5 then v_kind := 'tier'; v_runs := 5; v_words := 1000;
  end if;
  select count(*) into v_used from hz_runs r
   where r.user_id = p_user and r.charge_source = 'plan' and not r.refunded and r.created_at >= v_day_start;
  return jsonb_build_object('kind', v_kind, 'runs_per_day', v_runs, 'max_words', least(v_words, s.max_words),
                            'used_today', v_used, 'slots_30d', v_slots30);
end $$;

create or replace function public.hz_words_balance(p_user uuid)
returns int language sql stable security definer set search_path = public as $$
  select coalesce(sum(words_total - words_used), 0)::int from hz_word_grants
   where user_id = p_user and (expires_at is null or expires_at > now());
$$;

-- What the customer sees in the side bar.
create or replace function public.hz_status()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); s hz_settings%rowtype; v_slots int;
begin
  if v_uid is null then raise exception 'NOT_AUTHENTICATED'; end if;
  select * into s from hz_settings where id = 1;
  select coalesce(sum(greatest(0, g.slots_total - (select count(*) from slot_usages u where u.grant_id = g.id and u.status = 'reserved'))), 0)
    into v_slots from customer_slot_grants g
   where g.user_id = v_uid and g.slot_type = 'plag_ai' and (g.expires_at is null or g.expires_at > now());
  return jsonb_build_object(
    'plan', hz_plan(v_uid),
    'words_balance', hz_words_balance(v_uid),
    'words_next_expiry', (select min(expires_at) from hz_word_grants where user_id = v_uid and words_used < words_total and expires_at > now()),
    'slots_balance', v_slots,
    'words_per_slot', s.words_per_slot,
    'max_words', s.max_words,
    'free_runs_per_day', s.free_runs_per_day,
    'free_max_words', s.free_max_words);
end $$;

-- Takes the charge and opens a run. Called by the humanize edge function only (service role).
create or replace function public.hz_start(p_user uuid, p_words int, p_text text, p_kind text default 'text', p_title text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  s hz_settings%rowtype; v_plan jsonb; v_run uuid := gen_random_uuid();
  v_need int; v_left int; v_take int; v_charges jsonb := '[]'::jsonb; g record;
  v_slots_needed int; v_keys text[] := '{}'; i int; v_key text;
begin
  select * into s from hz_settings where id = 1;
  if p_words < 30 then return jsonb_build_object('error', 'TEXT_TOO_SHORT'); end if;
  if p_words > s.max_words then return jsonb_build_object('error', 'WORD_LIMIT_EXCEEDED', 'max_words', s.max_words); end if;
  perform pg_advisory_xact_lock(hashtext('hz:' || p_user::text));
  -- One run at a time per customer (a run older than 15 minutes is stale and gets closed by hz_reap).
  if exists (select 1 from hz_runs where user_id = p_user and status = 'running' and created_at > now() - interval '15 minutes') then
    return jsonb_build_object('error', 'RUN_IN_PROGRESS');
  end if;

  v_plan := hz_plan(p_user);
  if p_words <= (v_plan->>'max_words')::int
     and ((v_plan->>'runs_per_day') is null or (v_plan->>'used_today')::int < (v_plan->>'runs_per_day')::int) then
    insert into hz_runs (id, user_id, kind, title, input_text, input_words, charge_source, plan_kind)
    values (v_run, p_user, p_kind, p_title, p_text, p_words, 'plan', v_plan->>'kind');
    return jsonb_build_object('run_id', v_run, 'charge', 'plan', 'plan_kind', v_plan->>'kind');
  end if;

  if hz_words_balance(p_user) >= p_words then
    v_need := p_words;
    for g in select id, words_total - words_used as left_ from hz_word_grants
              where user_id = p_user and words_used < words_total and (expires_at is null or expires_at > now())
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

  v_slots_needed := ceil(p_words::numeric / s.words_per_slot)::int;
  begin
    for i in 1..v_slots_needed loop
      v_key := 'hz:' || v_run::text || ':' || i;
      perform reserve_slot(p_user, 'plag_ai', v_key, null, null);
      v_keys := v_keys || v_key;
    end loop;
  exception when others then
    -- Not enough slots: nothing taken (this block's reservations are rolled back).
    return jsonb_build_object('error', 'NO_BALANCE', 'slots_needed', v_slots_needed, 'plan', v_plan,
                              'words_balance', hz_words_balance(p_user));
  end;
  insert into hz_runs (id, user_id, kind, title, input_text, input_words, charge_source, slot_keys, slots_charged)
  values (v_run, p_user, p_kind, p_title, p_text, p_words, 'slots', v_keys, v_slots_needed);
  return jsonb_build_object('run_id', v_run, 'charge', 'slots', 'slots', v_slots_needed);
end $$;

-- Closes a run. A failure gives back the words or slots it took (a plan run stops counting for today).
create or replace function public.hz_finish(p_run uuid, p_ok boolean, p_output text, p_out_words int, p_provider_id text, p_error text)
returns void language plpgsql security definer set search_path = public as $$
declare r hz_runs%rowtype; c jsonb; k text;
begin
  select * into r from hz_runs where id = p_run for update;
  if not found or r.status <> 'running' then return; end if;
  if p_ok then
    update hz_runs set status = 'done', output_text = p_output, output_words = p_out_words,
           provider_id = p_provider_id, finished_at = now() where id = p_run;
    return;
  end if;
  for c in select * from jsonb_array_elements(r.word_charges) loop
    update hz_word_grants set words_used = greatest(0, words_used - (c->>'words')::int) where id = (c->>'grant')::uuid;
  end loop;
  foreach k in array r.slot_keys loop perform release_slot(k); end loop;
  update hz_runs set status = 'failed', refunded = true, error_code = left(coalesce(p_error, 'FAILED'), 80),
         provider_id = p_provider_id, finished_at = now() where id = p_run;
end $$;

-- Runs whose edge function died: closed as failed and refunded.
create or replace function public.hz_reap()
returns int language plpgsql security definer set search_path = public as $$
declare r record; n int := 0;
begin
  for r in select id from hz_runs where status = 'running' and created_at < now() - interval '15 minutes' loop
    perform hz_finish(r.id, false, null, null, null, 'TIMEOUT'); n := n + 1;
  end loop;
  return n;
end $$;

revoke all on function public.hz_plan(uuid) from public, anon, authenticated;
revoke all on function public.hz_words_balance(uuid) from public, anon, authenticated;
revoke all on function public.hz_start(uuid, int, text, text, text) from public, anon, authenticated;
revoke all on function public.hz_finish(uuid, boolean, text, int, text, text) from public, anon, authenticated;
revoke all on function public.hz_reap() from public, anon, authenticated;
revoke all on function public.hz_status() from public, anon;
grant execute on function public.hz_status() to authenticated;

select cron.schedule('hz-reap', '*/5 * * * *', 'select public.hz_reap()')
 where not exists (select 1 from cron.job where jobname = 'hz-reap');

-- Beta switch: off = test accounts only.
alter table public.hz_settings add column if not exists is_public boolean not null default false;

-- Recent runs list (short preview; the full text is read when a run is opened).
create or replace function public.hz_my_runs(p_limit int default 20)
returns table (id uuid, kind text, title text, status text, preview text, input_words int, output_words int,
               charge_source text, plan_kind text, slots_charged int, refunded boolean, error_code text, created_at timestamptz)
language sql stable security definer set search_path = public as $$
  select r.id, r.kind, r.title, r.status, left(regexp_replace(r.input_text, '\s+', ' ', 'g'), 140), r.input_words, r.output_words,
         r.charge_source, r.plan_kind, r.slots_charged, r.refunded, r.error_code, r.created_at
    from hz_runs r where r.user_id = auth.uid()
   order by r.created_at desc limit least(greatest(coalesce(p_limit, 20), 1), 50);
$$;
revoke all on function public.hz_my_runs(int) from public, anon;
grant execute on function public.hz_my_runs(int) to authenticated;
