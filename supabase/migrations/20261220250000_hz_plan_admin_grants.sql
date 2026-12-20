-- Humanizer package bonus: checks the admin adds by hand (source 'admin') now count too,
-- like purchases and codes, over the same rolling 30 days.
CREATE OR REPLACE FUNCTION public.hz_plan(p_user uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  s hz_settings%rowtype;
  v_slots30 int; v_since timestamptz;
  v_runs int; v_words int; v_kind text := 'free';
  v_used int;
begin
  select * into s from hz_settings where id = 1;
  select coalesce(sum(g.slots_total), 0), min(g.granted_at) into v_slots30, v_since from customer_slot_grants g
   where g.user_id = p_user and g.source in ('purchase', 'redeem', 'admin') and g.granted_at > now() - interval '30 days';
  v_runs := s.free_runs_per_day; v_words := s.free_max_words;
  if v_slots30 >= 100 then v_kind := 'tier'; v_runs := null; v_words := 10000;
  elsif v_slots30 >= 50 then v_kind := 'tier'; v_runs := 50; v_words := 5000;
  elsif v_slots30 >= 25 then v_kind := 'tier'; v_runs := 25; v_words := 3000;
  elsif v_slots30 >= 10 then v_kind := 'tier'; v_runs := 10; v_words := 1000;
  elsif v_slots30 >= 5 then v_kind := 'tier'; v_runs := 5; v_words := 1000;
  end if;
  if v_kind = 'free' then
    select count(*) into v_used from hz_runs r
     where r.user_id = p_user and r.charge_source = 'plan' and coalesce(r.plan_kind, 'free') = 'free' and not r.refunded;
  else
    select count(*) into v_used from hz_runs r
     where r.user_id = p_user and r.charge_source = 'plan' and r.plan_kind = 'tier' and not r.refunded and r.created_at > now() - interval '30 days';
  end if;
  return jsonb_build_object('kind', v_kind, 'runs_per_day', v_runs, 'max_words', least(v_words, s.max_words),
                            'used_today', v_used, 'slots_30d', v_slots30, 'scope', 'once',
                            'tier_ends', case when v_kind = 'tier' then v_since + interval '30 days' end);
end $function$;
