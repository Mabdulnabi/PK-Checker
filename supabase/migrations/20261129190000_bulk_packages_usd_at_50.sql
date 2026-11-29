-- All packages use the same dollar rule (price_egp / 50, rounded up to 0.10 USD), as the first packages do:
-- the 50 / 100 / 200 packages lose their own dollar price ($88 / $170 / $320 instead).
-- The price_usd column stays (empty) for a package that ever needs its own dollar price.
UPDATE public.slot_packages SET price_usd = NULL, updated_at = now()
WHERE legacy_pack_id IN ('pack_50', 'pack_100', 'pack_200') AND price_usd IS NOT NULL;
