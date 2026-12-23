-- Security review (Supabase advisors): nothing is dropped, only who may call what.

-- 1) Trigger functions: they run only as triggers (a trigger fires whatever the caller's grants),
--    so nobody needs to call them directly.
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig from pg_proc p
            where p.pronamespace = 'public'::regnamespace and p.prosecdef
              and pg_get_function_result(p.oid) = 'trigger'
              and has_function_privilege('anon', p.oid, 'execute') loop
    execute format('revoke execute on function %s from public, anon, authenticated', f.sig);
    execute format('grant execute on function %s to service_role', f.sig);
  end loop;
end $$;

-- 2) Signed-in only (they use the caller's account or check is_admin() inside).
do $$
declare s text;
begin
  foreach s in array array['public.create_api_key(text)', 'public.revoke_api_key(uuid)',
    'public.store_admin_add_stock(uuid,jsonb)', 'public.store_admin_delete_stock(uuid)',
    'public.store_admin_wallet_adjust(uuid,numeric,text)', 'public.store_usd_rate()'] loop
    execute format('revoke execute on function %s from public, anon', s);
    execute format('grant execute on function %s to authenticated, service_role', s);
  end loop;
end $$;

-- 3) Server only: whether a customer has API access (the edge function asks with the service key).
revoke execute on function public.api_access_allowed(uuid) from public, anon, authenticated;
grant execute on function public.api_access_allowed(uuid) to service_role;

-- 4) Fixed search_path on the three functions without one.
alter function public.order_can_generate_highlights(public.orders) set search_path = public;
alter function public.provider_cost_usd_per_check(integer) set search_path = public;
alter function public.set_order_sent_at() set search_path = public;

-- 5) The rating view is read-only: no write grants for visitors / customers.
revoke insert, update, delete, truncate, references, trigger on public.service_rating_stats from anon, authenticated;

-- 6) (applied as security_views_grants) The two views that run with the owner's rights:
--    admin names / pictures for the customer chat: signed-in customers only;
--    the rating view is not read by the site: kept, closed to visitors and customers.
revoke select on public.public_admin_profiles from anon;
revoke select on public.service_rating_stats from anon, authenticated;

-- 7) (applied as security_hz_internal_grants) Humanizer helpers that take any customer's id,
--    used only inside other server functions: closed to direct calls.
revoke execute on function public.hz_v2(uuid) from public, anon, authenticated;
revoke execute on function public.hz_plan_v2(uuid) from public, anon, authenticated;
revoke execute on function public.hz_gift_next_words(uuid) from public, anon, authenticated;
grant execute on function public.hz_v2(uuid), public.hz_plan_v2(uuid), public.hz_gift_next_words(uuid) to service_role;
