-- Store: each product chooses how its plan lengths are shown to customers: in days (default) or in months
-- (30 days = 1 month). Plans still store duration_days; only the label changes.
ALTER TABLE public.store_products ADD COLUMN IF NOT EXISTS duration_unit text NOT NULL DEFAULT 'days'
  CHECK (duration_unit IN ('days', 'months'));
