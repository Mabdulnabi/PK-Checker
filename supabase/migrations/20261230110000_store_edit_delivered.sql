-- Edit the data of a delivered store order (instant orders too) and tell the customer.
-- Instant orders: the edited data is kept on the order (delivery_enc) and wins over the stock item,
-- so the stock item itself (possibly copied to other plans) is left as it is.
-- Old definitions are kept in public._backup_20261229_store_fns.

CREATE OR REPLACE FUNCTION public.store_my_order_details(p_order_id uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE o record; enc bytea;
BEGIN
  SELECT * INTO o FROM public.store_orders WHERE id = p_order_id AND user_id = auth.uid();
  IF NOT FOUND THEN RAISE EXCEPTION 'order not found'; END IF;
  IF o.deliver_at IS NULL OR o.deliver_at > now() THEN RETURN NULL; END IF;
  IF o.status = 'refunded' OR (o.end_date IS NOT NULL AND o.end_date <= now()) THEN
    RAISE EXCEPTION 'SUBSCRIPTION_EXPIRED';
  END IF;
  enc := o.delivery_enc;
  IF enc IS NULL AND o.delivery_type = 'instant' THEN
    SELECT credential_enc INTO enc FROM public.store_stock_items WHERE id = o.stock_item_id;
  END IF;
  IF enc IS NULL THEN RETURN NULL; END IF;
  UPDATE public.store_orders SET viewed_at = now() WHERE id = p_order_id AND viewed_at IS NULL;
  RETURN public.store_decrypt(enc);
END;
$function$;

CREATE OR REPLACE FUNCTION public.store_admin_order_details(p_order_id uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE o record; enc bytea;
BEGIN
  IF NOT public.has_permission('manage_store') THEN RAISE EXCEPTION 'not allowed'; END IF;
  SELECT * INTO o FROM public.store_orders WHERE id = p_order_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'order not found'; END IF;
  enc := o.delivery_enc;
  IF enc IS NULL AND o.delivery_type = 'instant' THEN
    SELECT credential_enc INTO enc FROM public.store_stock_items WHERE id = o.stock_item_id;
  END IF;
  RETURN CASE WHEN enc IS NULL THEN NULL ELSE public.store_decrypt(enc) END;
END;
$function$;

-- Any delivered order: new data + the existing "your order details were updated" notification.
CREATE OR REPLACE FUNCTION public.store_admin_update_delivery(p_order_id uuid, p_details jsonb)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE o record;
BEGIN
  IF NOT public.has_permission('manage_store') THEN RAISE EXCEPTION 'not allowed'; END IF;
  SELECT * INTO o FROM public.store_orders WHERE id = p_order_id AND status = 'delivered' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'order not found'; END IF;
  IF p_details->>'type' = 'key' THEN
    IF coalesce(trim(p_details->>'key'), '') = '' THEN RAISE EXCEPTION 'key required'; END IF;
  ELSIF coalesce(trim(p_details->>'email'), '') = '' OR coalesce(p_details->>'password', '') = '' THEN
    RAISE EXCEPTION 'email and password required';
  END IF;
  UPDATE public.store_orders SET delivery_enc = public.store_encrypt(p_details), viewed_at = NULL WHERE id = p_order_id;
  INSERT INTO public.notifications (user_id, type, title_ar, title_en, body_ar, body_en)
  VALUES (o.user_id, 'store_delivery', 'تم تحديث بيانات طلبك', 'Your order details were updated',
          o.product_name || ' — افتح المتجر ← طلباتي لعرض البيانات.',
          o.product_name || ' — open Store → My orders to view the details.');
END;
$function$;
REVOKE ALL ON FUNCTION public.store_admin_update_delivery(uuid, jsonb) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.store_admin_update_delivery(uuid, jsonb) TO authenticated;
