-- The anonymous exposure check (scripts/anon-exposure.mjs) found four staff
-- routines still callable without a session:
--
--   staff_service_requests()             executable, refused inside the body
--   staff_service_request(uuid)          executable (static)
--   staff_reply_service_request(...)     executable (static)
--   set_service_request_status(...)      executable (static)
--
-- They were only revoked FROM PUBLIC (20261113120000_service_requests.sql:398),
-- which leaves the direct grant to anon that Supabase's default privileges add
-- when a function is created. Each one checks auth.uid() and raises, so no data
-- came back, but the grant should not be there: these are staff-only.
--
-- authenticated keeps its explicit grants and continues to use them. Nothing
-- anonymous calls these functions; the visitor-facing entry points are
-- create_service_request, get_service_request and add_service_request_message.

BEGIN;

REVOKE ALL ON FUNCTION public.staff_service_requests() FROM anon;
REVOKE ALL ON FUNCTION public.staff_service_request(uuid) FROM anon;
REVOKE ALL ON FUNCTION public.staff_reply_service_request(uuid, text) FROM anon;
REVOKE ALL ON FUNCTION public.set_service_request_status(uuid, text) FROM anon;

COMMIT;
