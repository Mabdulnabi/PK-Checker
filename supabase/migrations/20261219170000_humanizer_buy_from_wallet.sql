-- Word packs are paid from the store wallet (topped up with any of the site's payment methods).
create or replace function public.hz_buy_pack(p_pack text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid(); pk hz_word_packs%rowtype; v_bal numeric; v_tx bigint; v_grant uuid;
begin
  if v_uid is null then raise exception 'NOT_AUTHENTICATED'; end if;
  select * into pk from hz_word_packs where id = p_pack and is_active;
  if not found then return jsonb_build_object('error', 'PACK_NOT_FOUND'); end if;
  insert into store_wallet (user_id, balance_egp) values (v_uid, 0) on conflict (user_id) do nothing;
  select balance_egp into v_bal from store_wallet where user_id = v_uid for update;
  if v_bal < pk.price_egp then
    return jsonb_build_object('error', 'INSUFFICIENT_BALANCE', 'balance_egp', v_bal, 'price_egp', pk.price_egp);
  end if;
  update store_wallet set balance_egp = balance_egp - pk.price_egp, updated_at = now() where user_id = v_uid;
  insert into store_wallet_tx (user_id, amount_egp, kind, note)
  values (v_uid, -pk.price_egp, 'purchase', 'AI Humanizer - ' || pk.name_en)
  returning id into v_tx;
  insert into hz_word_grants (user_id, pack_id, words_total, granted_at, expires_at, source, source_ref)
  values (v_uid, pk.id, pk.words, now(),
          case when pk.expiry_days is null then null else now() + make_interval(days => pk.expiry_days) end,
          'purchase', 'wallet_tx:' || v_tx)
  returning id into v_grant;
  return jsonb_build_object('ok', true, 'grant_id', v_grant, 'words', pk.words,
                            'balance_egp', v_bal - pk.price_egp, 'words_balance', hz_words_balance(v_uid));
end $$;
revoke all on function public.hz_buy_pack(text) from public, anon;
grant execute on function public.hz_buy_pack(text) to authenticated;
