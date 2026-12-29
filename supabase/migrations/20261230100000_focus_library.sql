-- My library (Focus mode): the papers a customer saved from Co-SciSpace results or Humanizer Studio's
-- suggested references. Private to the customer (not shared with Focus boards).
create table if not exists public.focus_library (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null default auth.uid() references auth.users(id) on delete cascade,
  paper_key   text not null,                 -- doi when known, else the lower-cased title: one row per paper
  paper       jsonb not null,                -- title, authors, year, journal, doi, url, tldr, abstract, citations, oa, type
  source      text not null default 'search' check (source in ('search', 'tool', 'studio')),
  run_id      uuid,                          -- the Co-SciSpace run it came from (rs_runs.id), when there is one
  query       text,                          -- what was searched (or the paragraph's first words, from the studio)
  created_at  timestamptz not null default now(),
  unique (user_id, paper_key)
);
create index if not exists focus_library_user_idx on public.focus_library (user_id, created_at desc);

alter table public.focus_library enable row level security;
drop policy if exists focus_library_own on public.focus_library;
create policy focus_library_own on public.focus_library
  for all to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

grant select, insert, delete on public.focus_library to authenticated;
