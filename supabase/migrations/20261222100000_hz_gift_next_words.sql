-- Applied as hz_gift_next_words: how many gift words end first (same Cairo day as the nearest expiry),
-- returned by hz_status and admin_hz_balances as gift_next_words.
create or replace function public.hz_gift_next_words(p_user uuid) returns integer
language sql stable security definer set search_path to 'public' as $$
  with g as (select words_total - words_used as left_, expires_at from hz_word_grants
              where user_id = p_user and source = 'gift' and words_used < words_total and expires_at > now())
  select coalesce(sum(left_), 0)::int from g
   where (expires_at at time zone 'Africa/Cairo')::date = (select (min(expires_at) at time zone 'Africa/Cairo')::date from g);
$$;
revoke all on function public.hz_gift_next_words(uuid) from public, anon;
-- hz_status adds 'gift_next_words', hz_gift_next_words(v_uid); admin_hz_balances adds gift_next_words per user
-- (patched in place with pg_get_functiondef + replace).
