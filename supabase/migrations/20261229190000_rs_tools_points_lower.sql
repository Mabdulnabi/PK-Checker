-- Lower points for the heavy Co-SciSpace tools (old values backed up in public._backup_20261229_rs_faq).
-- To go back: review 70, verify 70, litreview 100.
update public.rs_tools set points = 40 where id = 'review';
update public.rs_tools set points = 40 where id = 'verify';
update public.rs_tools set points = 60 where id = 'litreview';
