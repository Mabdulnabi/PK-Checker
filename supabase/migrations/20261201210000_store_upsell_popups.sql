-- Upsell popups after a check (AI score or similarity above 20%): the admin chooses the store product each
-- one offers (store_settings), and every show / buy click / order made from a popup is logged (upsell_events)
-- so the admin sees how many customers saw it, clicked and actually bought.

ALTER TABLE public.store_settings ADD COLUMN IF NOT EXISTS upsell_ai_product_id uuid REFERENCES public.store_products(id) ON DELETE SET NULL;
ALTER TABLE public.store_settings ADD COLUMN IF NOT EXISTS upsell_sim_product_id uuid REFERENCES public.store_products(id) ON DELETE SET NULL;
-- The AI popup keeps offering QuillBot (as it did before this setting existed).
UPDATE public.store_settings SET upsell_ai_product_id = (
  SELECT id FROM public.store_products WHERE name_en ILIKE '%quill%bot%' OR name_ar ILIKE '%quill%bot%' ORDER BY created_at LIMIT 1)
WHERE id = 1 AND upsell_ai_product_id IS NULL;

CREATE TABLE IF NOT EXISTS public.upsell_events (
  id bigserial PRIMARY KEY,
  user_id uuid NOT NULL,
  kind text NOT NULL CHECK (kind IN ('ai', 'sim')),
  event text NOT NULL CHECK (event IN ('shown', 'click', 'order')),
  product_id uuid,
  order_id uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS upsell_events_kind_idx ON public.upsell_events (kind, event);
CREATE UNIQUE INDEX IF NOT EXISTS upsell_events_order_uniq ON public.upsell_events (order_id) WHERE order_id IS NOT NULL;
ALTER TABLE public.upsell_events ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Admins read upsell events" ON public.upsell_events;
CREATE POLICY "Admins read upsell events" ON public.upsell_events FOR SELECT USING (public.is_admin());

-- The customer's page logs its own events; an order must be the customer's own.
CREATE OR REPLACE FUNCTION public.upsell_log(p_kind text, p_event text, p_product_id uuid, p_order_id uuid DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
BEGIN
  IF auth.uid() IS NULL THEN RETURN; END IF;
  IF p_kind NOT IN ('ai', 'sim') OR p_event NOT IN ('shown', 'click', 'order') THEN RAISE EXCEPTION 'bad event'; END IF;
  IF p_event = 'order' THEN
    IF p_order_id IS NULL OR NOT EXISTS (SELECT 1 FROM public.store_orders WHERE id = p_order_id AND user_id = auth.uid()) THEN
      RAISE EXCEPTION 'order not found';
    END IF;
    INSERT INTO public.upsell_events (user_id, kind, event, product_id, order_id)
    VALUES (auth.uid(), p_kind, 'order', p_product_id, p_order_id) ON CONFLICT DO NOTHING;
  ELSE
    -- At most one "shown" and one "click" per customer, popup and product per hour (refreshes are not counted twice).
    IF NOT EXISTS (SELECT 1 FROM public.upsell_events WHERE user_id = auth.uid() AND kind = p_kind AND event = p_event
                   AND product_id IS NOT DISTINCT FROM p_product_id AND created_at > now() - interval '1 hour') THEN
      INSERT INTO public.upsell_events (user_id, kind, event, product_id) VALUES (auth.uid(), p_kind, p_event, p_product_id);
    END IF;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.upsell_log(text, text, uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.upsell_log(text, text, uuid, uuid) TO authenticated;

-- Numbers per popup and product. A purchase counts once the order is paid (not waiting, not refunded).
CREATE OR REPLACE FUNCTION public.admin_upsell_stats()
RETURNS TABLE(kind text, product_id uuid, product_name text, shown bigint, clicked bigint, buyers bigint, orders bigint, revenue_egp numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $$
  SELECT e.kind, e.product_id, coalesce(p.name_en, p.name_ar, '—'),
         count(DISTINCT e.user_id) FILTER (WHERE e.event = 'shown'),
         count(DISTINCT e.user_id) FILTER (WHERE e.event = 'click'),
         count(DISTINCT o.user_id) FILTER (WHERE o.status NOT IN ('pending_payment', 'refunded', 'cancelled')),
         count(DISTINCT o.id) FILTER (WHERE o.status NOT IN ('pending_payment', 'refunded', 'cancelled')),
         coalesce(sum(o.price_egp) FILTER (WHERE o.status NOT IN ('pending_payment', 'refunded', 'cancelled')), 0)
  FROM public.upsell_events e
  LEFT JOIN public.store_products p ON p.id = e.product_id
  LEFT JOIN public.store_orders o ON o.id = e.order_id AND e.event = 'order'
  WHERE public.has_permission('manage_store')
  GROUP BY e.kind, e.product_id, p.name_en, p.name_ar
  ORDER BY e.kind, 6 DESC;
$$;
REVOKE ALL ON FUNCTION public.admin_upsell_stats() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_upsell_stats() TO authenticated;
