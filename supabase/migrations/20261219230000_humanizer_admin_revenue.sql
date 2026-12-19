-- Words the admin adds from the AI Humanizer tab can carry the amount the customer paid (EGP).
-- That amount counts in revenue and in full as profit (admin_sales_ledger, source 'humanizer').
-- Store-wallet top-ups already count there as completed payments (auto or manual confirmation).

alter table public.hz_admin_adjustments add column if not exists amount_egp numeric not null default 0;

drop function if exists public.admin_hz_adjust_words(uuid, int, text, int);
create or replace function public.admin_hz_adjust_words(p_user uuid, p_words int, p_note text default null, p_days int default 30, p_amount numeric default 0)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_need int; g record; v_take int; v_id uuid := gen_random_uuid(); v_amt numeric := round(abs(coalesce(p_amount, 0)), 2);
begin
  if not is_admin() then raise exception 'NOT_ALLOWED'; end if;
  if p_user is null or p_words is null or p_words = 0 then raise exception 'INVALID_WORDS'; end if;
  if abs(p_words) > 10000000 then raise exception 'INVALID_WORDS'; end if;
  if v_amt > 1000000 then raise exception 'INVALID_AMOUNT'; end if;
  if not exists (select 1 from auth.users where id = p_user) then raise exception 'USER_NOT_FOUND'; end if;
  if p_words > 0 then
    insert into hz_word_grants (id, user_id, pack_id, words_total, granted_at, expires_at, source, source_ref)
    values (v_id, p_user, null, p_words, now(),
            case when coalesce(p_days, 30) > 0 then now() + make_interval(days => coalesce(p_days, 30)) else null end,
            'admin', 'admin:' || v_id::text);
    insert into hz_admin_adjustments (user_id, admin_id, action, words, note, amount_egp)
    values (p_user, auth.uid(), 'add_words', p_words, nullif(trim(p_note), ''), v_amt);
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
    -- A deduction with an amount (money given back to the customer) takes it out of revenue.
    insert into hz_admin_adjustments (user_id, admin_id, action, words, note, amount_egp)
    values (p_user, auth.uid(), 'deduct_words', -p_words, nullif(trim(p_note), ''), -v_amt);
  end if;
  return jsonb_build_object('ok', true, 'words_balance', hz_words_balance(p_user));
end $$;
revoke all on function public.admin_hz_adjust_words(uuid, int, text, int, numeric) from public, anon;
grant execute on function public.admin_hz_adjust_words(uuid, int, text, int, numeric) to authenticated;

-- Customer detail: the adjustments log shows the amount.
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
                         'run_id', a.run_id, 'note', a.note, 'amount_egp', a.amount_egp, 'admin', coalesce(ad.name, ad.email)) order by a.created_at desc)
                        from hz_admin_adjustments a left join admins ad on ad.id = a.admin_id where a.user_id = p_user), '[]'::jsonb),
    'runs', coalesce((select jsonb_agg(x order by x.created_at desc) from (
                        select id, kind, title, status, input_words, charge_source, slots_charged, refunded, error_code, created_at, finished_at
                          from hz_runs where user_id = p_user order by created_at desc limit 30) x), '[]'::jsonb));
end $$;

-- The admin tab's sales KPI also counts the amounts entered by the admin.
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
                   where g.source = 'purchase' and g.granted_at > now() - interval '30 days')
               + (select coalesce(sum(amount_egp), 0) from hz_admin_adjustments where amount_egp <> 0 and created_at > now() - interval '30 days'),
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

create or replace function public.admin_sales_ledger()
 returns table(at timestamp with time zone, source text, revenue_egp numeric, cost_egp numeric, profit_egp numeric)
 language sql stable security definer set search_path to 'public'
as $function$
  WITH unit AS (
    SELECT COALESCE((SELECT price_egp / NULLIF(slots, 0) FROM slot_packages WHERE slots = 1 ORDER BY price_egp LIMIT 1), 100) AS price,
           COALESCE((SELECT provider_cost_usd FROM slot_packages WHERE slots = 1 ORDER BY price_egp LIMIT 1), 0.85) AS cost_usd
  ),
  pay AS (
    SELECT COALESCE(p.verified_at, p.created_at) AS at,
           CASE WHEN COALESCE(p.transaction_id, '') LIKE 'sheet-row-%' THEN 'sheet' ELSE 'payment' END AS source,
           CASE WHEN p.currency = 'USD' THEN COALESCE(sp.price_egp * coalesce(p.quantity, 1), p.amount * coalesce(p.fx_rate, 50)) ELSE p.amount END AS rev,
           CASE WHEN sp.slots IS NOT NULL THEN sp.slots * coalesce(p.quantity, 1) * sp.provider_cost_usd * 50
                ELSE COALESCE(p.credits, 0) * (SELECT cost_usd FROM unit) * 50 END AS cost
    FROM payments p
    LEFT JOIN LATERAL (
      SELECT s.slots, s.provider_cost_usd, s.price_egp
      FROM slot_packages s
      WHERE s.legacy_pack_id = p.pack_id OR s.id::text = p.pack_id
      LIMIT 1
    ) sp ON true
    WHERE p.status = 'completed'
  ),
  red AS (
    SELECT r.redeemed_at AS at,
           'redeem'::text AS source,
           COALESCE(pk.price_egp / NULLIF(pk.slots, 0) * r.credits, r.credits * 5) AS rev,
           COALESCE(pk.provider_cost_usd * 50 * r.credits, (r.credits / 20.0) * 0.85 * 50) AS cost
    FROM redeem_codes r
    LEFT JOIN slot_packages pk ON pk.id = r.package_id
    WHERE r.redeemed_at IS NOT NULL
  ),
  adj AS (
    SELECT a.created_at AS at,
           'adjust'::text AS source,
           CASE WHEN a.action = 'deduct_slots' THEN -a.slots * COALESCE(pk.price_egp / NULLIF(pk.slots, 0), (SELECT price FROM unit))
                WHEN COALESCE(a.note, '') ILIKE '%إنشاء الحساب%' THEN 0
                WHEN pk.id IS NOT NULL THEN pk.price_egp / NULLIF(pk.slots, 0) * a.slots
                ELSE a.slots * (SELECT price FROM unit) END AS rev,
           (CASE WHEN a.action = 'deduct_slots' THEN -1 ELSE 1 END)
             * a.slots * COALESCE(pk.provider_cost_usd, (SELECT cost_usd FROM unit)) * 50 AS cost
    FROM admin_slot_adjustments a
    LEFT JOIN slot_packages pk ON pk.id = a.package_id
    WHERE a.slots IS NOT NULL AND a.slots <> 0
  ),
  ext AS (   -- checks done directly on TurniScan, entered by the admin
    SELECT e.at,
           'external'::text AS source,
           e.checks * e.unit_price * CASE WHEN e.currency = 'USD' THEN 50 ELSE 1 END AS rev,
           e.checks * e.unit_cost  * CASE WHEN e.currency = 'USD' THEN 50 ELSE 1 END AS cost
    FROM external_checks e
    WHERE e.cancelled_at IS NULL
  ),
  hz AS (    -- AI Humanizer words added by the admin with the amount the customer paid: all of it is profit
    SELECT h.created_at AS at, 'humanizer'::text AS source, h.amount_egp AS rev, 0::numeric AS cost
    FROM hz_admin_adjustments h
    WHERE h.amount_egp <> 0
  ),
  all_rows AS (
    SELECT * FROM pay
    UNION ALL SELECT * FROM red
    UNION ALL SELECT * FROM adj
    UNION ALL SELECT * FROM ext
    UNION ALL SELECT * FROM hz
  )
  SELECT x.at, x.source, round(x.rev, 2), round(x.cost, 2), round(x.rev - x.cost, 2)
  FROM all_rows x
  WHERE public.is_admin();
$function$;
