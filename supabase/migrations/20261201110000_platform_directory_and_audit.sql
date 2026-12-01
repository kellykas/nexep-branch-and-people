-- Platform control: a cheap directory read and an append-only action trail.
--
-- Rules enforced here, not in the UI:
--   * Both functions and the audit table are readable only by platform staff.
--     A company administrator gets an error, not an empty page, so a missing
--     grant cannot be mistaken for a working screen.
--   * The directory counts staff and branches in PostgreSQL. The old screen
--     selected every profile and branch row in the browser and tallied them
--     client-side, which shipped the whole platform's staff list to one tab.
--   * Platform actions are append-only. There is no UPDATE or DELETE grant and
--     a trigger refuses both even for a role that bypasses RLS, so a record of
--     who created, deactivated or recovered a company cannot be quietly edited.

BEGIN;

-- 1. Company directory -------------------------------------------------------

CREATE OR REPLACE FUNCTION public.platform_company_directory()
RETURNS TABLE (
  id uuid,
  name text,
  slug text,
  active boolean,
  created_at timestamptz,
  staff_count integer,
  branch_count integer,
  admin_email text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT private.is_platform_staff() THEN
    RAISE EXCEPTION 'Only platform staff can list companies.' USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  SELECT
    c.id,
    c.name,
    c.slug,
    c.active,
    c.created_at,
    (SELECT count(*)::int FROM public.profiles p WHERE p.company_id = c.id),
    (SELECT count(*)::int FROM public.branches b WHERE b.company_id = c.id),
    (
      SELECT p.email
      FROM public.profiles p
      JOIN public.user_roles r ON r.user_id = p.id AND r.company_id = p.company_id
      WHERE p.company_id = c.id
        AND r.role IN ('super_admin', 'company_owner')
        AND p.active
      ORDER BY r.role, p.created_at
      LIMIT 1
    )
  FROM public.companies c
  ORDER BY c.name;
END $$;

REVOKE ALL ON FUNCTION public.platform_company_directory() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.platform_company_directory() TO authenticated, service_role;

-- 2. Append-only platform audit log -----------------------------------------

CREATE TABLE IF NOT EXISTS public.platform_audit_log (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  actor_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  actor_email text,
  action text NOT NULL,
  company_id uuid REFERENCES public.companies(id) ON DELETE SET NULL,
  detail jsonb NOT NULL DEFAULT '{}'::jsonb,
  occurred_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT platform_audit_action_named CHECK (length(trim(action)) BETWEEN 1 AND 80)
);

CREATE INDEX IF NOT EXISTS platform_audit_log_company_idx
  ON public.platform_audit_log (company_id, occurred_at DESC);
CREATE INDEX IF NOT EXISTS platform_audit_log_occurred_idx
  ON public.platform_audit_log (occurred_at DESC);

ALTER TABLE public.platform_audit_log ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.platform_audit_log FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.platform_audit_log TO authenticated;

DROP POLICY IF EXISTS platform_audit_read ON public.platform_audit_log;
CREATE POLICY platform_audit_read ON public.platform_audit_log
  FOR SELECT TO authenticated
  USING (private.is_platform_staff());

CREATE OR REPLACE FUNCTION private.platform_audit_immutable()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  RAISE EXCEPTION 'The platform audit log is append-only.' USING ERRCODE = '42501';
END $$;

DROP TRIGGER IF EXISTS platform_audit_log_immutable ON public.platform_audit_log;
CREATE TRIGGER platform_audit_log_immutable
  BEFORE UPDATE OR DELETE ON public.platform_audit_log
  FOR EACH ROW EXECUTE FUNCTION private.platform_audit_immutable();

COMMIT;
