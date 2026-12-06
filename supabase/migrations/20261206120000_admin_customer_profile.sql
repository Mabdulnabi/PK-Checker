-- Full customer profile for the admin popup: top-ups, store purchases, store wallet moves and the
-- complete checks ledger (every addition and deduction), not only the latest 5. Admins only.
CREATE OR REPLACE FUNCTION public.admin_customer_profile(p_user_id uuid)
RETURNS jsonb
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  SELECT CASE WHEN NOT is_admin() THEN NULL ELSE jsonb_build_object(
    -- Top-ups (every attempt, with its status)
    'payments', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'id', p.id, 'created_at', p.created_at, 'amount', p.amount, 'currency', p.currency, 'gateway', p.gateway,
        'status', p.status, 'reference', COALESCE(p.reference, p.transaction_id), 'quantity', p.quantity,
        'pack_id', p.pack_id, 'package', sp.name_ar, 'package_en', sp.name_en, 'slots', sp.slots, 'slot_type', sp.slot_type,
        'failure_reason', p.failure_reason, 'verified_at', p.verified_at) ORDER BY p.created_at DESC)
      FROM payments p
      LEFT JOIN slot_packages sp ON sp.legacy_pack_id = p.pack_id OR sp.id::text = p.pack_id
      WHERE p.user_id = p_user_id), '[]'::jsonb),
    -- Store purchases
    'store_orders', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'id', so.id, 'created_at', so.created_at, 'product_name', so.product_name, 'plan_name', so.plan_name,
        'price_egp', so.price_egp, 'list_price_egp', so.list_price_egp, 'discount_egp', so.discount_egp,
        'coupon_code', so.coupon_code, 'status', so.status, 'delivery_type', so.delivery_type,
        'payment_method', so.payment_method, 'end_date', so.end_date) ORDER BY so.created_at DESC)
      FROM store_orders so WHERE so.user_id = p_user_id), '[]'::jsonb),
    'store_wallet', (SELECT jsonb_build_object('balance_egp', w.balance_egp, 'updated_at', w.updated_at)
                     FROM store_wallet w WHERE w.user_id = p_user_id),
    'store_wallet_tx', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('created_at', t.created_at, 'amount_egp', t.amount_egp, 'kind', t.kind, 'note', t.note)
                       ORDER BY t.created_at DESC)
      FROM store_wallet_tx t WHERE t.user_id = p_user_id), '[]'::jsonb),
    -- Checks ledger: + purchases / admin additions / codes, - checks / admin deductions, + refunds
    'ledger', COALESCE((
      SELECT jsonb_agg(e ORDER BY (e->>'at')::timestamptz DESC) FROM (
        -- Additions (one per purchase / admin add / redeem code)
        SELECT jsonb_build_object('at', g.granted_at, 'kind', 'grant', 'source', g.source, 'delta', g.slots_total,
          'slot_type', g.slot_type, 'package', pk.name_ar, 'package_en', pk.name_en, 'expires_at', g.expires_at,
          'note', adj.note, 'admin', adj.admin_name) AS e
        FROM customer_slot_grants g
        LEFT JOIN slot_packages pk ON pk.id = g.package_id
        LEFT JOIN LATERAL (
          SELECT a.note, ad.name AS admin_name FROM admin_slot_adjustments a LEFT JOIN admins ad ON ad.id = a.admin_id
          WHERE g.source = 'admin' AND a.user_id = g.user_id AND a.action = 'add_package'
            AND a.created_at BETWEEN g.granted_at - interval '10 seconds' AND g.granted_at + interval '10 seconds'
          ORDER BY abs(extract(epoch FROM a.created_at - g.granted_at)) LIMIT 1) adj ON true
        WHERE g.user_id = p_user_id
        UNION ALL
        -- A check used one slot
        SELECT jsonb_build_object('at', su.created_at, 'kind', 'check', 'delta', -1, 'slot_type', su.slot_type,
          'display_id', o.display_id, 'file_name', o.file_name, 'order_status', o.status, 'order_source', o.source)
        FROM slot_usages su LEFT JOIN orders o ON o.id = su.order_id
        WHERE su.user_id = p_user_id AND su.order_id IS NOT NULL
        UNION ALL
        -- The slot came back (failed / cancelled check)
        SELECT jsonb_build_object('at', su.updated_at, 'kind', 'refund', 'delta', 1, 'slot_type', su.slot_type,
          'display_id', o.display_id, 'file_name', o.file_name)
        FROM slot_usages su LEFT JOIN orders o ON o.id = su.order_id
        WHERE su.user_id = p_user_id AND su.status = 'released'
        UNION ALL
        -- Admin deductions (one row per deduction, not per slot)
        SELECT jsonb_build_object('at', a.created_at, 'kind', 'admin_deduct', 'delta', -a.slots, 'slot_type', a.slot_type,
          'note', a.note, 'admin', ad.name)
        FROM admin_slot_adjustments a LEFT JOIN admins ad ON ad.id = a.admin_id
        WHERE a.user_id = p_user_id AND a.action = 'deduct_slots'
        UNION ALL
        -- Other slot uses without an order (not admin deductions)
        SELECT jsonb_build_object('at', su.created_at, 'kind', 'other', 'delta', -1, 'slot_type', su.slot_type)
        FROM slot_usages su
        WHERE su.user_id = p_user_id AND su.order_id IS NULL AND su.idempotency_key NOT LIKE 'admin-deduct:%'
        UNION ALL
        -- Old wallet (before packages)
        SELECT jsonb_build_object('at', wt.created_at, 'kind', 'legacy', 'type', wt.type,
          'delta', CASE WHEN wt.type IN ('debit','admin_debit') THEN -abs(wt.amount) ELSE abs(wt.amount) END,
          'note', COALESCE(wt.admin_note, wt.description), 'admin', wt.admin_name)
        FROM wallet_transactions wt WHERE wt.user_id = p_user_id
      ) x), '[]'::jsonb)
  ) END;
$function$;

REVOKE ALL ON FUNCTION public.admin_customer_profile(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_customer_profile(uuid) TO authenticated;
