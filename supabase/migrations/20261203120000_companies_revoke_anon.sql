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
-- SELECT for authenticated stays: the policy needs a privilege underneath it.
-- Writes stay with the service role, which the platform functions use.

BEGIN;

REVOKE ALL ON TABLE public.companies FROM anon;
REVOKE ALL ON TABLE public.companies FROM PUBLIC;

GRANT SELECT ON TABLE public.companies TO authenticated;

COMMIT;
