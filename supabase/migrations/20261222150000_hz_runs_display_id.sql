-- AI Humanizer runs get a code like the orders: PKH-YYMMDD-N (UTC day, numbered across all customers).
alter table public.hz_runs add column if not exists display_id text;

create or replace function public.hz_runs_display_id() returns trigger
language plpgsql security definer set search_path to 'public' as $$
declare v_day text := to_char(coalesce(new.created_at, now()) at time zone 'UTC', 'YYMMDD'); v_next int;
begin
  if new.display_id is not null then return new; end if;
  perform pg_advisory_xact_lock(hashtext('hz_display_id'));
  select coalesce(max(substring(r.display_id from '^PKH-' || v_day || '-([0-9]+)$')::int), 0) + 1 into v_next
    from hz_runs r where r.display_id like 'PKH-' || v_day || '-%';
  new.display_id := 'PKH-' || v_day || '-' || v_next;
  return new;
end $$;
drop trigger if exists set_hz_run_display_id on public.hz_runs;
create trigger set_hz_run_display_id before insert on public.hz_runs for each row execute function public.hz_runs_display_id();

-- Earlier runs, numbered in the order they were made on their day.
update public.hz_runs r set display_id = x.code from (
  select id, 'PKH-' || to_char(created_at at time zone 'UTC', 'YYMMDD') || '-'
         || row_number() over (partition by (created_at at time zone 'UTC')::date order by created_at, id) as code
    from public.hz_runs where display_id is null) x
 where r.id = x.id;
create unique index if not exists hz_runs_display_id_key on public.hz_runs (display_id);

-- Admin list: the code is returned and searchable.
CREATE OR REPLACE FUNCTION public.admin_hz_runs(p_status text DEFAULT NULL::text, p_kind text DEFAULT NULL::text, p_charge text DEFAULT NULL::text, p_search text DEFAULT NULL::text, p_limit integer DEFAULT 50, p_offset integer DEFAULT 0)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare v_q text := nullif(trim(coalesce(p_search, '')), ''); v_num text;
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  v_num := nullif(regexp_replace(coalesce(v_q, ''), '^[Pp][Kk]', ''), '');
  return jsonb_build_object(
    'total', (select count(*) from hz_runs r left join users_profile_numbered p on p.user_id = r.user_id
               where (p_status is null or r.status = p_status) and (p_kind is null or r.kind = p_kind)
                 and (p_charge is null or r.charge_source = p_charge)
                 and (v_q is null or p.pk_number::text = v_num or p.full_name ilike '%' || v_q || '%' or p.email ilike '%' || v_q || '%'
                      or r.provider_id = v_q or r.id::text = v_q or r.display_id ilike v_q)),
    'rows', coalesce((select jsonb_agg(x order by x.created_at desc) from (
      select r.id, r.display_id, r.user_id, p.pk_number, p.full_name, p.email, r.kind, r.title, r.status, r.input_words, r.output_words,
             r.charge_source, r.plan_kind, r.slots_charged, r.refunded, r.hidden, r.provider_id, r.error_code,
             r.created_at, r.finished_at,
             (select coalesce(sum((c->>'words')::int), 0) from jsonb_array_elements(r.word_charges) c) as words_charged,
             left(regexp_replace(r.input_text, '\s+', ' ', 'g'), 120) as preview
        from hz_runs r left join users_profile_numbered p on p.user_id = r.user_id
       where (p_status is null or r.status = p_status) and (p_kind is null or r.kind = p_kind)
         and (p_charge is null or r.charge_source = p_charge)
         and (v_q is null or p.pk_number::text = v_num or p.full_name ilike '%' || v_q || '%' or p.email ilike '%' || v_q || '%'
              or r.provider_id = v_q or r.id::text = v_q or r.display_id ilike v_q)
       order by r.created_at desc
       limit least(greatest(coalesce(p_limit, 50), 1), 200) offset greatest(coalesce(p_offset, 0), 0)) x), '[]'::jsonb));
end $function$;

-- Today's runs (Cairo day), for the Dashboard table.
create or replace function public.admin_hz_runs_today() returns jsonb
language plpgsql stable security definer set search_path to 'public' as $$
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  return coalesce((select jsonb_agg(x order by x.created_at desc) from (
    select r.id, r.display_id, r.user_id, p.pk_number, p.full_name, p.email, r.kind, r.status, r.input_words,
           r.charge_source, r.plan_kind, r.refunded, r.provider_id, r.error_code, r.created_at, r.finished_at,
           (select coalesce(sum((c->>'words')::int), 0) from jsonb_array_elements(r.word_charges) c) as words_charged
      from hz_runs r left join users_profile_numbered p on p.user_id = r.user_id
     where (r.created_at at time zone 'Africa/Cairo')::date = (now() at time zone 'Africa/Cairo')::date
     order by r.created_at desc limit 200) x), '[]'::jsonb);
end $$;
revoke execute on function public.admin_hz_runs_today() from public, anon;

-- Customer humanizer profile: run codes, the current (v2) plan and the word balances.
CREATE OR REPLACE FUNCTION public.admin_hz_customer(p_user uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  return jsonb_build_object(
    'profile', (select to_jsonb(p) from (select user_id, pk_number, full_name, email from users_profile_numbered where user_id = p_user) p),
    'words_balance', hz_words_balance(p_user),
    'plan', case when hz_v2(p_user) then hz_plan_v2(p_user) else hz_plan(p_user) end,
    'gift_words', (select coalesce(sum(words_total - words_used), 0) from hz_word_grants where user_id = p_user and source = 'gift' and words_used < words_total and (expires_at is null or expires_at > now())),
    'pack_words', (select coalesce(sum(words_total - words_used), 0) from hz_word_grants where user_id = p_user and source <> 'gift' and words_used < words_total and (expires_at is null or expires_at > now())),
    'unlimited', coalesce((select jsonb_agg(jsonb_build_object('starts_at', u.starts_at, 'ends_at', u.ends_at, 'price_egp', u.price_egp, 'source', u.source, 'created_at', u.created_at) order by u.created_at desc)
                           from hz_unlimited u where u.user_id = p_user), '[]'::jsonb),
    'grants', coalesce((select jsonb_agg(jsonb_build_object('id', g.id, 'pack_id', g.pack_id, 'pack', pk.name_ar, 'price_egp', pk.price_egp,
                         'words_total', g.words_total, 'words_used', g.words_used, 'granted_at', g.granted_at, 'expires_at', g.expires_at,
                         'source', g.source, 'source_ref', g.source_ref) order by g.granted_at desc)
                        from hz_word_grants g left join hz_word_packs pk on pk.id = g.pack_id where g.user_id = p_user), '[]'::jsonb),
    'adjustments', coalesce((select jsonb_agg(jsonb_build_object('created_at', a.created_at, 'action', a.action, 'words', a.words,
                         'run_id', a.run_id, 'note', a.note, 'amount_egp', a.amount_egp, 'admin', coalesce(ad.name, ad.email)) order by a.created_at desc)
                        from hz_admin_adjustments a left join admins ad on ad.id = a.admin_id where a.user_id = p_user), '[]'::jsonb),
    'runs', coalesce((select jsonb_agg(x order by x.created_at desc) from (
                        select id, display_id, kind, title, status, input_words, charge_source, plan_kind, slots_charged, refunded, error_code, provider_id, created_at, finished_at,
                               (select coalesce(sum((c->>'words')::int), 0) from jsonb_array_elements(word_charges) c) as words_charged
                          from hz_runs where user_id = p_user order by created_at desc limit 100) x), '[]'::jsonb));
end $function$;
