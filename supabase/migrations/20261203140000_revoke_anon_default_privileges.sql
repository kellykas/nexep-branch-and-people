-- Background: Supabase's schema defaults grant ALL on every new table in public
-- to anon, which is how 24 tables in this project ended up answering anonymous
-- requests with HTTP 200 and an empty array. Row level security hid the rows,
-- but the grants made the tables reachable and probe-able.
--
-- 20261203130000_revoke_anon_table_grants.sql cleaned up the tables that exist.
-- This migration changes the default for the next ones, so a new table starts
-- closed to anonymous callers and has to be opened deliberately:
--
--   GRANT SELECT ON TABLE public.new_table TO anon;   -- only if truly public
--
-- Anonymous reads in this app go through SECURITY DEFINER functions, which are
-- granted to anon one at a time, so no table needs the privilege.
--
-- Scope: tables created by the migration role (postgres). Objects created by a
-- different owner keep that owner's defaults; every table in this schema is
-- created by migrations, so that is the whole surface. Existing privileges are
-- untouched — 20261203130000 already took care of them.

BEGIN;

ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON TABLES FROM anon;

COMMIT;
