-- Store: once a subscription has ended (end_date passed) or was refunded, its account details
-- are no longer given to the customer ("View credentials" is refused with SUBSCRIPTION_EXPIRED).
CREATE OR REPLACE FUNCTION public.store_my_order_details(p_order_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE o record; enc bytea;
BEGIN
  SELECT * INTO o FROM public.store_orders WHERE id = p_order_id AND user_id = auth.uid();
  IF NOT FOUND THEN RAISE EXCEPTION 'order not found'; END IF;
  IF o.deliver_at IS NULL OR o.deliver_at > now() THEN RETURN NULL; END IF;
  IF o.status = 'refunded' OR (o.end_date IS NOT NULL AND o.end_date <= now()) THEN
    RAISE EXCEPTION 'SUBSCRIPTION_EXPIRED';
  END IF;
  IF o.delivery_type = 'instant' THEN
    SELECT credential_enc INTO enc FROM public.store_stock_items WHERE id = o.stock_item_id;
  ELSE
    enc := o.delivery_enc;
  END IF;
  IF enc IS NULL THEN RETURN NULL; END IF;
  UPDATE public.store_orders SET viewed_at = now() WHERE id = p_order_id AND viewed_at IS NULL;
  RETURN public.store_decrypt(enc);
END;
$function$;
