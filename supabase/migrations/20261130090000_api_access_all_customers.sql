-- The Developer API is open to every customer (existing and new), not only testing accounts.
-- Anyone with a customer profile may create a key, set a webhook and call the API; an admin can still
-- revoke any key from the admin dashboard (Developer API tab).
CREATE OR REPLACE FUNCTION public.api_access_allowed(p_user uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ SELECT p_user IS NOT NULL AND EXISTS (SELECT 1 FROM users_profile u WHERE u.user_id = p_user); $function$;
