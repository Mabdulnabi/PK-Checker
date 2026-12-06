-- New similarity options from the upload window (TurniScan submit fields small_match_mode and report_view).
-- small_match_mode: how exclude_small_matches_word_limit is read: 'words' (8-250) or 'percent' (1-50% of the paper).
-- report_view: similarity report layout, 'sources' (TurniScan's default) or 'match_groups'.
-- NULL means the default (words / sources), so older orders and the developer API are unchanged.
ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS small_match_mode text;
ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS report_view text;
DO $$ BEGIN
  ALTER TABLE public.orders ADD CONSTRAINT orders_small_match_mode_check CHECK (small_match_mode IS NULL OR small_match_mode IN ('words', 'percent'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN
  ALTER TABLE public.orders ADD CONSTRAINT orders_report_view_check CHECK (report_view IS NULL OR report_view IN ('sources', 'match_groups'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
