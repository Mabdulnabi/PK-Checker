-- Co-SciSpace phases 2 and 3: ten more tools, added switched off until the owner approves names and points.
insert into public.rs_tools (id, points, is_active, sort_order) values
  ('peer', 40, false, 12), ('extract', 12, false, 13), ('screen', 25, false, 14), ('gap', 25, false, 15),
  ('poster', 25, false, 16), ('slides', 70, false, 17), ('citemap', 12, false, 18), ('analyze', 15, false, 19),
  ('patent', 25, false, 20), ('digest', 8, false, 21)
on conflict (id) do nothing;

-- Tester accounts can run a tool before it is switched on for customers (rs_start, first check):
--   if not found or (not t.is_active and not exists (select 1 from tester_accounts where user_id = p_user)) then return TOOL_OFF
-- (applied to the live function with replace() on its definition).

-- Owner approved the names, texts and points (2026-12-29): switched on for all customers.
update public.rs_tools set is_active = true where id in ('peer','extract','screen','gap','poster','slides','citemap','analyze','patent','digest');
