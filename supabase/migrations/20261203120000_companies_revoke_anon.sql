-- companies is the tenant register: one row per company with its name, legal
-- name, slug and active flag. Nothing public reads it. The platform screen reads
-- it through platform_company_directory() (SECURITY DEFINER) and the service
-- role, and a signed-in company may read its own row through companies_read.
--
-- Supabase's schema default privileges grant ALL on new tables in public to
-- anon, so an unauthenticated GET answered HTTP 200 with an empty array. No rows
-- leaked, because the policy is TO authenticated, but an anonymous caller could
-- still query the table and probe it. Remove the privilege outright.
--
-- No client writes this table either. Every platform action that changes a
-- company runs in a server function with the service role, which is not subject
-- to these grants, and a signed-in company only ever reads its own row. So
-- authenticated keeps SELECT for the policy and loses the rest of what the
-- default privileges handed it; INSERT, UPDATE and DELETE stop at the grant
-- before RLS is even consulted.

BEGIN;

REVOKE ALL ON TABLE public.companies FROM anon;
REVOKE ALL ON TABLE public.companies FROM PUBLIC;
REVOKE ALL ON TABLE public.companies FROM authenticated;

GRANT SELECT ON TABLE public.companies TO authenticated;

COMMIT;
