-- Multi-company foundation (stage 1 of 3).
--
-- FinDesk was built for one company: company_settings held a single row, roles
-- were global, and no table carried a company. This migration introduces the
-- tenant boundary without changing how access already behaves.
--
--   * public.companies is the tenant register. Existing rows become the first
--     company, so current books, staff and settings stay intact.
--   * public.platform_staff holds our own staff. It is separate from per-company
--     roles on purpose: a company's super_admin is capped inside that company
--     and can never hold platform authority.
--   * Every tenant table gains company_id, backfilled, indexed and defaulted
--     from the signed-in user's company.
--   * Uniqueness that was global becomes per company: account, customer, branch
--     and network codes, journal references and every idempotency key repeat
--     legitimately across companies.
--   * Isolation is a RESTRICTIVE policy per table. Restrictive policies are ANDed
--     with the existing permissive ones, so every role and branch rule still
--     applies and nothing is loosened: a row must also belong to the caller's
--     company.
--
-- Stage 2 (20261130140000) scopes the posting functions and adds composite
-- company foreign keys. This file is written to be re-runnable.

BEGIN;

-- 1. Companies -------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.companies (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  legal_name text NOT NULL DEFAULT '',
  slug text NOT NULL UNIQUE,
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT companies_name_valid CHECK (length(trim(name)) BETWEEN 1 AND 80),
  CONSTRAINT companies_slug_valid CHECK (slug ~ '^[a-z0-9][a-z0-9-]{1,39}$')
);

DROP TRIGGER IF EXISTS companies_updated ON public.companies;
CREATE TRIGGER companies_updated BEFORE UPDATE ON public.companies
  FOR EACH ROW EXECUTE FUNCTION public.touch_updated_at();

ALTER TABLE public.companies ENABLE ROW LEVEL SECURITY;

INSERT INTO public.companies (name, legal_name, slug)
VALUES ('Nexep', '', 'nexep')
ON CONFLICT (slug) DO NOTHING;

-- 2. Platform staff --------------------------------------------------------

-- No CREATE TYPE ... IF NOT EXISTS in PostgreSQL, so guard the one dynamic
-- statement this migration needs.
DO $$
BEGIN
  CREATE TYPE public.platform_role AS ENUM ('platform_owner', 'platform_admin', 'platform_support');
EXCEPTION
  WHEN duplicate_object THEN NULL;
END $$;

CREATE TABLE IF NOT EXISTS public.platform_staff (
  user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  role public.platform_role NOT NULL DEFAULT 'platform_admin',
  created_at timestamptz NOT NULL DEFAULT now(),
  created_by uuid REFERENCES auth.users(id)
);

ALTER TABLE public.platform_staff ENABLE ROW LEVEL SECURITY;
-- No client may grant platform rights: reads only, and only your own row.
REVOKE ALL ON public.platform_staff FROM anon, authenticated;
GRANT ALL ON public.platform_staff TO service_role;

DROP POLICY IF EXISTS platform_staff_own_read ON public.platform_staff;
CREATE POLICY platform_staff_own_read ON public.platform_staff
  FOR SELECT TO authenticated USING (user_id = auth.uid());

-- Nobody can be platform staff until a row exists here. On a fresh project,
-- appoint the first owner once from the SQL editor (replace the address):
--
--   INSERT INTO public.platform_staff (user_id, role)
--   SELECT id, 'platform_owner' FROM auth.users WHERE email = 'owner@example.com'
--   ON CONFLICT (user_id) DO NOTHING;

-- 3. A person belongs to one company ---------------------------------------
-- Must exist before the helpers below, which read it.

ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS company_id uuid REFERENCES public.companies(id);
UPDATE public.profiles
   SET company_id = (SELECT id FROM public.companies WHERE slug = 'nexep')
 WHERE company_id IS NULL;
CREATE INDEX IF NOT EXISTS profiles_company_idx ON public.profiles (company_id);

-- 4. Tenant helpers --------------------------------------------------------

CREATE OR REPLACE FUNCTION private.is_platform_staff()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (SELECT 1 FROM public.platform_staff s WHERE s.user_id = auth.uid())
$$;

-- The company of the signed-in user, or NULL for platform staff and anybody
-- without an active profile. Requiring an active profile means a deactivated
-- employee loses every company read, not just the interface.
CREATE OR REPLACE FUNCTION private.current_company_id()
RETURNS uuid
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT p.company_id FROM public.profiles p WHERE p.id = auth.uid() AND p.active
$$;

-- The interface reads its own company through this wrapper.
CREATE OR REPLACE FUNCTION public.current_company_id()
RETURNS uuid
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public
AS $$ SELECT private.current_company_id() $$;

REVOKE ALL ON FUNCTION private.is_platform_staff() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.current_company_id() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.current_company_id() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.is_platform_staff() TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION private.current_company_id() TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.current_company_id() TO authenticated, service_role;

-- 5. Company column on every tenant table -----------------------------------
--
-- One loop because the change is identical for each table: add the column,
-- backfill, require it, default it from the caller, index it.

DO $$
DECLARE
  _company uuid := (SELECT id FROM public.companies WHERE slug = 'nexep');
  _table text;
  _tables text[] := ARRAY[
    'accounts', 'branch_assignments', 'branches', 'company_settings',
    'currency_transfers', 'customers', 'expenses', 'fx_amendments',
    'fx_currencies', 'fx_deletions', 'fx_rates', 'fx_transactions', 'incomes',
    'journal_entries', 'journal_lines', 'momo_currency_floats', 'momo_networks',
    'momo_pending_withdrawals', 'momo_reversals', 'momo_staff_floats',
    'momo_transactions', 'service_request_messages', 'service_requests',
    'user_roles'
  ];
BEGIN
  FOREACH _table IN ARRAY _tables LOOP
    EXECUTE format(
      'ALTER TABLE public.%I ADD COLUMN IF NOT EXISTS company_id uuid REFERENCES public.companies(id)',
      _table);
    EXECUTE format('UPDATE public.%I SET company_id = $1 WHERE company_id IS NULL', _table)
      USING _company;
    EXECUTE format('ALTER TABLE public.%I ALTER COLUMN company_id SET NOT NULL', _table);
    EXECUTE format(
      'ALTER TABLE public.%I ALTER COLUMN company_id SET DEFAULT private.current_company_id()',
      _table);
    EXECUTE format('CREATE INDEX IF NOT EXISTS %I ON public.%I (company_id)',
      _table || '_company_idx', _table);
  END LOOP;
END $$;

-- audit_log stays nullable: platform-level actions belong to no company. The
-- default keeps ordinary audit rows readable by the company they belong to.
ALTER TABLE public.audit_log ADD COLUMN IF NOT EXISTS company_id uuid REFERENCES public.companies(id);
ALTER TABLE public.audit_log ALTER COLUMN company_id SET DEFAULT private.current_company_id();
CREATE INDEX IF NOT EXISTS audit_log_company_idx ON public.audit_log (company_id);

-- company_settings becomes one row per company instead of one row overall.
ALTER TABLE public.company_settings ADD COLUMN IF NOT EXISTS company_id uuid REFERENCES public.companies(id);
UPDATE public.company_settings
   SET company_id = (SELECT id FROM public.companies WHERE slug = 'nexep')
 WHERE company_id IS NULL;
ALTER TABLE public.company_settings DROP CONSTRAINT IF EXISTS company_settings_pkey;
ALTER TABLE public.company_settings DROP COLUMN IF EXISTS id;
ALTER TABLE public.company_settings ALTER COLUMN company_id SET NOT NULL;
ALTER TABLE public.company_settings ADD PRIMARY KEY (company_id);

-- 6. Uniqueness becomes per company ----------------------------------------
--
-- Account, network and currency codes are referenced by foreign keys, so those
-- keys are rebuilt as company-aware pairs. Without this a second company could
-- not even copy the standard chart of accounts.

-- Everything that points at a key rebuilt below is dropped first: both the
-- original single-column keys and the company-aware pairs this file creates,
-- so the file can run again without a dependency error.
ALTER TABLE public.momo_networks DROP CONSTRAINT IF EXISTS momo_networks_float_account_code_fkey;
ALTER TABLE public.momo_currency_floats DROP CONSTRAINT IF EXISTS momo_currency_floats_float_account_code_fkey;
ALTER TABLE public.momo_currency_floats DROP CONSTRAINT IF EXISTS momo_currency_floats_network_fkey;
ALTER TABLE public.momo_currency_floats DROP CONSTRAINT IF EXISTS momo_currency_floats_currency_fkey;
ALTER TABLE public.momo_pending_withdrawals DROP CONSTRAINT IF EXISTS momo_pending_withdrawals_network_fkey;
ALTER TABLE public.momo_staff_floats DROP CONSTRAINT IF EXISTS momo_staff_floats_network_fkey;

ALTER TABLE public.momo_networks DROP CONSTRAINT IF EXISTS momo_networks_company_float_account_fkey;
ALTER TABLE public.momo_currency_floats DROP CONSTRAINT IF EXISTS momo_currency_floats_company_float_account_fkey;
ALTER TABLE public.momo_currency_floats DROP CONSTRAINT IF EXISTS momo_currency_floats_company_network_fkey;
ALTER TABLE public.momo_currency_floats DROP CONSTRAINT IF EXISTS momo_currency_floats_company_currency_fkey;
ALTER TABLE public.momo_pending_withdrawals DROP CONSTRAINT IF EXISTS momo_pending_withdrawals_company_network_fkey;
ALTER TABLE public.momo_staff_floats DROP CONSTRAINT IF EXISTS momo_staff_floats_company_network_fkey;

-- Chart of accounts.
ALTER TABLE public.accounts DROP CONSTRAINT IF EXISTS accounts_code_key;
ALTER TABLE public.accounts DROP CONSTRAINT IF EXISTS accounts_company_code_key;
ALTER TABLE public.accounts ADD CONSTRAINT accounts_company_code_key UNIQUE (company_id, code);

-- Mobile money networks and currencies: keyed by company.
ALTER TABLE public.momo_networks DROP CONSTRAINT IF EXISTS momo_networks_pkey;
ALTER TABLE public.momo_networks ADD PRIMARY KEY (company_id, code);

ALTER TABLE public.fx_currencies DROP CONSTRAINT IF EXISTS fx_currencies_pkey;
ALTER TABLE public.fx_currencies ADD PRIMARY KEY (company_id, code);

-- Per-currency floats.
ALTER TABLE public.momo_currency_floats DROP CONSTRAINT IF EXISTS momo_currency_floats_pkey;
ALTER TABLE public.momo_currency_floats DROP CONSTRAINT IF EXISTS momo_currency_floats_float_account_code_key;
ALTER TABLE public.momo_currency_floats DROP CONSTRAINT IF EXISTS momo_currency_floats_company_account_key;
ALTER TABLE public.momo_currency_floats ADD PRIMARY KEY (company_id, network, currency);
ALTER TABLE public.momo_currency_floats
  ADD CONSTRAINT momo_currency_floats_company_account_key UNIQUE (company_id, float_account_code);

-- The same references, now guaranteed to stay inside one company.
ALTER TABLE public.momo_networks ADD CONSTRAINT momo_networks_company_float_account_fkey
  FOREIGN KEY (company_id, float_account_code) REFERENCES public.accounts (company_id, code);

ALTER TABLE public.momo_currency_floats ADD CONSTRAINT momo_currency_floats_company_float_account_fkey
  FOREIGN KEY (company_id, float_account_code) REFERENCES public.accounts (company_id, code);

ALTER TABLE public.momo_currency_floats ADD CONSTRAINT momo_currency_floats_company_network_fkey
  FOREIGN KEY (company_id, network) REFERENCES public.momo_networks (company_id, code);

ALTER TABLE public.momo_currency_floats ADD CONSTRAINT momo_currency_floats_company_currency_fkey
  FOREIGN KEY (company_id, currency) REFERENCES public.fx_currencies (company_id, code);

ALTER TABLE public.momo_pending_withdrawals ADD CONSTRAINT momo_pending_withdrawals_company_network_fkey
  FOREIGN KEY (company_id, network) REFERENCES public.momo_networks (company_id, code);

ALTER TABLE public.momo_staff_floats ADD CONSTRAINT momo_staff_floats_company_network_fkey
  FOREIGN KEY (company_id, network) REFERENCES public.momo_networks (company_id, code);

-- Business reference numbers.
ALTER TABLE public.customers DROP CONSTRAINT IF EXISTS customers_code_key;
ALTER TABLE public.customers DROP CONSTRAINT IF EXISTS customers_company_code_key;
ALTER TABLE public.customers ADD CONSTRAINT customers_company_code_key UNIQUE (company_id, code);

ALTER TABLE public.branches DROP CONSTRAINT IF EXISTS branches_code_key;
ALTER TABLE public.branches DROP CONSTRAINT IF EXISTS branches_company_code_key;
ALTER TABLE public.branches ADD CONSTRAINT branches_company_code_key UNIQUE (company_id, code);

ALTER TABLE public.journal_entries DROP CONSTRAINT IF EXISTS journal_entries_reference_key;
ALTER TABLE public.journal_entries DROP CONSTRAINT IF EXISTS journal_entries_company_reference_key;
ALTER TABLE public.journal_entries
  ADD CONSTRAINT journal_entries_company_reference_key UNIQUE (company_id, reference);

-- Idempotency keys belong to the company that sent them. A retry from one
-- company must never collide with another company's key.
ALTER TABLE public.journal_entries DROP CONSTRAINT IF EXISTS journal_entries_idempotency_key_key;
ALTER TABLE public.journal_entries DROP CONSTRAINT IF EXISTS journal_entries_company_idempotency_key;
ALTER TABLE public.journal_entries
  ADD CONSTRAINT journal_entries_company_idempotency_key UNIQUE (company_id, idempotency_key);

ALTER TABLE public.momo_transactions DROP CONSTRAINT IF EXISTS momo_transactions_idempotency_key_key;
ALTER TABLE public.momo_transactions DROP CONSTRAINT IF EXISTS momo_transactions_company_idempotency_key;
ALTER TABLE public.momo_transactions
  ADD CONSTRAINT momo_transactions_company_idempotency_key UNIQUE (company_id, idempotency_key);

ALTER TABLE public.fx_transactions DROP CONSTRAINT IF EXISTS fx_transactions_idempotency_key_key;
ALTER TABLE public.fx_transactions DROP CONSTRAINT IF EXISTS fx_transactions_company_idempotency_key;
ALTER TABLE public.fx_transactions
  ADD CONSTRAINT fx_transactions_company_idempotency_key UNIQUE (company_id, idempotency_key);

ALTER TABLE public.expenses DROP CONSTRAINT IF EXISTS expenses_idempotency_key_key;
ALTER TABLE public.expenses DROP CONSTRAINT IF EXISTS expenses_company_idempotency_key;
ALTER TABLE public.expenses
  ADD CONSTRAINT expenses_company_idempotency_key UNIQUE (company_id, idempotency_key);

ALTER TABLE public.incomes DROP CONSTRAINT IF EXISTS incomes_idempotency_key_key;
ALTER TABLE public.incomes DROP CONSTRAINT IF EXISTS incomes_company_idempotency_key;
ALTER TABLE public.incomes
  ADD CONSTRAINT incomes_company_idempotency_key UNIQUE (company_id, idempotency_key);

ALTER TABLE public.currency_transfers DROP CONSTRAINT IF EXISTS currency_transfers_idempotency_key_key;
ALTER TABLE public.currency_transfers DROP CONSTRAINT IF EXISTS currency_transfers_company_idempotency_key;
ALTER TABLE public.currency_transfers
  ADD CONSTRAINT currency_transfers_company_idempotency_key UNIQUE (company_id, idempotency_key);

-- 7. Roles are per company -------------------------------------------------

ALTER TABLE public.user_roles DROP CONSTRAINT IF EXISTS user_roles_user_id_role_key;
ALTER TABLE public.user_roles DROP CONSTRAINT IF EXISTS user_roles_company_user_role_key;
ALTER TABLE public.user_roles
  ADD CONSTRAINT user_roles_company_user_role_key UNIQUE (company_id, user_id, role);

-- has_role reports a role only when the role row and the profile agree on the
-- company, so a company admin can never satisfy a check aimed elsewhere.
CREATE OR REPLACE FUNCTION private.has_role(_user_id uuid, _role public.app_role)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.user_roles r
    JOIN public.profiles p ON p.id = r.user_id
    WHERE r.user_id = _user_id
      AND r.role = _role
      AND p.active
      AND r.company_id = p.company_id
  )
$$;

CREATE OR REPLACE FUNCTION private.is_staff_admin()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT private.is_platform_staff()
      OR private.has_role(auth.uid(), 'super_admin')
      OR private.has_role(auth.uid(), 'company_owner')
$$;

REVOKE ALL ON FUNCTION private.has_role(uuid, public.app_role) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.is_staff_admin() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.has_role(uuid, public.app_role) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION private.is_staff_admin() TO authenticated, service_role;

-- 8. Company isolation ------------------------------------------------------
--
-- One policy per table, restrictive so it ANDs with the existing rules.

DO $$
DECLARE
  _table text;
  _tables text[] := ARRAY[
    'accounts', 'audit_log', 'branch_assignments', 'branches', 'company_settings',
    'currency_transfers', 'customers', 'expenses', 'fx_amendments',
    'fx_currencies', 'fx_deletions', 'fx_rates', 'fx_transactions', 'incomes',
    'journal_entries', 'journal_lines', 'momo_currency_floats', 'momo_networks',
    'momo_pending_withdrawals', 'momo_reversals', 'momo_staff_floats',
    'momo_transactions', 'service_request_messages',
    'service_requests', 'user_roles'
  ];
BEGIN
  FOREACH _table IN ARRAY _tables LOOP
    EXECUTE format('DROP POLICY IF EXISTS company_isolation ON public.%I', _table);
    EXECUTE format($f$
      CREATE POLICY company_isolation ON public.%I
        AS RESTRICTIVE FOR ALL TO authenticated
        USING (company_id = private.current_company_id() OR private.is_platform_staff())
        WITH CHECK (company_id = private.current_company_id() OR private.is_platform_staff())
    $f$, _table);
  END LOOP;
END $$;

-- profiles is not in the loop above: a person must always read their own row,
-- even before it has a company (otherwise a mis-provisioned sign-in sees nothing).
DROP POLICY IF EXISTS company_isolation ON public.profiles;
CREATE POLICY company_isolation ON public.profiles
  AS RESTRICTIVE FOR ALL TO authenticated
  USING (
    id = auth.uid()
    OR company_id = private.current_company_id()
    OR private.is_platform_staff()
  )
  WITH CHECK (
    id = auth.uid()
    OR company_id = private.current_company_id()
    OR private.is_platform_staff()
  );

-- companies: your own row, or every company for platform staff.
DROP POLICY IF EXISTS companies_read ON public.companies;
CREATE POLICY companies_read ON public.companies
  FOR SELECT TO authenticated
  USING (id = private.current_company_id() OR private.is_platform_staff());

DROP POLICY IF EXISTS companies_platform_manage ON public.companies;
CREATE POLICY companies_platform_manage ON public.companies
  FOR ALL TO authenticated
  USING (private.is_platform_staff())
  WITH CHECK (private.is_platform_staff());

-- 9. New staff land in a company --------------------------------------------

-- Auth sign-ups carry no session, so auth.uid() is NULL here. The company comes
-- from the invite metadata; the single-active-company fallback covers console
-- sign-ups while only one company exists. With several companies and no
-- metadata the profile is left without a company, which grants nothing.
CREATE OR REPLACE FUNCTION public.create_staff_profile()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _company uuid := NULLIF(NEW.raw_user_meta_data ->> 'company_id', '')::uuid;
BEGIN
  IF _company IS NULL AND (SELECT count(*) FROM public.companies WHERE active) = 1 THEN
    SELECT c.id INTO _company FROM public.companies c WHERE c.active;
  END IF;

  INSERT INTO public.profiles (id, display_name, email, company_id)
  VALUES (NEW.id, coalesce(NEW.raw_user_meta_data ->> 'display_name', ''),
          coalesce(NEW.email, ''), _company)
  ON CONFLICT (id) DO NOTHING;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.create_staff_profile() FROM PUBLIC, anon, authenticated;

-- 10. Anonymous intake belongs to the only company ---------------------------
--
-- The public request form has no session, so it cannot resolve a company from
-- the caller. Until the public form is addressed per company, a request may be
-- created only while exactly one company is active; with more than one it must
-- fail loudly rather than guess a tenant.

CREATE OR REPLACE FUNCTION private.assign_request_company()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  IF NEW.company_id IS NOT NULL THEN
    RETURN NEW;
  END IF;

  IF (SELECT count(*) FROM public.companies WHERE active) <> 1 THEN
    RAISE EXCEPTION 'Public requests need a company-specific link';
  END IF;

  SELECT c.id INTO NEW.company_id FROM public.companies c WHERE c.active;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS service_requests_company ON public.service_requests;
CREATE TRIGGER service_requests_company BEFORE INSERT ON public.service_requests
  FOR EACH ROW EXECUTE FUNCTION private.assign_request_company();

-- A message always belongs to its request's company.
CREATE OR REPLACE FUNCTION private.inherit_message_company()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  IF NEW.company_id IS NULL THEN
    SELECT r.company_id INTO NEW.company_id
      FROM public.service_requests r WHERE r.id = NEW.request_id;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS service_request_messages_company ON public.service_request_messages;
CREATE TRIGGER service_request_messages_company BEFORE INSERT ON public.service_request_messages
  FOR EACH ROW EXECUTE FUNCTION private.inherit_message_company();

REVOKE ALL ON FUNCTION private.assign_request_company() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.inherit_message_company() FROM PUBLIC, anon, authenticated;

-- 11. Audit rows carry the company of the row they describe ------------------

CREATE OR REPLACE FUNCTION private.write_audit()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  r jsonb;
  _company uuid;
BEGIN
  r := CASE WHEN TG_OP = 'DELETE' THEN to_jsonb(OLD) ELSE to_jsonb(NEW) END;

  -- From the row itself where it has a company, otherwise from the actor.
  _company := coalesce((r ->> 'company_id')::uuid, private.current_company_id());

  INSERT INTO public.audit_log
    (company_id, actor_id, table_name, action, record_id, old_data, new_data)
  VALUES
    (_company, auth.uid(), TG_TABLE_NAME, TG_OP, r->>'id',
     CASE WHEN TG_OP <> 'INSERT' THEN to_jsonb(OLD) END,
     CASE WHEN TG_OP <> 'DELETE' THEN to_jsonb(NEW) END);
  RETURN NULL;
END $$;

-- Existing rows written before this migration belong to the only company.
UPDATE public.audit_log
   SET company_id = (SELECT id FROM public.companies WHERE slug = 'nexep')
 WHERE company_id IS NULL;

REVOKE ALL ON FUNCTION private.write_audit() FROM PUBLIC, anon, authenticated;

COMMIT;
