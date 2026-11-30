-- Store plans are shown in months by default (30 days = 1 month); a product can still be set to days.
ALTER TABLE public.store_products ALTER COLUMN duration_unit SET DEFAULT 'months';
UPDATE public.store_products SET duration_unit = 'months' WHERE duration_unit = 'days';
