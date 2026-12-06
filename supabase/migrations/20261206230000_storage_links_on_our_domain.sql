-- Saved image and file links point to our own domain (pkchecker.com/media and /files, proxied by vercel.json)
-- instead of the database project address. Same files, only the address changes.
-- The old values are kept in link_change_backup (table, column, row ctid, old value) so this can be undone.
CREATE TABLE IF NOT EXISTS public.link_change_backup (id bigserial PRIMARY KEY, tbl text, col text, row_key text, old_value text, changed_at timestamptz DEFAULT now());
ALTER TABLE public.link_change_backup ENABLE ROW LEVEL SECURITY;
DO $$
DECLARE
  pub_old text := 'https://ixpgqhwausnfjphitsty.supabase.co/storage/v1/object/public/';
  pub_new text := 'https://www.pkchecker.com/media/';
  sig_old text := 'https://ixpgqhwausnfjphitsty.supabase.co/storage/v1/object/sign/';
  sig_new text := 'https://www.pkchecker.com/files/';
  r record;
BEGIN
  FOR r IN SELECT * FROM (VALUES
    ('payment_methods','qr_url'),('payment_methods','icon_url'),('store_products','image_url'),('store_products','custom_badge_icon'),
    ('store_banners','image_url'),('store_categories','image_url'),('review_settings','default_avatar'),('users_profile','avatar_url'),
    ('admins','avatar_url'),('support_ticket_replies','attachment_url'),('ui_config','icons')) v(t,c)
  LOOP
    EXECUTE format('INSERT INTO public.link_change_backup(tbl,col,row_key,old_value) SELECT %L,%L,ctid::text,%I::text FROM public.%I WHERE %I::text LIKE %L',
      r.t, r.c, r.c, r.t, r.c, '%ixpgqhwausnfjphitsty%');
    IF r.t = 'ui_config' THEN
      EXECUTE format('UPDATE public.%I SET %I = replace(replace(%I::text,%L,%L),%L,%L)::jsonb WHERE %I::text LIKE %L',
        r.t, r.c, r.c, pub_old, pub_new, sig_old, sig_new, r.c, '%ixpgqhwausnfjphitsty%');
    ELSE
      EXECUTE format('UPDATE public.%I SET %I = replace(replace(%I,%L,%L),%L,%L) WHERE %I LIKE %L',
        r.t, r.c, r.c, pub_old, pub_new, sig_old, sig_new, r.c, '%ixpgqhwausnfjphitsty%');
    END IF;
  END LOOP;
END $$;
