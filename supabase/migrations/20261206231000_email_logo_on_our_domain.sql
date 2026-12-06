-- The logo in customer emails loads from our own domain (pkchecker.com/media) instead of the database address.
DO $$
DECLARE f record; def text;
BEGIN
  FOR f IN SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
           WHERE n.nspname = 'public' AND p.proname IN ('notify_customer_email_on_order_completed', 'notify_customer_email_on_wallet_topup')
  LOOP
    def := pg_get_functiondef(f.oid);
    IF position('https://ixpgqhwausnfjphitsty.supabase.co/storage/v1/object/public/' in def) > 0 THEN
      EXECUTE replace(def, 'https://ixpgqhwausnfjphitsty.supabase.co/storage/v1/object/public/', 'https://www.pkchecker.com/media/');
    END IF;
  END LOOP;
END $$;
