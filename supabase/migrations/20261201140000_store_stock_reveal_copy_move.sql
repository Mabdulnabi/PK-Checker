-- Store stock tools for admins (manage_store): read one item's password in the edit form, copy an item
-- (to the same or another plan), and move an available item to another plan.

CREATE OR REPLACE FUNCTION public.store_admin_stock_secret(p_item_id uuid)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'extensions'
AS $$
DECLARE d jsonb;
BEGIN
  IF NOT public.has_permission('manage_store') THEN RAISE EXCEPTION 'not allowed'; END IF;
  SELECT public.store_decrypt(credential_enc) INTO d FROM public.store_stock_items WHERE id = p_item_id;
  IF d IS NULL THEN RAISE EXCEPTION 'item not found'; END IF;
  RETURN d->>'password';
END;
$$;
REVOKE ALL ON FUNCTION public.store_admin_stock_secret(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.store_admin_stock_secret(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.store_admin_copy_stock(p_item_id uuid, p_plan_id uuid, p_count int DEFAULT 1)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'extensions'
AS $$
DECLARE s record; i int;
BEGIN
  IF NOT public.has_permission('manage_store') THEN RAISE EXCEPTION 'not allowed'; END IF;
  IF p_count IS NULL OR p_count < 1 OR p_count > 100 THEN RAISE EXCEPTION 'count must be 1-100'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.store_plans WHERE id = p_plan_id) THEN RAISE EXCEPTION 'plan not found'; END IF;
  SELECT * INTO s FROM public.store_stock_items WHERE id = p_item_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'item not found'; END IF;
  FOR i IN 1..p_count LOOP
    INSERT INTO public.store_stock_items (plan_id, credential_enc) VALUES (p_plan_id, s.credential_enc);
  END LOOP;
  RETURN p_count;
END;
$$;
REVOKE ALL ON FUNCTION public.store_admin_copy_stock(uuid, uuid, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.store_admin_copy_stock(uuid, uuid, int) TO authenticated;

CREATE OR REPLACE FUNCTION public.store_admin_move_stock(p_item_id uuid, p_plan_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'extensions'
AS $$
BEGIN
  IF NOT public.has_permission('manage_store') THEN RAISE EXCEPTION 'not allowed'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.store_plans WHERE id = p_plan_id) THEN RAISE EXCEPTION 'plan not found'; END IF;
  UPDATE public.store_stock_items SET plan_id = p_plan_id WHERE id = p_item_id AND status = 'available';
  IF NOT FOUND THEN RAISE EXCEPTION 'item not available'; END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.store_admin_move_stock(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.store_admin_move_stock(uuid, uuid) TO authenticated;
