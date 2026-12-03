-- public.companies was revoked from anon and authenticated by hand; every other
-- table in public still carried the grants Supabase's default privileges give a
-- new table, so an unauthenticated GET answered HTTP 200 with an empty array.
-- None of the rows leaked (row level security filtered them), but the tables
-- advertised themselves and accepted work from callers with no session.
--
-- No anonymous page reads a table directly. Every public read is a SECURITY
-- DEFINER function that is granted to anon on its own:
--   public_branding()                  sign-in and marketing branding
--   get_staff_id_card(uuid)            printed ID card
--   get_public_receipt(text, uuid)     shared receipt
--   get_public_receipt_company(...)    receipt header
--   get_service_request(text)          customer request thread
--   add_service_request_message(...)   customer reply
--   submit_company_application(...)    /portal registration
-- Those functions run as their owner, so they keep working without a table
-- privilege. The storage.objects policy for the public branding logo lives in
-- the storage schema and is untouched.
--
-- This revokes table and view privileges from anon and PUBLIC only. Grants that
-- authenticated already holds are left exactly as they are: several tables
-- (platform_staff, company_applications, platform_audit_log, service_requests)
-- are deliberately closed to it, and a blanket GRANT would reopen them.

BEGIN;

DO $$
DECLARE
  target record;
BEGIN
  FOR target IN
    SELECT c.relname
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relkind IN ('r', 'p', 'v', 'm')  -- tables, partitioned tables, views
  LOOP
    EXECUTE format('REVOKE ALL ON TABLE public.%I FROM anon, PUBLIC', target.relname);
  END LOOP;
END
$$;

COMMIT;
