-- English text of a product's extra badge (the Arabic one stays in custom_badge_text).
ALTER TABLE public.store_products ADD COLUMN IF NOT EXISTS custom_badge_text_en text;
