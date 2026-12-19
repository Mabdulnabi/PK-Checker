-- The landing page (signed out) reads the AI Humanizer free plan and whether it is open,
-- to show the "free bonus tool" box on the package cards. Nothing secret in this row.
drop policy if exists hz_settings_read_anon on public.hz_settings;
create policy hz_settings_read_anon on public.hz_settings for select to anon using (true);
grant select on public.hz_settings to anon;
