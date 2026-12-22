-- AI Humanizer: no question to the customer. The free trial is used first and a longer text continues straight
-- from the customer's words (gift first, then packs) in the same run.
CREATE OR REPLACE FUNCTION public.hz_start(p_user uuid, p_words integer, p_text text, p_kind text DEFAULT 'text'::text, p_title text DEFAULT NULL::text, p_skip_free boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
    -- The free trial, unless the customer chose to keep it and pay from their words.
    if not p_skip_free and v_plan->>'kind' = 'free' and (v_plan->>'used_today')::int < 1 and p_words <= (v_plan->>'max_words')::int then
      insert into hz_runs (id, user_id, kind, title, input_text, input_words, charge_source, plan_kind)
      values (v_run, p_user, p_kind, p_title, p_text, p_words, 'plan', 'free');
      return jsonb_build_object('run_id', v_run, 'charge', 'plan', 'plan_kind', 'free');
    end if;
    -- Longer than the free trial: the trial covers its first words and the rest comes straight from the
    -- customer's words (gift first, then packs). The run counts as the free trial (refunded together if it fails).
    if not p_skip_free and v_plan->>'kind' = 'free' and (v_plan->>'used_today')::int < 1 and p_words > (v_plan->>'max_words')::int
       and hz_words_balance(p_user) >= p_words - (v_plan->>'max_words')::int then
      v_need := p_words - (v_plan->>'max_words')::int;
      for g in select id, words_total - words_used as left_ from hz_word_grants
                where user_id = p_user and words_used < words_total and (expires_at is null or expires_at > now())
                order by expires_at asc nulls last, granted_at for update loop
        exit when v_need <= 0;
        v_take := least(v_need, g.left_);
        update hz_word_grants set words_used = words_used + v_take where id = g.id;
        v_charges := v_charges || jsonb_build_object('grant', g.id, 'words', v_take);
        v_need := v_need - v_take;
      end loop;
      insert into hz_runs (id, user_id, kind, title, input_text, input_words, charge_source, plan_kind, word_charges)
      values (v_run, p_user, p_kind, p_title, p_text, p_words, 'plan', 'free', v_charges);
      return jsonb_build_object('run_id', v_run, 'charge', 'plan', 'plan_kind', 'free',
                                'words', p_words - (v_plan->>'max_words')::int);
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

  if v_v2 then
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
end $function$;
revoke execute on function public.hz_start(uuid, integer, text, text, text, boolean) from public, anon, authenticated;
grant execute on function public.hz_start(uuid, integer, text, text, text, boolean) to service_role;
