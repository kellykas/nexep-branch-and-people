-- Functions were the other half of the exposure. PostgreSQL grants EXECUTE on a
-- new function to PUBLIC by default, and Supabase's schema defaults add an
-- explicit grant to anon, so every new function in public was callable by an
-- anonymous caller. For a SECURITY DEFINER function that is the same reach a
-- table grant gave: the caller never needs a row privilege, only the function.
--
-- Two details decide the shape of this migration.
--
-- 1. The PUBLIC default is global. PostgreSQL cannot remove it per schema:
--    `alter default privileges in schema public revoke execute on functions
--    from public` is accepted and stores nothing, so the revoke below is global
--    (for the role that runs migrations, postgres). Anonymous grants are revoked
--    globally for the same reason.
--
-- 2. authenticated keeps EXECUTE by default, per schema. RLS policies call
--    private.current_company_id() and private.is_platform_staff() as the
--    querying role, so a future helper used in a policy needs EXECUTE for
--    authenticated or the policy fails closed and the screen goes blank.
--
-- Trigger functions need nothing here: PostgreSQL checks EXECUTE when the
-- trigger is created, not when it fires. The one function in this schema that
-- still relied on the default, public.touch_updated_at(), is revoked explicitly
-- below; it is used only by BEFORE UPDATE triggers, which keep working.
--
-- Existing functions keep their grants. A future SECURITY DEFINER function has
-- to be opened deliberately, in the same statement that creates it:
--
--   grant execute on function public.my_rpc(...) to anon;   -- only if public
--
-- Scope: functions created by the migration role (postgres). Objects created by
-- supabase_auth_admin or storage_admin keep their own defaults.

BEGIN;

ALTER DEFAULT PRIVILEGES REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES REVOKE ALL ON FUNCTIONS FROM anon;

ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT EXECUTE ON FUNCTIONS TO authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA private GRANT EXECUTE ON FUNCTIONS TO authenticated;

-- The audit's one finding: a trigger function that only had the default grant.
REVOKE ALL ON FUNCTION public.touch_updated_at() FROM anon, PUBLIC;

COMMIT;
