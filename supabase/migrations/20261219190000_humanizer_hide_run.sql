-- The customer can remove a run from Recent runs. It is hidden, not deleted: the day's free-run count stays right.
alter table public.hz_runs add column if not exists hidden boolean not null default false;

create or replace function public.hz_hide_run(p_run uuid)
returns boolean language sql security definer set search_path = public as $$
  with u as (update hz_runs set hidden = true, input_text = '', output_text = null
             where id = p_run and user_id = auth.uid() and status <> 'running' returning 1)
  select exists (select 1 from u);
$$;
revoke all on function public.hz_hide_run(uuid) from public, anon;
grant execute on function public.hz_hide_run(uuid) to authenticated;

create or replace function public.hz_my_runs(p_limit int default 20)
returns table (id uuid, kind text, title text, status text, preview text, input_words int, output_words int,
               charge_source text, plan_kind text, slots_charged int, refunded boolean, error_code text, created_at timestamptz)
language sql stable security definer set search_path = public as $$
  select r.id, r.kind, r.title, r.status, left(regexp_replace(r.input_text, '\s+', ' ', 'g'), 140), r.input_words, r.output_words,
         r.charge_source, r.plan_kind, r.slots_charged, r.refunded, r.error_code, r.created_at
    from hz_runs r where r.user_id = auth.uid() and not r.hidden
   order by r.created_at desc limit least(greatest(coalesce(p_limit, 20), 1), 50);
$$;
