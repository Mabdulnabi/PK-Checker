-- AI Humanizer, unlimited pack: a text longer than what is left of today's cap.
-- Before: the whole run was charged from the customer's words (or refused if they did not cover it).
-- Now: the unlimited pack covers what is left of the cap, and only the rest comes from the customer's words
-- (gift words first, the soonest to expire first, then pack words). A failed run gives the words back (hz_finish).
-- The daily cap counts only the words the unlimited pack covered (input words minus the words charged).
do $mig$
declare d text;
begin
  -- 1) hz_start: overflow branch right after the unlimited one
  d := pg_get_functiondef('public.hz_start(uuid,integer,text,text,text,boolean)'::regprocedure);
  if position('hz:unl-overflow' in d) = 0 then
    d := replace(d,
$a$      return jsonb_build_object('run_id', v_run, 'charge', 'unlimited');
    end if;
$a$,
$b$      return jsonb_build_object('run_id', v_run, 'charge', 'unlimited');
    end if;
    -- hz:unl-overflow  Unlimited pack, text longer than what is left of today's cap: the pack covers what is
    -- left and only the rest comes from the words (gift first, then packs).
    if v_plan->>'kind' = 'unlimited' and (v_plan->>'max_words')::int > 0 and p_words > (v_plan->>'max_words')::int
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
      values (v_run, p_user, p_kind, p_title, p_text, p_words, 'unlimited', 'unlimited', v_charges);
      return jsonb_build_object('run_id', v_run, 'charge', 'unlimited', 'words', p_words - (v_plan->>'max_words')::int);
    end if;
$b$);
    if position('hz:unl-overflow' in d) = 0 then raise exception 'hz_start: patch point not found'; end if;
    execute d;
  end if;

  -- 2) hz_plan_v2: the cap counts only the words the pack covered
  d := pg_get_functiondef('public.hz_plan_v2(uuid)'::regprocedure);
  if position('hz:cap-covered' in d) = 0 then
    d := replace(d,
$a$    select coalesce(sum(input_words), 0) into v_used_w from hz_runs$a$,
$b$    -- hz:cap-covered  words over the cap were paid from the customer's words: not counted
    select coalesce(sum(input_words - coalesce((select sum((c->>'words')::int) from jsonb_array_elements(coalesce(word_charges, '[]'::jsonb)) c), 0)), 0)
      into v_used_w from hz_runs$b$);
    if position('hz:cap-covered' in d) = 0 then raise exception 'hz_plan_v2: patch point not found'; end if;
    execute d;
  end if;
end $mig$;
