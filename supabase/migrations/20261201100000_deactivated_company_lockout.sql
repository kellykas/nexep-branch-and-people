-- Deactivating a company must lock its people out, not just hide a badge.
--
-- Every tenant table has a restrictive company_isolation policy that asks for
-- private.current_company_id(). Requiring an active profile was not enough: a
-- deactivated company still returned its people's company id, so they kept
-- reading and posting. The join below makes an inactive company resolve to
-- NULL, exactly like an inactive profile:
--
--   * RLS hides every company row, including branches, accounts and the ledger.
--   * Posting functions resolve no company from the caller, and the tenant
--     inserts that default company_id from this function fail instead of
--     writing into a deactivated company.
--
-- A person can still read their own profile row (the profiles policy allows
-- that deliberately), so a locked-out employee can sign in and be told their
-- company is inactive instead of seeing a broken workspace.
--
-- Platform staff are unaffected: their access goes through
-- private.is_platform_staff(), not through a company, and they must remain
-- able to inspect and reactivate a deactivated company.

BEGIN;

CREATE OR REPLACE FUNCTION private.current_company_id()
RETURNS uuid
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT p.company_id
    FROM public.profiles p
    JOIN public.companies c ON c.id = p.company_id AND c.active
   WHERE p.id = auth.uid()
     AND p.active
$$;

COMMIT;
