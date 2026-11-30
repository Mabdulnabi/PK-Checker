-- Store: the product card can show the account type (Shared / Private) as a badge next to the delivery badge.
ALTER TABLE public.store_products ADD COLUMN IF NOT EXISTS show_account_type boolean NOT NULL DEFAULT true;
