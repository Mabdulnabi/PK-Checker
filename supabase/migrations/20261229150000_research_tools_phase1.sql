-- Co-SciSpace phase 1: five more tools (prices approved by the owner; editable from the admin).
insert into public.rs_tools (id, points, is_active, sort_order) values
  ('journal', 8, true, 7), ('chat', 4, true, 8), ('flash', 8, true, 9), ('verify', 70, true, 10), ('claim', 8, true, 11)
on conflict (id) do nothing;
