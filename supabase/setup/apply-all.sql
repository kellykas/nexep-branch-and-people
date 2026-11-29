-- FinDesk: complete database setup for an empty Supabase project.
-- Concatenates every file in supabase/migrations/ in filename order, inside one transaction.
-- Run once in the Supabase SQL editor on a fresh project. Do not run it on a database that already has these tables.

BEGIN;

-- ===== 20261102080254_094548f8-ee51-4fbf-982a-a0a1f8f5550e.sql =====
CREATE TYPE public.app_role AS ENUM ('super_admin','company_owner','general_manager','branch_manager','supervisor','forex_teller','mobile_money_teller','accountant','auditor');
CREATE FUNCTION public.touch_updated_at() RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$ BEGIN NEW.updated_at = now(); RETURN NEW; END $$;
CREATE TABLE public.profiles (id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE, display_name text NOT NULL DEFAULT '', active boolean NOT NULL DEFAULT true, created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now());
GRANT SELECT, UPDATE ON public.profiles TO authenticated;
GRANT ALL ON public.profiles TO service_role;
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
CREATE POLICY profiles_own_read ON public.profiles FOR SELECT TO authenticated USING (id = auth.uid());
CREATE TABLE public.user_roles (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE, role public.app_role NOT NULL, created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(), UNIQUE(user_id,role));
GRANT SELECT, INSERT, UPDATE, DELETE ON public.user_roles TO authenticated;
GRANT ALL ON public.user_roles TO service_role;
ALTER TABLE public.user_roles ENABLE ROW LEVEL SECURITY;
CREATE POLICY roles_own_read ON public.user_roles FOR SELECT TO authenticated USING(user_id = auth.uid());
CREATE FUNCTION public.has_role(_user_id uuid, _role public.app_role) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$ SELECT EXISTS (SELECT 1 FROM public.user_roles r JOIN public.profiles p ON p.id = r.user_id WHERE r.user_id = _user_id AND r.role = _role AND p.active) $$;
REVOKE ALL ON FUNCTION public.has_role(uuid,public.app_role) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.has_role(uuid,public.app_role) TO authenticated, service_role;
CREATE FUNCTION public.is_staff_admin() RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$ SELECT public.has_role(auth.uid(),'super_admin') OR public.has_role(auth.uid(),'company_owner') $$;
REVOKE ALL ON FUNCTION public.is_staff_admin() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_staff_admin() TO authenticated,service_role;
CREATE POLICY profiles_admin_read ON public.profiles FOR SELECT TO authenticated USING(public.is_staff_admin());
CREATE POLICY profiles_admin_update ON public.profiles FOR UPDATE TO authenticated USING(public.is_staff_admin()) WITH CHECK(public.is_staff_admin());
CREATE POLICY roles_admin_manage ON public.user_roles FOR ALL TO authenticated USING(public.is_staff_admin()) WITH CHECK(public.is_staff_admin());
CREATE TABLE public.branches (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), code text NOT NULL UNIQUE, name text NOT NULL, address text NOT NULL DEFAULT '', active boolean NOT NULL DEFAULT true, created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now());
GRANT SELECT, INSERT, UPDATE ON public.branches TO authenticated;
GRANT ALL ON public.branches TO service_role;
ALTER TABLE public.branches ENABLE ROW LEVEL SECURITY;
CREATE POLICY branches_admin_manage ON public.branches FOR ALL TO authenticated USING(public.is_staff_admin()) WITH CHECK(public.is_staff_admin());
CREATE TABLE public.branch_assignments (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE, branch_id uuid NOT NULL REFERENCES public.branches(id) ON DELETE CASCADE, created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(), UNIQUE(user_id,branch_id));
GRANT SELECT, INSERT, DELETE ON public.branch_assignments TO authenticated;
GRANT ALL ON public.branch_assignments TO service_role;
ALTER TABLE public.branch_assignments ENABLE ROW LEVEL SECURITY;
CREATE POLICY assignments_own_read ON public.branch_assignments FOR SELECT TO authenticated USING(user_id = auth.uid() AND EXISTS(SELECT 1 FROM public.profiles WHERE id = auth.uid() AND active));
CREATE POLICY assignments_admin_manage ON public.branch_assignments FOR ALL TO authenticated USING(public.is_staff_admin()) WITH CHECK(public.is_staff_admin());
CREATE POLICY branches_assigned_read ON public.branches FOR SELECT TO authenticated USING(active AND EXISTS(SELECT 1 FROM public.branch_assignments a WHERE a.branch_id = branches.id AND a.user_id = auth.uid()));
CREATE FUNCTION public.create_staff_profile() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$ BEGIN INSERT INTO public.profiles(id,display_name) VALUES(NEW.id,coalesce(NEW.raw_user_meta_data->>'display_name','')); RETURN NEW; END $$;
REVOKE ALL ON FUNCTION public.create_staff_profile() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER on_findesk_user_created AFTER INSERT ON auth.users FOR EACH ROW EXECUTE FUNCTION public.create_staff_profile();
INSERT INTO public.profiles(id,display_name) SELECT id,coalesce(raw_user_meta_data->>'display_name','') FROM auth.users ON CONFLICT(id) DO NOTHING;
CREATE TRIGGER profiles_updated BEFORE UPDATE ON public.profiles FOR EACH ROW EXECUTE FUNCTION public.touch_updated_at();
CREATE TRIGGER roles_updated BEFORE UPDATE ON public.user_roles FOR EACH ROW EXECUTE FUNCTION public.touch_updated_at();
CREATE TRIGGER branches_updated BEFORE UPDATE ON public.branches FOR EACH ROW EXECUTE FUNCTION public.touch_updated_at();
CREATE TRIGGER assignments_updated BEFORE UPDATE ON public.branch_assignments FOR EACH ROW EXECUTE FUNCTION public.touch_updated_at();
CREATE INDEX assignments_branch_idx ON public.branch_assignments(branch_id);
CREATE FUNCTION public.save_staff_access(_user_id uuid,_display_name text,_active boolean,_roles public.app_role[],_branches uuid[]) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$ BEGIN
IF NOT public.is_staff_admin() THEN RAISE EXCEPTION 'Forbidden'; END IF;
IF _user_id = auth.uid() THEN RAISE EXCEPTION 'Administrators cannot change their own access'; END IF;
IF NOT EXISTS(SELECT 1 FROM public.profiles WHERE id = _user_id) THEN RAISE EXCEPTION 'Staff profile not found'; END IF;
IF EXISTS(SELECT 1 FROM unnest(_branches) b WHERE NOT EXISTS(SELECT 1 FROM public.branches WHERE id = b AND active)) THEN RAISE EXCEPTION 'Invalid or inactive branch'; END IF;
UPDATE public.profiles SET display_name = trim(_display_name),active = _active WHERE id = _user_id;
DELETE FROM public.user_roles WHERE user_id = _user_id;
INSERT INTO public.user_roles(user_id,role) SELECT _user_id,r FROM (SELECT DISTINCT unnest(_roles) r) roles;
DELETE FROM public.branch_assignments WHERE user_id = _user_id;
INSERT INTO public.branch_assignments(user_id,branch_id) SELECT _user_id,b FROM (SELECT DISTINCT unnest(_branches) b) branches;
END $$;
REVOKE ALL ON FUNCTION public.save_staff_access(uuid,text,boolean,public.app_role[],uuid[]) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.save_staff_access(uuid,text,boolean,public.app_role[],uuid[]) TO authenticated;
-- Direct access edits cannot bypass atomic access management or self-change protection.
REVOKE INSERT, UPDATE, DELETE ON public.user_roles FROM authenticated;
REVOKE INSERT, DELETE ON public.branch_assignments FROM authenticated;
REVOKE UPDATE ON public.profiles FROM authenticated;

-- ===== 20261102080326_df6d1a96-a29e-4c07-97f7-31000a52dead.sql =====
CREATE SCHEMA IF NOT EXISTS private;
REVOKE ALL ON SCHEMA private FROM PUBLIC,anon;
GRANT USAGE ON SCHEMA private TO authenticated,service_role;
ALTER FUNCTION public.has_role(uuid,public.app_role) SET SCHEMA private;
CREATE FUNCTION public.has_role(_user_id uuid,_role public.app_role) RETURNS boolean LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$ SELECT private.has_role(_user_id,_role) $$;
REVOKE ALL ON FUNCTION public.has_role(uuid,public.app_role) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.has_role(uuid,public.app_role) TO authenticated,service_role;
ALTER FUNCTION public.is_staff_admin() SET SCHEMA private;
CREATE FUNCTION public.is_staff_admin() RETURNS boolean LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$ SELECT private.is_staff_admin() $$;
REVOKE ALL ON FUNCTION public.is_staff_admin() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.is_staff_admin() TO authenticated,service_role;
ALTER FUNCTION public.save_staff_access(uuid,text,boolean,public.app_role[],uuid[]) SET SCHEMA private;
CREATE FUNCTION public.save_staff_access(_user_id uuid,_display_name text,_active boolean,_roles public.app_role[],_branches uuid[]) RETURNS void LANGUAGE sql SECURITY INVOKER SET search_path = public AS $$ SELECT private.save_staff_access(_user_id,_display_name,_active,_roles,_branches) $$;
REVOKE ALL ON FUNCTION public.save_staff_access(uuid,text,boolean,public.app_role[],uuid[]) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.save_staff_access(uuid,text,boolean,public.app_role[],uuid[]) TO authenticated;

-- ===== 20261102120000_staff_email_and_admin_bootstrap.sql =====
-- Staff email addresses (shown in the employee directory) and a one-time,
-- self-disabling way to appoint the very first administrator.

ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS email text NOT NULL DEFAULT '';

CREATE OR REPLACE FUNCTION public.create_staff_profile()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  INSERT INTO public.profiles (id, display_name, email)
  VALUES (NEW.id, coalesce(NEW.raw_user_meta_data ->> 'display_name', ''), coalesce(NEW.email, ''))
  ON CONFLICT (id) DO NOTHING;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.create_staff_profile() FROM PUBLIC, anon, authenticated;

-- Backfill accounts created before the column existed.
UPDATE public.profiles p
SET email = lower(u.email)
FROM auth.users u
WHERE p.id = u.id
  AND p.email = '';

-- Bootstrap: the first authenticated user may claim super_admin, but only while
-- the company has no roles at all. The advisory lock serialises concurrent
-- claims so two first users cannot both win.
CREATE OR REPLACE FUNCTION private.claim_initial_admin()
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _uid uuid := auth.uid();
  _has_roles boolean;
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('findesk.claim_initial_admin'));

  SELECT EXISTS (SELECT 1 FROM public.user_roles) INTO _has_roles;
  IF _has_roles THEN
    RETURN false;
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _uid AND p.active) THEN
    RAISE EXCEPTION 'Staff profile not found or inactive';
  END IF;

  INSERT INTO public.user_roles (user_id, role)
  VALUES (_uid, 'super_admin')
  ON CONFLICT (user_id, role) DO NOTHING;

  RETURN true;
END;
$$;

REVOKE ALL ON FUNCTION private.claim_initial_admin() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.claim_initial_admin() TO authenticated;

CREATE OR REPLACE FUNCTION public.claim_initial_admin()
RETURNS boolean
LANGUAGE sql
SECURITY INVOKER
SET search_path = public
AS $$
  SELECT private.claim_initial_admin()
$$;

REVOKE ALL ON FUNCTION public.claim_initial_admin() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.claim_initial_admin() TO authenticated;

-- ===== 20261102130000_ledger_engine.sql =====
-- Phase 3: double-entry ledger.
--
-- Rules enforced here, not in the UI:
--   * Every journal entry balances (debits = credits), checked in the posting
--     function and again by a deferred constraint trigger.
--   * Posted entries and lines are immutable; corrections are reversing entries.
--   * Posting requires an active staff profile with a ledger role, and branch
--     entries require a branch assignment (or a company-wide role).
--   * Clients may read balances but cannot write ledger tables directly.
--
-- The ledger is kept in the base currency (UGX). Foreign currency holdings will
-- post their base-currency value from Phase 4 onwards.

CREATE SEQUENCE IF NOT EXISTS public.journal_entry_ref_seq START 1;
REVOKE ALL ON SEQUENCE public.journal_entry_ref_seq FROM PUBLIC, anon, authenticated;

CREATE TABLE IF NOT EXISTS public.accounts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  code text NOT NULL UNIQUE,
  name text NOT NULL,
  type text NOT NULL CHECK (type IN ('asset','liability','equity','income','expense')),
  normal_balance text NOT NULL CHECK (normal_balance IN ('debit','credit')),
  description text NOT NULL DEFAULT '',
  is_system boolean NOT NULL DEFAULT false,
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT accounts_normal_balance_matches_type CHECK (
    (type IN ('asset','expense') AND normal_balance = 'debit')
    OR (type IN ('liability','equity','income') AND normal_balance = 'credit')
  )
);

DROP TRIGGER IF EXISTS accounts_updated ON public.accounts;
CREATE TRIGGER accounts_updated BEFORE UPDATE ON public.accounts
  FOR EACH ROW EXECUTE FUNCTION public.touch_updated_at();

CREATE TABLE IF NOT EXISTS public.journal_entries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  reference text NOT NULL UNIQUE,
  entry_date date NOT NULL,
  description text NOT NULL,
  entry_type text NOT NULL DEFAULT 'manual',
  branch_id uuid REFERENCES public.branches(id),
  idempotency_key text UNIQUE,
  reverses_entry_id uuid UNIQUE REFERENCES public.journal_entries(id),
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.journal_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  entry_id uuid NOT NULL REFERENCES public.journal_entries(id),
  account_id uuid NOT NULL REFERENCES public.accounts(id),
  branch_id uuid REFERENCES public.branches(id),
  side text NOT NULL CHECK (side IN ('debit','credit')),
  amount numeric(20,2) NOT NULL CHECK (amount > 0),
  memo text NOT NULL DEFAULT ''
);

CREATE INDEX IF NOT EXISTS journal_entries_date_idx ON public.journal_entries (entry_date DESC);
CREATE INDEX IF NOT EXISTS journal_entries_branch_idx ON public.journal_entries (branch_id);
CREATE INDEX IF NOT EXISTS journal_lines_entry_idx ON public.journal_lines (entry_id);
CREATE INDEX IF NOT EXISTS journal_lines_account_idx ON public.journal_lines (account_id);

-- Access helpers -----------------------------------------------------------

CREATE OR REPLACE FUNCTION private.can_post_journal()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT private.has_role(auth.uid(),'super_admin')
      OR private.has_role(auth.uid(),'company_owner')
      OR private.has_role(auth.uid(),'accountant')
$$;

CREATE OR REPLACE FUNCTION private.can_view_all_branches()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT private.is_staff_admin()
      OR private.has_role(auth.uid(),'accountant')
      OR private.has_role(auth.uid(),'auditor')
      OR private.has_role(auth.uid(),'general_manager')
$$;

CREATE OR REPLACE FUNCTION private.can_view_branch(_branch_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT private.can_view_all_branches()
      OR (_branch_id IS NOT NULL AND EXISTS (
        SELECT 1 FROM public.branch_assignments a
        WHERE a.branch_id = _branch_id AND a.user_id = auth.uid()
      ))
$$;

REVOKE ALL ON FUNCTION private.can_post_journal() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.can_view_all_branches() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.can_view_branch(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.can_post_journal() TO authenticated;
GRANT EXECUTE ON FUNCTION private.can_view_all_branches() TO authenticated;
GRANT EXECUTE ON FUNCTION private.can_view_branch(uuid) TO authenticated;

-- Guards -------------------------------------------------------------------

CREATE OR REPLACE FUNCTION private.assert_journal_entry_balanced()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _debit numeric(20,2);
  _credit numeric(20,2);
BEGIN
  SELECT coalesce(sum(amount) FILTER (WHERE side = 'debit'), 0),
         coalesce(sum(amount) FILTER (WHERE side = 'credit'), 0)
    INTO _debit, _credit
    FROM public.journal_lines WHERE entry_id = NEW.entry_id;

  IF _debit = 0 AND _credit = 0 THEN
    RAISE EXCEPTION 'Journal entry % has no value', NEW.entry_id;
  END IF;
  IF _debit <> _credit THEN
    RAISE EXCEPTION 'Journal entry % is not balanced: debits % <> credits %', NEW.entry_id, _debit, _credit;
  END IF;
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS journal_lines_balanced ON public.journal_lines;
CREATE CONSTRAINT TRIGGER journal_lines_balanced
  AFTER INSERT ON public.journal_lines
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION private.assert_journal_entry_balanced();

CREATE OR REPLACE FUNCTION private.block_ledger_changes()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  RAISE EXCEPTION 'Posted ledger entries are immutable — post a reversing entry instead';
END;
$$;

DROP TRIGGER IF EXISTS journal_entries_immutable ON public.journal_entries;
CREATE TRIGGER journal_entries_immutable BEFORE UPDATE OR DELETE ON public.journal_entries
  FOR EACH ROW EXECUTE FUNCTION private.block_ledger_changes();
DROP TRIGGER IF EXISTS journal_lines_immutable ON public.journal_lines;
CREATE TRIGGER journal_lines_immutable BEFORE UPDATE OR DELETE ON public.journal_lines
  FOR EACH ROW EXECUTE FUNCTION private.block_ledger_changes();

REVOKE ALL ON FUNCTION private.assert_journal_entry_balanced() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.block_ledger_changes() FROM PUBLIC, anon, authenticated;

-- Posting ------------------------------------------------------------------

CREATE OR REPLACE FUNCTION private.post_journal_entry(
  _entry_date date,
  _description text,
  _entry_type text,
  _branch_id uuid,
  _lines jsonb,
  _idempotency_key text DEFAULT NULL,
  _reverses_entry_id uuid DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _uid uuid := auth.uid();
  _entry_id uuid;
  _existing uuid;
  _reference text;
  _line jsonb;
  _account public.accounts;
  _debit numeric(20,2) := 0;
  _credit numeric(20,2) := 0;
  _amount numeric(20,2);
  _line_no int := 0;
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _uid AND p.active) THEN
    RAISE EXCEPTION 'Staff profile not found or inactive';
  END IF;
  IF NOT private.can_post_journal() THEN
    RAISE EXCEPTION 'Forbidden: your roles cannot post journal entries';
  END IF;

  IF _idempotency_key IS NOT NULL THEN
    SELECT id INTO _existing FROM public.journal_entries WHERE idempotency_key = _idempotency_key;
    IF _existing IS NOT NULL THEN
      RETURN _existing;
    END IF;
  END IF;

  IF _entry_date IS NULL THEN
    RAISE EXCEPTION 'Entry date is required';
  END IF;
  IF _entry_date > current_date THEN
    RAISE EXCEPTION 'Entry date cannot be in the future';
  END IF;
  IF length(trim(coalesce(_description,''))) < 4 THEN
    RAISE EXCEPTION 'A description of at least 4 characters is required';
  END IF;
  IF _lines IS NULL OR jsonb_typeof(_lines) <> 'array' OR jsonb_array_length(_lines) < 2 THEN
    RAISE EXCEPTION 'A journal entry needs at least two lines';
  END IF;

  IF _branch_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM public.branches b WHERE b.id = _branch_id AND b.active) THEN
      RAISE EXCEPTION 'Invalid or inactive branch';
    END IF;
    IF NOT (private.is_staff_admin() OR private.has_role(_uid,'accountant')
            OR EXISTS (SELECT 1 FROM public.branch_assignments a WHERE a.branch_id = _branch_id AND a.user_id = _uid)) THEN
      RAISE EXCEPTION 'Not assigned to this branch';
    END IF;
  END IF;

  IF _reverses_entry_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM public.journal_entries e WHERE e.id = _reverses_entry_id) THEN
      RAISE EXCEPTION 'The entry being reversed does not exist';
    END IF;
    IF NOT private.can_view_branch((SELECT e.branch_id FROM public.journal_entries e WHERE e.id = _reverses_entry_id)) THEN
      RAISE EXCEPTION 'Forbidden: cannot reverse an entry from an unassigned branch';
    END IF;
  END IF;

  _reference := 'JV-' || to_char(_entry_date,'YYYY') || '-'
    || lpad(nextval('public.journal_entry_ref_seq')::text, 6, '0');

  INSERT INTO public.journal_entries
    (reference, entry_date, description, entry_type, branch_id, idempotency_key, reverses_entry_id, created_by)
  VALUES
    (_reference, _entry_date, trim(_description), coalesce(nullif(trim(_entry_type),''),'manual'),
     _branch_id, _idempotency_key, _reverses_entry_id, _uid)
  RETURNING id INTO _entry_id;

  FOR _line IN SELECT * FROM jsonb_array_elements(_lines) LOOP
    _line_no := _line_no + 1;

    IF coalesce(_line->>'side','') NOT IN ('debit','credit') THEN
      RAISE EXCEPTION 'Line % has an invalid side', _line_no;
    END IF;

    _amount := (_line->>'amount')::numeric(20,2);
    IF _amount IS NULL OR _amount <= 0 THEN
      RAISE EXCEPTION 'Line % amount must be greater than zero', _line_no;
    END IF;

    SELECT * INTO _account FROM public.accounts a
     WHERE a.active
       AND (a.code = _line->>'account_code' OR a.id::text = _line->>'account_id');
    IF _account.id IS NULL THEN
      RAISE EXCEPTION 'Line % references an unknown or inactive account', _line_no;
    END IF;

    INSERT INTO public.journal_lines (entry_id, account_id, branch_id, side, amount, memo)
    VALUES (_entry_id, _account.id, coalesce((_line->>'branch_id')::uuid, _branch_id),
            _line->>'side', _amount, coalesce(_line->>'memo',''));

    IF _line->>'side' = 'debit' THEN
      _debit := _debit + _amount;
    ELSE
      _credit := _credit + _amount;
    END IF;
  END LOOP;

  IF _debit <> _credit THEN
    RAISE EXCEPTION 'Journal entry is not balanced: debits % <> credits %', _debit, _credit;
  END IF;

  RETURN _entry_id;
EXCEPTION
  WHEN unique_violation THEN
    IF _idempotency_key IS NOT NULL THEN
      SELECT id INTO _existing FROM public.journal_entries WHERE idempotency_key = _idempotency_key;
      IF _existing IS NOT NULL THEN
        RETURN _existing;
      END IF;
    END IF;
    RAISE;
END;
$$;

-- The public wrapper is SECURITY INVOKER, so the caller needs EXECUTE on the
-- implementation. The function enforces authentication, roles and branch access
-- itself, so granting it to authenticated adds no authority.
REVOKE ALL ON FUNCTION private.post_journal_entry(date,text,text,uuid,jsonb,text,uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.post_journal_entry(date,text,text,uuid,jsonb,text,uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.post_journal_entry(
  _entry_date date,
  _description text,
  _entry_type text,
  _branch_id uuid,
  _lines jsonb,
  _idempotency_key text DEFAULT NULL,
  _reverses_entry_id uuid DEFAULT NULL
) RETURNS uuid
LANGUAGE sql SECURITY INVOKER SET search_path = public AS $$
  SELECT private.post_journal_entry(_entry_date, _description, _entry_type, _branch_id, _lines, _idempotency_key, _reverses_entry_id)
$$;

REVOKE ALL ON FUNCTION public.post_journal_entry(date,text,text,uuid,jsonb,text,uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.post_journal_entry(date,text,text,uuid,jsonb,text,uuid) TO authenticated;

-- RLS ----------------------------------------------------------------------

ALTER TABLE public.accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.journal_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.journal_lines ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS accounts_read ON public.accounts;
CREATE POLICY accounts_read ON public.accounts FOR SELECT TO authenticated USING (
  EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.active)
);
DROP POLICY IF EXISTS accounts_manage ON public.accounts;
CREATE POLICY accounts_manage ON public.accounts FOR INSERT TO authenticated WITH CHECK (
  private.can_post_journal()
);
DROP POLICY IF EXISTS accounts_update ON public.accounts;
CREATE POLICY accounts_update ON public.accounts FOR UPDATE TO authenticated
  USING (private.can_post_journal()) WITH CHECK (private.can_post_journal());

DROP POLICY IF EXISTS journal_entries_read ON public.journal_entries;
CREATE POLICY journal_entries_read ON public.journal_entries FOR SELECT TO authenticated USING (
  private.can_view_branch(branch_id)
  AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.active)
);
DROP POLICY IF EXISTS journal_lines_read ON public.journal_lines;
CREATE POLICY journal_lines_read ON public.journal_lines FOR SELECT TO authenticated USING (
  EXISTS (
    SELECT 1 FROM public.journal_entries e
    WHERE e.id = journal_lines.entry_id AND private.can_view_branch(e.branch_id)
  )
  AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.active)
);

GRANT SELECT ON public.accounts, public.journal_entries, public.journal_lines TO authenticated;
GRANT ALL ON public.accounts, public.journal_entries, public.journal_lines TO service_role;
-- Ledger writes happen only through post_journal_entry(); no direct inserts.
REVOKE INSERT, UPDATE, DELETE ON public.accounts, public.journal_entries, public.journal_lines FROM authenticated;

-- Derived balances ---------------------------------------------------------

CREATE OR REPLACE VIEW public.account_balances
WITH (security_invoker = true) AS
SELECT
  a.id AS account_id,
  a.code,
  a.name,
  a.type,
  a.normal_balance,
  a.active,
  coalesce(sum(l.amount) FILTER (WHERE l.side = 'debit'), 0)::numeric(20,2) AS total_debit,
  coalesce(sum(l.amount) FILTER (WHERE l.side = 'credit'), 0)::numeric(20,2) AS total_credit,
  (CASE WHEN a.normal_balance = 'debit'
        THEN coalesce(sum(l.amount) FILTER (WHERE l.side = 'debit'), 0)
           - coalesce(sum(l.amount) FILTER (WHERE l.side = 'credit'), 0)
        ELSE coalesce(sum(l.amount) FILTER (WHERE l.side = 'credit'), 0)
           - coalesce(sum(l.amount) FILTER (WHERE l.side = 'debit'), 0)
   END)::numeric(20,2) AS balance
FROM public.accounts a
LEFT JOIN public.journal_lines l ON l.account_id = a.id
GROUP BY a.id;

GRANT SELECT ON public.account_balances TO authenticated, service_role;
REVOKE ALL ON public.account_balances FROM anon;

-- Chart of accounts --------------------------------------------------------

INSERT INTO public.accounts (code, name, type, normal_balance, description, is_system) VALUES
  ('1000','Cash on hand — UGX','asset','debit','Physical cash held at branches',true),
  ('1010','Foreign currency holdings (at cost)','asset','debit','Foreign notes valued in UGX at acquisition cost',true),
  ('1100','Bank — operating account','asset','debit','Company bank account',true),
  ('1110','Mobile money float — MTN','asset','debit','MTN float held at branches',true),
  ('1120','Mobile money float — Airtel','asset','debit','Airtel float held at branches',true),
  ('1200','Teller advances and imprest','asset','debit','Cash issued to tellers and staff',true),
  ('1300','Customer receivables','asset','debit','Amounts owed to the company by customers',true),
  ('2000','Customer payables','liability','credit','Amounts owed to customers',true),
  ('2100','Accrued expenses','liability','credit','Expenses incurred but not yet paid',true),
  ('2200','Tax payable','liability','credit','Taxes collected or owed',true),
  ('3000',$$Owner's capital$$,'equity','credit','Capital contributed by the owner',true),
  ('3100','Retained earnings','equity','credit','Accumulated results of the business',true),
  ('3200','Opening balance equity','equity','credit','Used when opening balances are entered',true),
  ('4000','Forex trading income','income','credit','Margin earned on currency trades',true),
  ('4100','Mobile money commission','income','credit','Agent commission from MTN and Airtel',true),
  ('4200','Service charges','income','credit','Fees charged to customers',true),
  ('4900','Other income','income','credit','Income that does not fit another category',true),
  ('5000','Salaries and wages','expense','debit','Staff salaries and wages',true),
  ('5100','Rent','expense','debit','Premises rent',true),
  ('5200','Utilities','expense','debit','Electricity, water, internet',true),
  ('5300','Transport and fuel','expense','debit','Transport, fuel and courier costs',true),
  ('5400','Licences and regulatory fees','expense','debit','Licences, permits and regulatory fees',true),
  ('5500','Bank charges','expense','debit','Bank and mobile money charges',true),
  ('5600','Cash shortages','expense','debit','Reconciled cash shortages',true),
  ('5900','Miscellaneous expenses','expense','debit','Small or one-off expenses',true)
ON CONFLICT (code) DO NOTHING;

-- ===== 20261102150000_customers.sql =====
-- Customers: real customer records with restricted personal data access.
--
-- Rules enforced here, not in the UI:
--   * Personal data (phone, email, identification) is readable only by roles
--     with customer duties. Auditors and staff without customer duties cannot
--     see it, even though the frontend also hides the screen from them.
--   * Records are never deleted: deactivate instead, so any transaction that
--     referenced a customer stays intact.
--   * The role checks mirror the frontend permission matrix; the frontend
--     check alone is cosmetic.

CREATE SEQUENCE IF NOT EXISTS public.customer_code_seq START 1;
REVOKE ALL ON SEQUENCE public.customer_code_seq FROM PUBLIC, anon;

CREATE TABLE IF NOT EXISTS public.customers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  code text NOT NULL UNIQUE DEFAULT ('CUST-' || lpad(nextval('public.customer_code_seq')::text, 5, '0')),
  name text NOT NULL,
  phone text NOT NULL DEFAULT '',
  email text NOT NULL DEFAULT '',
  id_type text NOT NULL DEFAULT ''
    CHECK (id_type IN ('', 'national_id', 'passport', 'driving_permit', 'voter_card')),
  id_number text NOT NULL DEFAULT '',
  notes text NOT NULL DEFAULT '',
  branch_id uuid REFERENCES public.branches(id),
  active boolean NOT NULL DEFAULT true,
  created_by uuid DEFAULT auth.uid() REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT customers_name_valid CHECK (length(trim(name)) BETWEEN 2 AND 80),
  CONSTRAINT customers_phone_valid CHECK (phone ~ '^[0-9+() -]*$'),
  CONSTRAINT customers_lengths_valid CHECK (
    length(email) <= 120
    AND length(id_number) <= 40
    AND length(notes) <= 300
  )
);

DROP TRIGGER IF EXISTS customers_updated ON public.customers;
CREATE TRIGGER customers_updated BEFORE UPDATE ON public.customers
  FOR EACH ROW EXECUTE FUNCTION public.touch_updated_at();

CREATE INDEX IF NOT EXISTS customers_name_idx ON public.customers (lower(name));
CREATE INDEX IF NOT EXISTS customers_branch_idx ON public.customers (branch_id);

-- Access helpers -----------------------------------------------------------

CREATE OR REPLACE FUNCTION private.can_view_customers()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT private.is_staff_admin()
      OR private.has_role(auth.uid(),'general_manager')
      OR private.has_role(auth.uid(),'branch_manager')
      OR private.has_role(auth.uid(),'supervisor')
      OR private.has_role(auth.uid(),'forex_teller')
      OR private.has_role(auth.uid(),'mobile_money_teller')
      OR private.has_role(auth.uid(),'accountant')
$$;

-- Accountants may read customer records for reporting but not create them.
CREATE OR REPLACE FUNCTION private.can_manage_customers()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT private.is_staff_admin()
      OR private.has_role(auth.uid(),'general_manager')
      OR private.has_role(auth.uid(),'branch_manager')
      OR private.has_role(auth.uid(),'supervisor')
      OR private.has_role(auth.uid(),'forex_teller')
      OR private.has_role(auth.uid(),'mobile_money_teller')
$$;

REVOKE ALL ON FUNCTION private.can_view_customers() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.can_manage_customers() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.can_view_customers() TO authenticated;
GRANT EXECUTE ON FUNCTION private.can_manage_customers() TO authenticated;

-- RLS ----------------------------------------------------------------------

ALTER TABLE public.customers ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS customers_read ON public.customers;
CREATE POLICY customers_read ON public.customers FOR SELECT TO authenticated USING (
  private.can_view_customers()
  AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.active)
);

DROP POLICY IF EXISTS customers_insert ON public.customers;
CREATE POLICY customers_insert ON public.customers FOR INSERT TO authenticated WITH CHECK (
  private.can_manage_customers()
  AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.active)
);

DROP POLICY IF EXISTS customers_update ON public.customers;
CREATE POLICY customers_update ON public.customers FOR UPDATE TO authenticated
  USING (private.can_manage_customers()) WITH CHECK (private.can_manage_customers());

-- No DELETE policy on purpose: customers are deactivated, never removed.

GRANT SELECT, INSERT, UPDATE ON public.customers TO authenticated;
-- The code column's default runs nextval() as the inserting user.
GRANT USAGE ON SEQUENCE public.customer_code_seq TO authenticated, service_role;
GRANT ALL ON public.customers TO service_role;
REVOKE DELETE ON public.customers FROM authenticated, anon;

-- ===== 20261102155000_posting_core.sql =====
-- Split journal posting mechanics from authorization.
--
-- private.post_journal_entry() refuses anyone without a general ledger-posting
-- role (super admin, owner, accountant). Operational recording functions —
-- mobile money and forex — must post entries for tellers whose roles cannot
-- post arbitrary ledger entries. So:
--
--   * private.post_journal_entry_core() holds the mechanics (validation,
--     reference generation, idempotency, line inserts, balance checks) and
--     assumes the caller has already authorized the transaction.
--   * private.post_journal_entry() keeps its public contract: same signature,
--     same checks, now delegating to core. The wrapper is what the ledger
--     screen's RPC reaches, so tellers still cannot post arbitrary entries.
--   * Operational RPCs check their own permission (can_transact_momo /
--     can_transact_forex, branch scope) and then call core directly.

CREATE OR REPLACE FUNCTION private.post_journal_entry_core(
  _entry_date date,
  _description text,
  _entry_type text,
  _branch_id uuid,
  _lines jsonb,
  _idempotency_key text DEFAULT NULL,
  _reverses_entry_id uuid DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _uid uuid := auth.uid();
  _entry_id uuid;
  _existing uuid;
  _reference text;
  _line jsonb;
  _account public.accounts;
  _debit numeric(20,2) := 0;
  _credit numeric(20,2) := 0;
  _amount numeric(20,2);
  _line_no int := 0;
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _uid AND p.active) THEN
    RAISE EXCEPTION 'Staff profile not found or inactive';
  END IF;

  IF _idempotency_key IS NOT NULL THEN
    SELECT id INTO _existing FROM public.journal_entries WHERE idempotency_key = _idempotency_key;
    IF _existing IS NOT NULL THEN
      RETURN _existing;
    END IF;
  END IF;

  IF _entry_date IS NULL THEN
    RAISE EXCEPTION 'Entry date is required';
  END IF;
  IF _entry_date > current_date THEN
    RAISE EXCEPTION 'Entry date cannot be in the future';
  END IF;
  IF length(trim(coalesce(_description,''))) < 4 THEN
    RAISE EXCEPTION 'A description of at least 4 characters is required';
  END IF;
  IF _lines IS NULL OR jsonb_typeof(_lines) <> 'array' OR jsonb_array_length(_lines) < 2 THEN
    RAISE EXCEPTION 'A journal entry needs at least two lines';
  END IF;

  IF _branch_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM public.branches b WHERE b.id = _branch_id AND b.active) THEN
      RAISE EXCEPTION 'Invalid or inactive branch';
    END IF;
    IF NOT (private.can_view_all_branches()
            OR EXISTS (SELECT 1 FROM public.branch_assignments a WHERE a.branch_id = _branch_id AND a.user_id = _uid)) THEN
      RAISE EXCEPTION 'Not assigned to this branch';
    END IF;
  END IF;

  IF _reverses_entry_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM public.journal_entries e WHERE e.id = _reverses_entry_id) THEN
      RAISE EXCEPTION 'The entry being reversed does not exist';
    END IF;
    IF NOT private.can_view_branch((SELECT e.branch_id FROM public.journal_entries e WHERE e.id = _reverses_entry_id)) THEN
      RAISE EXCEPTION 'Forbidden: cannot reverse an entry from an unassigned branch';
    END IF;
  END IF;

  _reference := 'JV-' || to_char(_entry_date,'YYYY') || '-'
    || lpad(nextval('public.journal_entry_ref_seq')::text, 6, '0');

  INSERT INTO public.journal_entries
    (reference, entry_date, description, entry_type, branch_id, idempotency_key, reverses_entry_id, created_by)
  VALUES
    (_reference, _entry_date, trim(_description), coalesce(nullif(trim(_entry_type),''),'manual'),
     _branch_id, _idempotency_key, _reverses_entry_id, _uid)
  RETURNING id INTO _entry_id;

  FOR _line IN SELECT * FROM jsonb_array_elements(_lines) LOOP
    _line_no := _line_no + 1;

    IF coalesce(_line->>'side','') NOT IN ('debit','credit') THEN
      RAISE EXCEPTION 'Line % has an invalid side', _line_no;
    END IF;

    _amount := (_line->>'amount')::numeric(20,2);
    IF _amount IS NULL OR _amount <= 0 THEN
      RAISE EXCEPTION 'Line % amount must be greater than zero', _line_no;
    END IF;

    SELECT * INTO _account FROM public.accounts a
     WHERE a.active
       AND (a.code = _line->>'account_code' OR a.id::text = _line->>'account_id');
    IF _account.id IS NULL THEN
      RAISE EXCEPTION 'Line % references an unknown or inactive account', _line_no;
    END IF;

    INSERT INTO public.journal_lines (entry_id, account_id, branch_id, side, amount, memo)
    VALUES (_entry_id, _account.id, coalesce((_line->>'branch_id')::uuid, _branch_id),
            _line->>'side', _amount, coalesce(_line->>'memo',''));

    IF _line->>'side' = 'debit' THEN
      _debit := _debit + _amount;
    ELSE
      _credit := _credit + _amount;
    END IF;
  END LOOP;

  IF _debit <> _credit THEN
    RAISE EXCEPTION 'Journal entry is not balanced: debits % <> credits %', _debit, _credit;
  END IF;

  RETURN _entry_id;
EXCEPTION
  WHEN unique_violation THEN
    IF _idempotency_key IS NOT NULL THEN
      SELECT id INTO _existing FROM public.journal_entries WHERE idempotency_key = _idempotency_key;
      IF _existing IS NOT NULL THEN
        RETURN _existing;
      END IF;
    END IF;
    RAISE;
END;
$$;

-- The mechanics are internal: only definer functions call core directly.
REVOKE ALL ON FUNCTION private.post_journal_entry_core(date,text,text,uuid,jsonb,text,uuid) FROM PUBLIC, anon, authenticated, service_role;

-- The existing posting function keeps its contract and authorization, and now
-- delegates the mechanics to core.
CREATE OR REPLACE FUNCTION private.post_journal_entry(
  _entry_date date,
  _description text,
  _entry_type text,
  _branch_id uuid,
  _lines jsonb,
  _idempotency_key text DEFAULT NULL,
  _reverses_entry_id uuid DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _uid uuid := auth.uid();
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _uid AND p.active) THEN
    RAISE EXCEPTION 'Staff profile not found or inactive';
  END IF;
  IF NOT private.can_post_journal() THEN
    RAISE EXCEPTION 'Forbidden: your roles cannot post journal entries';
  END IF;

  RETURN private.post_journal_entry_core(
    _entry_date, _description, _entry_type, _branch_id, _lines,
    _idempotency_key, _reverses_entry_id);
END;
$$;

REVOKE ALL ON FUNCTION private.post_journal_entry(date,text,text,uuid,jsonb,text,uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.post_journal_entry(date,text,text,uuid,jsonb,text,uuid) TO authenticated;

-- ===== 20261102160000_mobile_money.sql =====
-- Mobile money: manual recording of MTN and Airtel agency transactions.
--
-- Rules enforced here, not in the UI:
--   * network_ref is typed in by staff. It is never network-verified and must
--     never be presented as if the network confirmed it.
--   * Recording posts a balanced journal entry atomically: cash and float
--     accounts move together, and commission lands in income (4100).
--   * Deposit: the customer hands over cash (amount + commission) and the
--     agent's float pays out the e-money. Withdrawal: the agent's float
--     receives the e-money and the customer is paid out (amount - commission).
--   * Rows are immutable; corrections are made by reversing the journal entry.
--   * Clients can only read; every write goes through the RPC.

CREATE TABLE IF NOT EXISTS public.momo_transactions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  network text NOT NULL CHECK (network IN ('mtn','airtel')),
  type text NOT NULL CHECK (type IN ('deposit','withdrawal')),
  amount numeric(20,2) NOT NULL CHECK (amount > 0),
  commission numeric(20,2) NOT NULL DEFAULT 0 CHECK (commission >= 0),
  branch_id uuid NOT NULL REFERENCES public.branches(id),
  customer_id uuid REFERENCES public.customers(id) ON DELETE SET NULL,
  customer_ref text NOT NULL DEFAULT '',
  network_ref text NOT NULL DEFAULT '',
  notes text NOT NULL DEFAULT '',
  entry_date date NOT NULL DEFAULT current_date CHECK (entry_date <= current_date),
  journal_entry_id uuid REFERENCES public.journal_entries(id),
  idempotency_key text UNIQUE,
  created_by uuid DEFAULT auth.uid() REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT momo_withdrawal_commission_below_amount
    CHECK (type <> 'withdrawal' OR commission < amount),
  CONSTRAINT momo_text_lengths_valid CHECK (
    length(customer_ref) <= 80
    AND length(network_ref) <= 40
    AND length(notes) <= 300
  )
);

CREATE INDEX IF NOT EXISTS momo_transactions_branch_idx ON public.momo_transactions (branch_id);
CREATE INDEX IF NOT EXISTS momo_transactions_date_idx ON public.momo_transactions (entry_date DESC, created_at DESC);

-- Access helper ------------------------------------------------------------

CREATE OR REPLACE FUNCTION private.can_transact_momo()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT private.has_role(auth.uid(),'super_admin')
      OR private.has_role(auth.uid(),'company_owner')
      OR private.has_role(auth.uid(),'general_manager')
      OR private.has_role(auth.uid(),'branch_manager')
      OR private.has_role(auth.uid(),'supervisor')
      OR private.has_role(auth.uid(),'mobile_money_teller')
$$;

REVOKE ALL ON FUNCTION private.can_transact_momo() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.can_transact_momo() TO authenticated;

-- Recording ----------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.record_momo_transaction(
  _network text,
  _type text,
  _amount numeric(20,2),
  _commission numeric(20,2),
  _branch_id uuid,
  _customer_id uuid DEFAULT NULL,
  _customer_ref text DEFAULT '',
  _network_ref text DEFAULT '',
  _notes text DEFAULT '',
  _entry_date date DEFAULT NULL,
  _idempotency_key text DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _uid uuid := auth.uid();
  _date date := coalesce(_entry_date, current_date);
  _existing uuid;
  _entry_id uuid;
  _momo_id uuid;
  _float_code text;
  _description text;
  _payout numeric(20,2);
  _lines jsonb;
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _uid AND p.active) THEN
    RAISE EXCEPTION 'Staff profile not found or inactive';
  END IF;
  IF NOT private.can_transact_momo() THEN
    RAISE EXCEPTION 'Forbidden: your roles cannot record mobile money transactions';
  END IF;

  IF _idempotency_key IS NOT NULL THEN
    SELECT id INTO _existing FROM public.momo_transactions WHERE idempotency_key = _idempotency_key;
    IF _existing IS NOT NULL THEN
      RETURN _existing;
    END IF;
  END IF;

  IF _network IS NULL OR _network NOT IN ('mtn','airtel') THEN
    RAISE EXCEPTION 'Unknown mobile money network';
  END IF;
  IF _type IS NULL OR _type NOT IN ('deposit','withdrawal') THEN
    RAISE EXCEPTION 'Unknown transaction type';
  END IF;
  IF _amount IS NULL OR _amount <= 0 THEN
    RAISE EXCEPTION 'Amount must be greater than zero';
  END IF;
  IF _commission IS NULL OR _commission < 0 THEN
    RAISE EXCEPTION 'Commission cannot be negative';
  END IF;
  IF _type = 'withdrawal' AND _commission >= _amount THEN
    RAISE EXCEPTION 'Commission must be less than the withdrawal amount';
  END IF;
  IF _date > current_date THEN
    RAISE EXCEPTION 'Entry date cannot be in the future';
  END IF;
  IF length(coalesce(_customer_ref,'')) > 80
     OR length(coalesce(_network_ref,'')) > 40
     OR length(coalesce(_notes,'')) > 300 THEN
    RAISE EXCEPTION 'One of the text fields is too long';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.branches b WHERE b.id = _branch_id AND b.active) THEN
    RAISE EXCEPTION 'Invalid or inactive branch';
  END IF;
  IF NOT (private.is_staff_admin() OR private.has_role(_uid,'general_manager')
          OR EXISTS (SELECT 1 FROM public.branch_assignments a WHERE a.branch_id = _branch_id AND a.user_id = _uid)) THEN
    RAISE EXCEPTION 'Not assigned to this branch';
  END IF;

  IF _customer_id IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public.customers c WHERE c.id = _customer_id) THEN
    RAISE EXCEPTION 'Unknown customer';
  END IF;

  _float_code := CASE _network WHEN 'mtn' THEN '1110' ELSE '1120' END;
  _description := format('MoMo %s %s of %s%s',
    _type, upper(_network), to_char(_amount, 'FM999,999,999,990.00'),
    CASE WHEN coalesce(_network_ref,'') = '' THEN '' ELSE ' ref ' || trim(_network_ref) END);

  IF _type = 'deposit' THEN
    -- Customer hands over cash (amount + commission); float pays the e-money.
    _lines := jsonb_build_array(
      jsonb_build_object('account_code','1000','side','debit',
        'amount', to_char(_amount + _commission, 'FM999999999999990.00'), 'memo','Cash received'),
      jsonb_build_object('account_code',_float_code,'side','credit',
        'amount', to_char(_amount, 'FM999999999999990.00'), 'memo','MoMo float paid out')
    );
    IF _commission > 0 THEN
      _lines := _lines || jsonb_build_array(
        jsonb_build_object('account_code','4100','side','credit',
          'amount', to_char(_commission, 'FM999999999999990.00'), 'memo','MoMo commission'));
    END IF;
  ELSE
    -- Customer sends e-money; agent pays out cash minus commission.
    _payout := _amount - _commission;
    _lines := jsonb_build_array(
      jsonb_build_object('account_code',_float_code,'side','debit',
        'amount', to_char(_amount, 'FM999999999999990.00'), 'memo','MoMo float received'),
      jsonb_build_object('account_code','1000','side','credit',
        'amount', to_char(_payout, 'FM999999999999990.00'), 'memo','Cash paid out')
    );
    IF _commission > 0 THEN
      _lines := _lines || jsonb_build_array(
        jsonb_build_object('account_code','4100','side','credit',
          'amount', to_char(_commission, 'FM999999999999990.00'), 'memo','MoMo commission'));
    END IF;
  END IF;

  -- Posting core, not the public wrapper: the permission check for this
  -- transaction already happened above (can_transact_momo + branch scope).
  _entry_id := private.post_journal_entry_core(
    _date, _description, 'momo_' || _type, _branch_id, _lines, _idempotency_key, NULL);

  INSERT INTO public.momo_transactions
    (network, type, amount, commission, branch_id, customer_id, customer_ref,
     network_ref, notes, entry_date, journal_entry_id, idempotency_key, created_by)
  VALUES
    (_network, _type, _amount, _commission, _branch_id, _customer_id, trim(coalesce(_customer_ref,'')),
     trim(coalesce(_network_ref,'')), trim(coalesce(_notes,'')), _date, _entry_id,
     _idempotency_key, _uid)
  RETURNING id INTO _momo_id;

  RETURN _momo_id;
EXCEPTION
  WHEN unique_violation THEN
    IF _idempotency_key IS NOT NULL THEN
      SELECT id INTO _existing FROM public.momo_transactions WHERE idempotency_key = _idempotency_key;
      IF _existing IS NOT NULL THEN
        RETURN _existing;
      END IF;
    END IF;
    RAISE;
END;
$$;

REVOKE ALL ON FUNCTION public.record_momo_transaction(text,text,numeric,numeric,uuid,uuid,text,text,text,date,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_momo_transaction(text,text,numeric,numeric,uuid,uuid,text,text,text,date,text) TO authenticated;

-- RLS ----------------------------------------------------------------------

ALTER TABLE public.momo_transactions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS momo_read ON public.momo_transactions;
CREATE POLICY momo_read ON public.momo_transactions FOR SELECT TO authenticated USING (
  (private.can_view_all_branches()
   OR EXISTS (
     SELECT 1 FROM public.branch_assignments a
     WHERE a.branch_id = momo_transactions.branch_id AND a.user_id = auth.uid()
   ))
  AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.active)
);

-- No INSERT/UPDATE/DELETE policies: every write goes through
-- record_momo_transaction(), which posts the journal entry in the same
-- transaction. Recorded rows are immutable.

GRANT SELECT ON public.momo_transactions TO authenticated;
GRANT ALL ON public.momo_transactions TO service_role;
REVOKE INSERT, UPDATE, DELETE ON public.momo_transactions FROM authenticated, anon;

DROP TRIGGER IF EXISTS momo_transactions_immutable ON public.momo_transactions;
CREATE TRIGGER momo_transactions_immutable BEFORE UPDATE OR DELETE ON public.momo_transactions
  FOR EACH ROW EXECUTE FUNCTION private.block_ledger_changes();

-- ===== 20261102170000_forex.sql =====
-- Forex bureau: exchange rates and currency trades.
--
-- Rules enforced here, not in the UI:
--   * Rates are append-only history. Managers add a new rate; the latest rate
--     on or before the trade date is the one that applies. A trade posted with
--     a stale rate is rejected.
--   * Every trade posts a balanced journal entry atomically: foreign currency
--     inventory (1010) moves against cash/bank, and the margin lands in
--     income (4000). The UGX amounts are computed here from NUMERIC columns —
--     never from client arithmetic.
--   * Rows are immutable; corrections are reversing entries.
--   * Clients can only read; every write goes through the RPC (or, for rates,
--     an INSERT allowed only for rate managers).

CREATE TABLE IF NOT EXISTS public.fx_rates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$' AND currency <> 'UGX'),
  buy_rate numeric(18,6) NOT NULL CHECK (buy_rate > 0 AND buy_rate < 1000000),
  sell_rate numeric(18,6) NOT NULL CHECK (sell_rate > 0 AND sell_rate < 1000000),
  effective_from date NOT NULL DEFAULT current_date,
  created_by uuid DEFAULT auth.uid() REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS fx_rates_latest_idx
  ON public.fx_rates (currency, effective_from DESC, created_at DESC);

CREATE TABLE IF NOT EXISTS public.fx_transactions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  type text NOT NULL CHECK (type IN ('buy','sell')),
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$' AND currency <> 'UGX'),
  foreign_amount numeric(20,2) NOT NULL CHECK (foreign_amount > 0),
  rate numeric(18,6) NOT NULL CHECK (rate > 0),
  cost_rate numeric(18,6) NOT NULL CHECK (cost_rate > 0),
  ugx_amount numeric(20,2) NOT NULL CHECK (ugx_amount > 0),
  cost_amount numeric(20,2) NOT NULL CHECK (cost_amount > 0),
  margin numeric(20,2) NOT NULL,
  settlement text NOT NULL DEFAULT 'cash' CHECK (settlement IN ('cash','bank')),
  branch_id uuid NOT NULL REFERENCES public.branches(id),
  customer_ref text NOT NULL DEFAULT '',
  receipt_no text NOT NULL DEFAULT '',
  notes text NOT NULL DEFAULT '',
  entry_date date NOT NULL DEFAULT current_date CHECK (entry_date <= current_date),
  journal_entry_id uuid REFERENCES public.journal_entries(id),
  idempotency_key text UNIQUE,
  created_by uuid DEFAULT auth.uid() REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT fx_text_lengths_valid CHECK (
    length(customer_ref) <= 80
    AND length(receipt_no) <= 40
    AND length(notes) <= 300
  ),
  -- The stored amounts must match the amounts implied by the rates, even for
  -- a raw write that somehow bypassed the RPC.
  CONSTRAINT fx_amounts_consistent CHECK (
    ugx_amount = round(foreign_amount * rate, 0)
    AND cost_amount = round(foreign_amount * cost_rate, 0)
    AND margin = ugx_amount - cost_amount
  )
);

CREATE INDEX IF NOT EXISTS fx_transactions_branch_idx ON public.fx_transactions (branch_id);
CREATE INDEX IF NOT EXISTS fx_transactions_date_idx ON public.fx_transactions (entry_date DESC, created_at DESC);

-- Access helpers -----------------------------------------------------------

CREATE OR REPLACE FUNCTION private.can_transact_forex()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT private.has_role(auth.uid(),'super_admin')
      OR private.has_role(auth.uid(),'company_owner')
      OR private.has_role(auth.uid(),'general_manager')
      OR private.has_role(auth.uid(),'branch_manager')
      OR private.has_role(auth.uid(),'supervisor')
      OR private.has_role(auth.uid(),'forex_teller')
$$;

CREATE OR REPLACE FUNCTION private.can_manage_fx_rates()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT private.is_staff_admin()
      OR private.has_role(auth.uid(),'general_manager')
      OR private.has_role(auth.uid(),'branch_manager')
$$;

REVOKE ALL ON FUNCTION private.can_transact_forex() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.can_manage_fx_rates() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.can_transact_forex() TO authenticated;
GRANT EXECUTE ON FUNCTION private.can_manage_fx_rates() TO authenticated;

-- Trading ------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.record_fx_transaction(
  _type text,
  _currency text,
  _foreign_amount numeric(20,2),
  _rate numeric(18,6),
  _cost_rate numeric(18,6),
  _settlement text,
  _branch_id uuid,
  _customer_ref text DEFAULT '',
  _receipt_no text DEFAULT '',
  _notes text DEFAULT '',
  _entry_date date DEFAULT NULL,
  _idempotency_key text DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _uid uuid := auth.uid();
  _date date := coalesce(_entry_date, current_date);
  _existing uuid;
  _entry_id uuid;
  _fx_id uuid;
  _latest_buy numeric(18,6);
  _latest_sell numeric(18,6);
  _expected numeric(18,6);
  _ugx numeric(20,2);
  _cost numeric(20,2);
  _margin numeric(20,2);
  _settlement_code text;
  _description text;
  _lines jsonb;
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _uid AND p.active) THEN
    RAISE EXCEPTION 'Staff profile not found or inactive';
  END IF;
  IF NOT private.can_transact_forex() THEN
    RAISE EXCEPTION 'Forbidden: your roles cannot record forex transactions';
  END IF;

  IF _idempotency_key IS NOT NULL THEN
    SELECT id INTO _existing FROM public.fx_transactions WHERE idempotency_key = _idempotency_key;
    IF _existing IS NOT NULL THEN
      RETURN _existing;
    END IF;
  END IF;

  IF _type IS NULL OR _type NOT IN ('buy','sell') THEN
    RAISE EXCEPTION 'Unknown forex transaction type';
  END IF;
  IF _currency IS NULL OR _currency !~ '^[A-Z]{3}$' OR _currency = 'UGX' THEN
    RAISE EXCEPTION 'Unknown currency';
  END IF;
  IF _foreign_amount IS NULL OR _foreign_amount <= 0 THEN
    RAISE EXCEPTION 'Foreign amount must be greater than zero';
  END IF;
  IF _rate IS NULL OR _rate <= 0 OR _cost_rate IS NULL OR _cost_rate <= 0 THEN
    RAISE EXCEPTION 'Rates must be greater than zero';
  END IF;
  IF _settlement IS NULL OR _settlement NOT IN ('cash','bank') THEN
    RAISE EXCEPTION 'Settlement must be cash or bank';
  END IF;
  IF _date > current_date THEN
    RAISE EXCEPTION 'Entry date cannot be in the future';
  END IF;
  IF length(coalesce(_customer_ref,'')) > 80
     OR length(coalesce(_receipt_no,'')) > 40
     OR length(coalesce(_notes,'')) > 300 THEN
    RAISE EXCEPTION 'One of the text fields is too long';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.branches b WHERE b.id = _branch_id AND b.active) THEN
    RAISE EXCEPTION 'Invalid or inactive branch';
  END IF;
  IF NOT (private.is_staff_admin() OR private.has_role(_uid,'general_manager')
          OR EXISTS (SELECT 1 FROM public.branch_assignments a WHERE a.branch_id = _branch_id AND a.user_id = _uid)) THEN
    RAISE EXCEPTION 'Not assigned to this branch';
  END IF;

  -- The trade must use the latest published rate for its date.
  SELECT buy_rate, sell_rate INTO _latest_buy, _latest_sell
    FROM public.fx_rates
   WHERE currency = _currency AND effective_from <= _date
   ORDER BY effective_from DESC, created_at DESC
   LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'No exchange rate is set for %', _currency;
  END IF;

  _expected := CASE _type WHEN 'buy' THEN _latest_buy ELSE _latest_sell END;
  IF _rate <> _expected THEN
    RAISE EXCEPTION 'The % rate for % is %, not %. Refresh the rates and try again',
      _type, _currency, _expected, _rate;
  END IF;
  IF _cost_rate <> _latest_buy THEN
    RAISE EXCEPTION 'The cost rate for % is %, not %. Refresh the rates and try again',
      _currency, _latest_buy, _cost_rate;
  END IF;

  -- Authoritative money math: NUMERIC only, rounded to whole shillings.
  _ugx := round(_foreign_amount * _rate, 0);
  _cost := round(_foreign_amount * _cost_rate, 0);
  _margin := _ugx - _cost;
  IF _ugx <= 0 OR _cost <= 0 THEN
    RAISE EXCEPTION 'The trade value rounds to zero; increase the amount';
  END IF;

  _settlement_code := CASE _settlement WHEN 'bank' THEN '1100' ELSE '1000' END;
  _description := format('Forex %s %s %s at %s UGX',
    _type, to_char(_foreign_amount, 'FM999,999,999,990.00'), _currency, _rate);

  IF _type = 'buy' THEN
    -- We buy foreign currency and pay out UGX: inventory up, cash/bank down.
    _lines := jsonb_build_array(
      jsonb_build_object('account_code','1010','side','debit',
        'amount', to_char(_cost, 'FM999999999999990.00'), 'memo','Foreign currency bought'),
      jsonb_build_object('account_code',_settlement_code,'side','credit',
        'amount', to_char(_ugx, 'FM999999999999990.00'), 'memo','UGX paid out')
    );
  ELSE
    -- We sell foreign currency and receive UGX: cash/bank up, inventory down
    -- at cost, margin to income (a negative margin debits income).
    _lines := jsonb_build_array(
      jsonb_build_object('account_code',_settlement_code,'side','debit',
        'amount', to_char(_ugx, 'FM999999999999990.00'), 'memo','UGX received'),
      jsonb_build_object('account_code','1010','side','credit',
        'amount', to_char(_cost, 'FM999999999999990.00'), 'memo','Foreign currency sold at cost')
    );
    IF _margin > 0 THEN
      _lines := _lines || jsonb_build_array(
        jsonb_build_object('account_code','4000','side','credit',
          'amount', to_char(_margin, 'FM999999999999990.00'), 'memo','Forex margin'));
    ELSIF _margin < 0 THEN
      _lines := _lines || jsonb_build_array(
        jsonb_build_object('account_code','4000','side','debit',
          'amount', to_char(-_margin, 'FM999999999999990.00'), 'memo','Forex margin (loss)'));
    END IF;
  END IF;

  -- Posting core, not the public wrapper: the permission check for this
  -- transaction already happened above (can_transact_forex + branch scope).
  _entry_id := private.post_journal_entry_core(
    _date, _description, 'forex_' || _type, _branch_id, _lines, _idempotency_key, NULL);

  INSERT INTO public.fx_transactions
    (type, currency, foreign_amount, rate, cost_rate, ugx_amount, cost_amount, margin,
     settlement, branch_id, customer_ref, receipt_no, notes, entry_date,
     journal_entry_id, idempotency_key, created_by)
  VALUES
    (_type, _currency, _foreign_amount, _rate, _cost_rate, _ugx, _cost, _margin,
     _settlement, _branch_id, trim(coalesce(_customer_ref,'')), trim(coalesce(_receipt_no,'')),
     trim(coalesce(_notes,'')), _date, _entry_id, _idempotency_key, _uid)
  RETURNING id INTO _fx_id;

  RETURN _fx_id;
EXCEPTION
  WHEN unique_violation THEN
    IF _idempotency_key IS NOT NULL THEN
      SELECT id INTO _existing FROM public.fx_transactions WHERE idempotency_key = _idempotency_key;
      IF _existing IS NOT NULL THEN
        RETURN _existing;
      END IF;
    END IF;
    RAISE;
END;
$$;

REVOKE ALL ON FUNCTION public.record_fx_transaction(text,text,numeric,numeric,numeric,text,uuid,text,text,text,date,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_fx_transaction(text,text,numeric,numeric,numeric,text,uuid,text,text,text,date,text) TO authenticated;

-- RLS ----------------------------------------------------------------------

ALTER TABLE public.fx_rates ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.fx_transactions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS fx_rates_read ON public.fx_rates;
CREATE POLICY fx_rates_read ON public.fx_rates FOR SELECT TO authenticated USING (
  EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.active)
);

DROP POLICY IF EXISTS fx_rates_insert ON public.fx_rates;
CREATE POLICY fx_rates_insert ON public.fx_rates FOR INSERT TO authenticated WITH CHECK (
  private.can_manage_fx_rates()
  AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.active)
);

-- No UPDATE/DELETE policies: rates are append-only history.

DROP POLICY IF EXISTS fx_transactions_read ON public.fx_transactions;
CREATE POLICY fx_transactions_read ON public.fx_transactions FOR SELECT TO authenticated USING (
  (private.can_view_all_branches()
   OR EXISTS (
     SELECT 1 FROM public.branch_assignments a
     WHERE a.branch_id = fx_transactions.branch_id AND a.user_id = auth.uid()
   ))
  AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.active)
);

-- No INSERT/UPDATE/DELETE policies: every trade goes through
-- record_fx_transaction(), which posts the journal entry atomically.

GRANT SELECT ON public.fx_rates, public.fx_transactions TO authenticated;
GRANT INSERT ON public.fx_rates TO authenticated;
GRANT ALL ON public.fx_rates, public.fx_transactions TO service_role;
REVOKE UPDATE, DELETE ON public.fx_rates FROM authenticated, anon;
REVOKE INSERT, UPDATE, DELETE ON public.fx_transactions FROM authenticated, anon;

DROP TRIGGER IF EXISTS fx_transactions_immutable ON public.fx_transactions;
CREATE TRIGGER fx_transactions_immutable BEFORE UPDATE OR DELETE ON public.fx_transactions
  FOR EACH ROW EXECUTE FUNCTION private.block_ledger_changes();

-- ===== 20261102190000_settings_and_expenses.sql =====
-- Phase 8: company settings and expense recording.
--
-- Rules enforced here, not in the UI:
--   * Settings are a single row. Any active staff member may read them; only
--     super admins and the company owner may change them.
--   * An expense posts a balanced journal entry atomically: the category's
--     expense account is debited, cash or bank is credited. Amounts are NUMERIC
--     and validated here, never trusted from the client.
--   * Expense rows are immutable after posting; corrections are reversing
--     entries, exactly like every other ledger posting.

CREATE TABLE IF NOT EXISTS public.company_settings (
  id boolean PRIMARY KEY DEFAULT true CHECK (id),
  company_name text NOT NULL DEFAULT 'FinDesk',
  legal_name text NOT NULL DEFAULT '',
  address text NOT NULL DEFAULT '',
  phone text NOT NULL DEFAULT '',
  email text NOT NULL DEFAULT '',
  tax_number text NOT NULL DEFAULT '',
  base_currency text NOT NULL DEFAULT 'UGX' CHECK (base_currency ~ '^[A-Z]{3}$'),
  currency_codes text[] NOT NULL DEFAULT ARRAY['UGX','USD','EUR','GBP','KES'],
  receipt_format text NOT NULL DEFAULT '80mm' CHECK (receipt_format IN ('58mm','80mm','a4')),
  receipt_footer text NOT NULL DEFAULT '',
  fiscal_year_start_month integer NOT NULL DEFAULT 1
    CHECK (fiscal_year_start_month BETWEEN 1 AND 12),
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid REFERENCES auth.users(id),
  CONSTRAINT company_settings_text_lengths CHECK (
    length(company_name) BETWEEN 1 AND 80
    AND length(legal_name) <= 120
    AND length(address) <= 200
    AND length(phone) <= 30
    AND length(email) <= 120
    AND length(tax_number) <= 40
    AND length(receipt_footer) <= 200
    AND cardinality(currency_codes) BETWEEN 1 AND 12
  )
);

DROP TRIGGER IF EXISTS company_settings_updated ON public.company_settings;
CREATE TRIGGER company_settings_updated BEFORE UPDATE ON public.company_settings
  FOR EACH ROW EXECUTE FUNCTION public.touch_updated_at();

INSERT INTO public.company_settings (id) VALUES (true)
ON CONFLICT (id) DO NOTHING;

CREATE TABLE IF NOT EXISTS public.expenses (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  expense_date date NOT NULL DEFAULT current_date CHECK (expense_date <= current_date),
  category text NOT NULL CHECK (category IN (
    'salaries','rent','utilities','transport','licences','bank_charges','cash_shortage','misc'
  )),
  description text NOT NULL,
  amount numeric(20,2) NOT NULL CHECK (amount > 0),
  paid_from text NOT NULL DEFAULT 'cash' CHECK (paid_from IN ('cash','bank')),
  branch_id uuid NOT NULL REFERENCES public.branches(id),
  reference text NOT NULL DEFAULT '',
  notes text NOT NULL DEFAULT '',
  journal_entry_id uuid REFERENCES public.journal_entries(id),
  idempotency_key text UNIQUE,
  created_by uuid DEFAULT auth.uid() REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT expenses_text_lengths_valid CHECK (
    length(description) BETWEEN 4 AND 200
    AND length(reference) <= 40
    AND length(notes) <= 300
  )
);

CREATE INDEX IF NOT EXISTS expenses_date_idx ON public.expenses (expense_date DESC, created_at DESC);
CREATE INDEX IF NOT EXISTS expenses_branch_idx ON public.expenses (branch_id);

-- Access helpers -----------------------------------------------------------

CREATE OR REPLACE FUNCTION private.can_manage_expenses()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT private.has_role(auth.uid(),'super_admin')
      OR private.has_role(auth.uid(),'company_owner')
      OR private.has_role(auth.uid(),'general_manager')
      OR private.has_role(auth.uid(),'accountant')
$$;

CREATE OR REPLACE FUNCTION private.can_manage_settings()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT private.is_staff_admin()
$$;

REVOKE ALL ON FUNCTION private.can_manage_expenses() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.can_manage_settings() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.can_manage_expenses() TO authenticated;
GRANT EXECUTE ON FUNCTION private.can_manage_settings() TO authenticated;

-- Recording ----------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.record_expense(
  _expense_date date,
  _category text,
  _description text,
  _amount numeric(20,2),
  _paid_from text,
  _branch_id uuid,
  _reference text DEFAULT '',
  _notes text DEFAULT '',
  _idempotency_key text DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _uid uuid := auth.uid();
  _date date := coalesce(_expense_date, current_date);
  _existing uuid;
  _entry_id uuid;
  _expense_id uuid;
  _expense_code text;
  _payment_code text;
  _lines jsonb;
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _uid AND p.active) THEN
    RAISE EXCEPTION 'Staff profile not found or inactive';
  END IF;
  IF NOT private.can_manage_expenses() THEN
    RAISE EXCEPTION 'Forbidden: your roles cannot record expenses';
  END IF;

  IF _idempotency_key IS NOT NULL THEN
    SELECT id INTO _existing FROM public.expenses WHERE idempotency_key = _idempotency_key;
    IF _existing IS NOT NULL THEN
      RETURN _existing;
    END IF;
  END IF;

  _expense_code := CASE _category
    WHEN 'salaries' THEN '5000'
    WHEN 'rent' THEN '5100'
    WHEN 'utilities' THEN '5200'
    WHEN 'transport' THEN '5300'
    WHEN 'licences' THEN '5400'
    WHEN 'bank_charges' THEN '5500'
    WHEN 'cash_shortage' THEN '5600'
    WHEN 'misc' THEN '5900'
    ELSE NULL
  END;
  IF _expense_code IS NULL THEN
    RAISE EXCEPTION 'Unknown expense category';
  END IF;

  IF _paid_from IS NULL OR _paid_from NOT IN ('cash','bank') THEN
    RAISE EXCEPTION 'Expenses are paid from cash or bank';
  END IF;
  _payment_code := CASE _paid_from WHEN 'bank' THEN '1100' ELSE '1000' END;

  IF _amount IS NULL OR _amount <= 0 THEN
    RAISE EXCEPTION 'Amount must be greater than zero';
  END IF;
  IF length(trim(coalesce(_description,''))) < 4 THEN
    RAISE EXCEPTION 'A description of at least 4 characters is required';
  END IF;
  IF length(coalesce(_reference,'')) > 40 OR length(coalesce(_notes,'')) > 300 THEN
    RAISE EXCEPTION 'One of the text fields is too long';
  END IF;
  IF _date > current_date THEN
    RAISE EXCEPTION 'Expense date cannot be in the future';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.branches b WHERE b.id = _branch_id AND b.active) THEN
    RAISE EXCEPTION 'Invalid or inactive branch';
  END IF;
  IF NOT (private.can_view_all_branches()
          OR EXISTS (SELECT 1 FROM public.branch_assignments a
                     WHERE a.branch_id = _branch_id AND a.user_id = _uid)) THEN
    RAISE EXCEPTION 'Not assigned to this branch';
  END IF;

  _lines := jsonb_build_array(
    jsonb_build_object('account_code', _expense_code, 'side', 'debit',
      'amount', to_char(_amount, 'FM999999999999990.00'), 'memo', trim(_description)),
    jsonb_build_object('account_code', _payment_code, 'side', 'credit',
      'amount', to_char(_amount, 'FM999999999999990.00'), 'memo', 'Expense paid')
  );

  -- The permission check for this transaction already ran above, so this uses
  -- the posting core rather than the arbitrary-entry wrapper.
  _entry_id := private.post_journal_entry_core(
    _date, trim(_description), 'expense', _branch_id, _lines, _idempotency_key, NULL);

  INSERT INTO public.expenses
    (expense_date, category, description, amount, paid_from, branch_id,
     reference, notes, journal_entry_id, idempotency_key, created_by)
  VALUES
    (_date, _category, trim(_description), _amount, _paid_from, _branch_id,
     trim(coalesce(_reference,'')), trim(coalesce(_notes,'')), _entry_id,
     _idempotency_key, _uid)
  RETURNING id INTO _expense_id;

  RETURN _expense_id;
EXCEPTION
  WHEN unique_violation THEN
    IF _idempotency_key IS NOT NULL THEN
      SELECT id INTO _existing FROM public.expenses WHERE idempotency_key = _idempotency_key;
      IF _existing IS NOT NULL THEN
        RETURN _existing;
      END IF;
    END IF;
    RAISE;
END;
$$;

REVOKE ALL ON FUNCTION public.record_expense(date,text,text,numeric,text,uuid,text,text,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_expense(date,text,text,numeric,text,uuid,text,text,text) TO authenticated;

-- RLS ----------------------------------------------------------------------

ALTER TABLE public.company_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.expenses ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS company_settings_read ON public.company_settings;
CREATE POLICY company_settings_read ON public.company_settings FOR SELECT TO authenticated USING (
  EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.active)
);

DROP POLICY IF EXISTS company_settings_update ON public.company_settings;
CREATE POLICY company_settings_update ON public.company_settings FOR UPDATE TO authenticated
  USING (private.can_manage_settings())
  WITH CHECK (private.can_manage_settings());

-- No INSERT/DELETE policies: the settings row is seeded once by this migration.

DROP POLICY IF EXISTS expenses_read ON public.expenses;
CREATE POLICY expenses_read ON public.expenses FOR SELECT TO authenticated USING (
  private.can_view_branch(branch_id)
  AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.active)
);

-- No INSERT/UPDATE/DELETE policies: expenses are written only by
-- record_expense(), which posts the journal entry atomically.

GRANT SELECT ON public.company_settings TO authenticated;
GRANT UPDATE (
  company_name, legal_name, address, phone, email, tax_number,
  currency_codes, receipt_format, receipt_footer, fiscal_year_start_month
) ON public.company_settings TO authenticated;
GRANT SELECT ON public.expenses TO authenticated;
GRANT ALL ON public.company_settings, public.expenses TO service_role;

DROP TRIGGER IF EXISTS expenses_immutable ON public.expenses;
CREATE TRIGGER expenses_immutable BEFORE UPDATE OR DELETE ON public.expenses
  FOR EACH ROW EXECUTE FUNCTION private.block_ledger_changes();

-- ===== 20261102200000_currency_transfers.sql =====
-- Inter-branch currency transfers.
--
-- Moving foreign notes (or UGX cash) between branches is not a trade: the
-- company owns the money before and after, it just sits somewhere else. So the
-- entry debits the destination branch's inventory and credits the source
-- branch's inventory on the same account (1010 for foreign currency, 1000 for
-- UGX cash). Each line carries its own branch_id, which is what makes the
-- per-branch balances in the ledger move.
--
-- Rules enforced here, not in the UI:
--   * Source and destination must be different, active branches.
--   * The caller must be allowed to transfer (admin, general manager, branch
--     manager, supervisor) AND be scoped to BOTH branches — you cannot pull
--     currency out of a branch you do not work in.
--   * The journal entry is posted atomically with the transfer row.
--   * Rows are immutable; corrections are reversing entries.

CREATE TABLE IF NOT EXISTS public.currency_transfers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  amount numeric(20,2) NOT NULL CHECK (amount > 0),
  from_branch_id uuid NOT NULL REFERENCES public.branches(id),
  to_branch_id uuid NOT NULL REFERENCES public.branches(id),
  reference text NOT NULL DEFAULT '',
  notes text NOT NULL DEFAULT '',
  entry_date date NOT NULL DEFAULT current_date CHECK (entry_date <= current_date),
  journal_entry_id uuid REFERENCES public.journal_entries(id),
  idempotency_key text UNIQUE,
  created_by uuid DEFAULT auth.uid() REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT currency_transfers_distinct_branches CHECK (from_branch_id <> to_branch_id),
  CONSTRAINT currency_transfers_text_lengths CHECK (
    length(reference) <= 40 AND length(notes) <= 300
  )
);

CREATE INDEX IF NOT EXISTS currency_transfers_date_idx
  ON public.currency_transfers (entry_date DESC, created_at DESC);
CREATE INDEX IF NOT EXISTS currency_transfers_from_idx
  ON public.currency_transfers (from_branch_id);
CREATE INDEX IF NOT EXISTS currency_transfers_to_idx
  ON public.currency_transfers (to_branch_id);

-- Access helper ------------------------------------------------------------

CREATE OR REPLACE FUNCTION private.can_transfer_currency()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT private.is_staff_admin()
      OR private.has_role(auth.uid(),'general_manager')
      OR private.has_role(auth.uid(),'branch_manager')
      OR private.has_role(auth.uid(),'supervisor')
$$;

REVOKE ALL ON FUNCTION private.can_transfer_currency() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.can_transfer_currency() TO authenticated;

-- Recording ----------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.record_currency_transfer(
  _currency text,
  _amount numeric(20,2),
  _from_branch_id uuid,
  _to_branch_id uuid,
  _reference text DEFAULT '',
  _notes text DEFAULT '',
  _entry_date date DEFAULT NULL,
  _idempotency_key text DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _uid uuid := auth.uid();
  _date date := coalesce(_entry_date, current_date);
  _existing uuid;
  _transfer_id uuid;
  _entry_id uuid;
  _account_code text;
  _from_code text;
  _to_code text;
  _description text;
  _lines jsonb;
  _amount_text text;
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _uid AND p.active) THEN
    RAISE EXCEPTION 'Staff profile not found or inactive';
  END IF;
  IF NOT private.can_transfer_currency() THEN
    RAISE EXCEPTION 'Forbidden: your roles cannot transfer currency between branches';
  END IF;

  IF _idempotency_key IS NOT NULL THEN
    SELECT id INTO _existing FROM public.currency_transfers WHERE idempotency_key = _idempotency_key;
    IF _existing IS NOT NULL THEN
      RETURN _existing;
    END IF;
  END IF;

  IF _currency IS NULL OR _currency !~ '^[A-Z]{3}$' THEN
    RAISE EXCEPTION 'Unknown currency';
  END IF;
  IF _amount IS NULL OR _amount <= 0 THEN
    RAISE EXCEPTION 'Amount must be greater than zero';
  END IF;
  IF _from_branch_id IS NULL OR _to_branch_id IS NULL THEN
    RAISE EXCEPTION 'Choose both a source and a destination branch';
  END IF;
  IF _from_branch_id = _to_branch_id THEN
    RAISE EXCEPTION 'The source and destination branches must be different';
  END IF;
  IF _date > current_date THEN
    RAISE EXCEPTION 'Entry date cannot be in the future';
  END IF;
  IF length(coalesce(_reference,'')) > 40 OR length(coalesce(_notes,'')) > 300 THEN
    RAISE EXCEPTION 'One of the text fields is too long';
  END IF;

  SELECT b.code INTO _from_code FROM public.branches b
   WHERE b.id = _from_branch_id AND b.active;
  IF _from_code IS NULL THEN
    RAISE EXCEPTION 'Invalid or inactive source branch';
  END IF;
  SELECT b.code INTO _to_code FROM public.branches b
   WHERE b.id = _to_branch_id AND b.active;
  IF _to_code IS NULL THEN
    RAISE EXCEPTION 'Invalid or inactive destination branch';
  END IF;

  -- Both ends must be in scope: you can neither take from nor deliver to a
  -- branch you do not work in.
  IF NOT private.can_view_all_branches() THEN
    IF NOT EXISTS (SELECT 1 FROM public.branch_assignments a
                    WHERE a.branch_id = _from_branch_id AND a.user_id = _uid)
       OR NOT EXISTS (SELECT 1 FROM public.branch_assignments a
                       WHERE a.branch_id = _to_branch_id AND a.user_id = _uid) THEN
      RAISE EXCEPTION 'You are not assigned to both branches in this transfer';
    END IF;
  END IF;

  -- UGX cash sits in 1000; every foreign currency shares the inventory account
  -- 1010 and is separated by currency, not by account.
  _account_code := CASE WHEN _currency = 'UGX' THEN '1000' ELSE '1010' END;
  _amount_text := to_char(_amount, 'FM999999999999990.00');
  _description := format('Transfer %s %s from %s to %s',
    to_char(_amount, 'FM999,999,999,990.00'), _currency, _from_code, _to_code);

  -- Same account on both sides, different branches: the company total does not
  -- change, only where the cash sits.
  _lines := jsonb_build_array(
    jsonb_build_object('account_code',_account_code,'side','debit','amount',_amount_text,
      'memo',format('Received from %s', _from_code),'branch_id',_to_branch_id),
    jsonb_build_object('account_code',_account_code,'side','credit','amount',_amount_text,
      'memo',format('Sent to %s', _to_code),'branch_id',_from_branch_id)
  );

  _entry_id := private.post_journal_entry_core(
    _date, _description, 'transfer', NULL, _lines, _idempotency_key, NULL);

  INSERT INTO public.currency_transfers
    (currency, amount, from_branch_id, to_branch_id, reference, notes,
     entry_date, journal_entry_id, idempotency_key, created_by)
  VALUES
    (_currency, _amount, _from_branch_id, _to_branch_id,
     trim(coalesce(_reference,'')), trim(coalesce(_notes,'')),
     _date, _entry_id, _idempotency_key, _uid)
  RETURNING id INTO _transfer_id;

  RETURN _transfer_id;
EXCEPTION
  WHEN unique_violation THEN
    IF _idempotency_key IS NOT NULL THEN
      SELECT id INTO _existing FROM public.currency_transfers WHERE idempotency_key = _idempotency_key;
      IF _existing IS NOT NULL THEN
        RETURN _existing;
      END IF;
    END IF;
    RAISE;
END;
$$;

REVOKE ALL ON FUNCTION public.record_currency_transfer(text,numeric,uuid,uuid,text,text,date,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_currency_transfer(text,numeric,uuid,uuid,text,text,date,text) TO authenticated;

-- RLS ----------------------------------------------------------------------

ALTER TABLE public.currency_transfers ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS currency_transfers_read ON public.currency_transfers;
CREATE POLICY currency_transfers_read ON public.currency_transfers FOR SELECT TO authenticated USING (
  EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.active)
  AND (private.can_view_branch(currency_transfers.from_branch_id)
       OR private.can_view_branch(currency_transfers.to_branch_id))
);

-- No INSERT/UPDATE/DELETE policies: every transfer goes through
-- record_currency_transfer(), which posts the journal entry atomically.

GRANT SELECT ON public.currency_transfers TO authenticated;
GRANT ALL ON public.currency_transfers TO service_role;
REVOKE INSERT, UPDATE, DELETE ON public.currency_transfers FROM authenticated, anon;

DROP TRIGGER IF EXISTS currency_transfers_immutable ON public.currency_transfers;
CREATE TRIGGER currency_transfers_immutable BEFORE UPDATE OR DELETE ON public.currency_transfers
  FOR EACH ROW EXECUTE FUNCTION private.block_ledger_changes();

-- ===== 20261102210000_other_income.sql =====
-- Other income: record non-automatic income (service charges, other income).
--
-- Rules enforced here, not in the UI:
--   * An income entry posts a balanced journal entry atomically: cash/bank is
--     debited and the income account is credited. Amounts are NUMERIC and
--     validated here.
--   * Income rows are immutable after posting; corrections are reversing
--     entries.
--   * Only users who can manage expenses/settings context can record income
--     (managers/accountants) - same permission set as expenses for simplicity.

CREATE TABLE IF NOT EXISTS public.incomes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  income_date date NOT NULL DEFAULT current_date CHECK (income_date <= current_date),
  category text NOT NULL CHECK (category IN ('service_charges','other_income')),
  description text NOT NULL,
  amount numeric(20,2) NOT NULL CHECK (amount > 0),
  received_into text NOT NULL DEFAULT 'cash' CHECK (received_into IN ('cash','bank')),
  branch_id uuid NOT NULL REFERENCES public.branches(id),
  reference text NOT NULL DEFAULT '',
  notes text NOT NULL DEFAULT '',
  journal_entry_id uuid REFERENCES public.journal_entries(id),
  idempotency_key text UNIQUE,
  created_by uuid DEFAULT auth.uid() REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT incomes_text_lengths_valid CHECK (
    length(description) BETWEEN 4 AND 200
    AND length(reference) <= 40
    AND length(notes) <= 300
  )
);

CREATE INDEX IF NOT EXISTS incomes_date_idx ON public.incomes (income_date DESC, created_at DESC);
CREATE INDEX IF NOT EXISTS incomes_branch_idx ON public.incomes (branch_id);

-- Recording ----------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.record_income(
  _income_date date,
  _category text,
  _description text,
  _amount numeric(20,2),
  _received_into text,
  _branch_id uuid,
  _reference text DEFAULT '',
  _notes text DEFAULT '',
  _idempotency_key text DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _uid uuid := auth.uid();
  _date date := coalesce(_income_date, current_date);
  _existing uuid;
  _entry_id uuid;
  _income_id uuid;
  _income_code text;
  _payment_code text;
  _lines jsonb;
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _uid AND p.active) THEN
    RAISE EXCEPTION 'Staff profile not found or inactive';
  END IF;
  IF NOT private.can_manage_expenses() THEN
    RAISE EXCEPTION 'Forbidden: your roles cannot record income';
  END IF;

  IF _idempotency_key IS NOT NULL THEN
    SELECT id INTO _existing FROM public.incomes WHERE idempotency_key = _idempotency_key;
    IF _existing IS NOT NULL THEN
      RETURN _existing;
    END IF;
  END IF;

  _income_code := CASE _category
    WHEN 'service_charges' THEN '4200'
    WHEN 'other_income' THEN '4900'
    ELSE NULL
  END;
  IF _income_code IS NULL THEN
    RAISE EXCEPTION 'Unknown income category';
  END IF;

  IF _received_into IS NULL OR _received_into NOT IN ('cash','bank') THEN
    RAISE EXCEPTION 'Income is received into cash or bank';
  END IF;
  _payment_code := CASE _received_into WHEN 'bank' THEN '1100' ELSE '1000' END;

  IF _amount IS NULL OR _amount <= 0 THEN
    RAISE EXCEPTION 'Amount must be greater than zero';
  END IF;
  IF length(trim(coalesce(_description,''))) < 4 THEN
    RAISE EXCEPTION 'A description of at least 4 characters is required';
  END IF;
  IF length(coalesce(_reference,'')) > 40 OR length(coalesce(_notes,'')) > 300 THEN
    RAISE EXCEPTION 'One of the text fields is too long';
  END IF;
  IF _date > current_date THEN
    RAISE EXCEPTION 'Income date cannot be in the future';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.branches b WHERE b.id = _branch_id AND b.active) THEN
    RAISE EXCEPTION 'Invalid or inactive branch';
  END IF;
  IF NOT (private.can_view_all_branches()
          OR EXISTS (SELECT 1 FROM public.branch_assignments a
                     WHERE a.branch_id = _branch_id AND a.user_id = _uid)) THEN
    RAISE EXCEPTION 'Not assigned to this branch';
  END IF;

  _lines := jsonb_build_array(
    jsonb_build_object('account_code', _payment_code, 'side', 'debit',
      'amount', to_char(_amount, 'FM999999999999990.00'), 'memo', 'Income received'),
    jsonb_build_object('account_code', _income_code, 'side', 'credit',
      'amount', to_char(_amount, 'FM999999999999990.00'), 'memo', trim(_description))
  );

  _entry_id := private.post_journal_entry_core(
    _date, trim(_description), 'income', _branch_id, _lines, _idempotency_key, NULL);

  INSERT INTO public.incomes
    (income_date, category, description, amount, received_into, branch_id,
     reference, notes, journal_entry_id, idempotency_key, created_by)
  VALUES
    (_date, _category, trim(_description), _amount, _received_into, _branch_id,
     trim(coalesce(_reference,'')), trim(coalesce(_notes,'')), _entry_id,
     _idempotency_key, _uid)
  RETURNING id INTO _income_id;

  RETURN _income_id;
EXCEPTION
  WHEN unique_violation THEN
    IF _idempotency_key IS NOT NULL THEN
      SELECT id INTO _existing FROM public.incomes WHERE idempotency_key = _idempotency_key;
      IF _existing IS NOT NULL THEN
        RETURN _existing;
      END IF;
    END IF;
    RAISE;
END;
$$;

REVOKE ALL ON FUNCTION public.record_income(date,text,text,numeric,text,uuid,text,text,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_income(date,text,text,numeric,text,uuid,text,text,text) TO authenticated;

-- RLS ----------------------------------------------------------------------

ALTER TABLE public.incomes ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS incomes_read ON public.incomes;
CREATE POLICY incomes_read ON public.incomes FOR SELECT TO authenticated USING (
  private.can_view_branch(branch_id)
  AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.active)
);

GRANT SELECT ON public.incomes TO authenticated;
GRANT ALL ON public.incomes TO service_role;

DROP TRIGGER IF EXISTS incomes_immutable ON public.incomes;
CREATE TRIGGER incomes_immutable BEFORE UPDATE OR DELETE ON public.incomes
  FOR EACH ROW EXECUTE FUNCTION private.block_ledger_changes();

-- ===== 20261103090053_2627b772-4654-47a3-817c-bbc18bc3cbce.sql =====
CREATE TABLE IF NOT EXISTS public.audit_log (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  occurred_at timestamptz NOT NULL DEFAULT now(),
  actor_id uuid,
  table_name text NOT NULL,
  action text NOT NULL,
  record_id text,
  old_data jsonb,
  new_data jsonb
);
GRANT SELECT ON public.audit_log TO authenticated;
GRANT ALL ON public.audit_log TO service_role;
ALTER TABLE public.audit_log ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION private.can_view_audit()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT public.has_role(auth.uid(),'super_admin') OR public.has_role(auth.uid(),'company_owner')
      OR public.has_role(auth.uid(),'general_manager') OR public.has_role(auth.uid(),'accountant')
      OR public.has_role(auth.uid(),'auditor')
$$;
REVOKE ALL ON FUNCTION private.can_view_audit() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.can_view_audit() TO authenticated;

CREATE POLICY "Oversight roles read audit log" ON public.audit_log
  FOR SELECT TO authenticated USING (private.can_view_audit());

CREATE OR REPLACE FUNCTION private.write_audit()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r jsonb;
BEGIN
  r := CASE WHEN TG_OP = 'DELETE' THEN to_jsonb(OLD) ELSE to_jsonb(NEW) END;
  INSERT INTO public.audit_log(actor_id, table_name, action, record_id, old_data, new_data)
  VALUES (auth.uid(), TG_TABLE_NAME, TG_OP, r->>'id',
          CASE WHEN TG_OP <> 'INSERT' THEN to_jsonb(OLD) END,
          CASE WHEN TG_OP <> 'DELETE' THEN to_jsonb(NEW) END);
  RETURN NULL;
END $$;

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['profiles','user_roles','branches','branch_assignments','accounts','journal_entries','customers','momo_transactions','fx_rates','fx_transactions','company_settings','expenses'] LOOP
    IF to_regclass('public.'||t) IS NOT NULL THEN
      EXECUTE format('DROP TRIGGER IF EXISTS audit_%1$s ON public.%1$I', t);
      EXECUTE format('CREATE TRIGGER audit_%1$s AFTER INSERT OR UPDATE OR DELETE ON public.%1$I FOR EACH ROW EXECUTE FUNCTION private.write_audit()', t);
    END IF;
  END LOOP;
END $$;
-- ===== 20261104120000_momo_reversals.sql =====
-- Authorized reversals for mobile money transactions.
--
-- momo_transactions rows are immutable: a trigger refuses updates and deletes.
-- A reversal is therefore recorded twice, permanently:
--   1. a mirror-image journal entry that cancels the original posting, linked by
--      journal_entries.reverses_entry_id (UNIQUE, so an entry reverses once);
--   2. an audit row in momo_reversals naming who reversed it, when and why.
-- Only roles holding transactions.reverse may reverse, and only within a branch
-- they can see. Nothing is deleted: the original stays for audit.

CREATE TABLE IF NOT EXISTS public.momo_reversals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  momo_id uuid NOT NULL UNIQUE REFERENCES public.momo_transactions(id),
  reason text NOT NULL,
  journal_entry_id uuid NOT NULL UNIQUE REFERENCES public.journal_entries(id),
  reversed_by uuid NOT NULL DEFAULT auth.uid() REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT momo_reversal_reason_valid CHECK (length(trim(reason)) BETWEEN 4 AND 300)
);

CREATE INDEX IF NOT EXISTS momo_reversals_momo_idx ON public.momo_reversals (momo_id);

-- Access helper ------------------------------------------------------------

CREATE OR REPLACE FUNCTION private.can_reverse_transactions()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT private.has_role(auth.uid(),'super_admin')
      OR private.has_role(auth.uid(),'company_owner')
      OR private.has_role(auth.uid(),'general_manager')
$$;

REVOKE ALL ON FUNCTION private.can_reverse_transactions() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.can_reverse_transactions() TO authenticated;

-- Reversal -----------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.reverse_momo_transaction(_momo_id uuid, _reason text)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _uid uuid := auth.uid();
  _momo public.momo_transactions%ROWTYPE;
  _lines jsonb;
  _entry_id uuid;
  _reversal_id uuid;
  _reason_text text := trim(coalesce(_reason, ''));
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _uid AND p.active) THEN
    RAISE EXCEPTION 'Staff profile not found or inactive';
  END IF;
  IF NOT private.can_reverse_transactions() THEN
    RAISE EXCEPTION 'Forbidden: your roles cannot reverse transactions';
  END IF;

  SELECT * INTO _momo FROM public.momo_transactions WHERE id = _momo_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Unknown mobile money transaction';
  END IF;

  IF NOT private.can_view_branch(_momo.branch_id) THEN
    RAISE EXCEPTION 'Forbidden: not assigned to this branch';
  END IF;
  IF length(_reason_text) < 4 THEN
    RAISE EXCEPTION 'Give a reason of at least 4 characters';
  END IF;
  IF length(_reason_text) > 300 THEN
    RAISE EXCEPTION 'Reason can have at most 300 characters';
  END IF;
  IF EXISTS (SELECT 1 FROM public.momo_reversals r WHERE r.momo_id = _momo_id) THEN
    RAISE EXCEPTION 'This transaction has already been reversed';
  END IF;
  IF _momo.journal_entry_id IS NULL THEN
    RAISE EXCEPTION 'This transaction has no journal entry to reverse';
  END IF;

  -- Mirror the original posting: every debit becomes a credit and vice versa,
  -- for the exact amounts that were posted.
  SELECT jsonb_agg(jsonb_build_object(
           'account_code', a.code,
           'side', CASE WHEN l.side = 'debit' THEN 'credit' ELSE 'debit' END,
           'amount', to_char(l.amount, 'FM999999999999990.00'),
           'memo', left('Reversal: ' || coalesce(nullif(l.memo, ''), a.code), 120)))
    INTO _lines
  FROM public.journal_lines l
  JOIN public.accounts a ON a.id = l.account_id
  WHERE l.entry_id = _momo.journal_entry_id;

  IF _lines IS NULL THEN
    RAISE EXCEPTION 'The original journal entry has no lines';
  END IF;

  -- Correct today, not in the past: the reversal belongs to the period in which
  -- the mistake was found, which is what auditors expect.
  _entry_id := private.post_journal_entry_core(
    current_date,
    format('Reversal of MoMo %s %s — %s', _momo.type, upper(_momo.network), _reason_text),
    'momo_reversal', _momo.branch_id, _lines, NULL, _momo.journal_entry_id);

  INSERT INTO public.momo_reversals (momo_id, reason, journal_entry_id, reversed_by)
  VALUES (_momo_id, _reason_text, _entry_id, _uid)
  RETURNING id INTO _reversal_id;

  RETURN _reversal_id;
END;
$$;

REVOKE ALL ON FUNCTION public.reverse_momo_transaction(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reverse_momo_transaction(uuid, text) TO authenticated;

-- RLS ----------------------------------------------------------------------

ALTER TABLE public.momo_reversals ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS momo_reversals_read ON public.momo_reversals;
CREATE POLICY momo_reversals_read ON public.momo_reversals FOR SELECT TO authenticated USING (
  EXISTS (
    SELECT 1 FROM public.momo_transactions m
    WHERE m.id = momo_reversals.momo_id
      AND private.can_view_branch(m.branch_id)
  )
  AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.active)
);

GRANT SELECT ON public.momo_reversals TO authenticated;
GRANT ALL ON public.momo_reversals TO service_role;
REVOKE INSERT, UPDATE, DELETE ON public.momo_reversals FROM authenticated, anon;

DROP TRIGGER IF EXISTS momo_reversals_immutable ON public.momo_reversals;
CREATE TRIGGER momo_reversals_immutable BEFORE UPDATE OR DELETE ON public.momo_reversals
  FOR EACH ROW EXECUTE FUNCTION private.block_ledger_changes();

-- ===== 20261104150000_reference_data.sql =====
-- Reference data the company controls: mobile money networks and traded currencies.
--
-- Why: networks were fixed to MTN/Airtel and currencies to a hardcoded list in
-- the interface. Both are now rows the company manages.
--
--   * A network carries the float account that funds it, so an added network
--     posts to the right wallet account instead of a guessed one.
--   * Anything already used by a transaction cannot be deleted, only
--     deactivated: history must keep resolving.
--   * Writes go through the functions below; the tables are read-only to
--     clients, so a code path cannot quietly invent a network or currency.
--   * Who decides differs on purpose: a network moves money through a company
--     float account, so only an owner/general manager may change it. A currency
--     and its rate are day-to-day counter work, so any active staff member may
--     keep them correct even when no manager is around. Auditors stay read-only.
--
-- Foreign currency amounts stay two-decimal (numeric(20,2)) exactly as the
-- ledger stores them, which is why added currencies need no decimals setting.

CREATE TABLE IF NOT EXISTS public.momo_networks (
  code text PRIMARY KEY CHECK (code ~ '^[a-z0-9_]{2,20}$'),
  name text NOT NULL CHECK (length(trim(name)) BETWEEN 2 AND 40),
  float_account_code text NOT NULL REFERENCES public.accounts(code),
  active boolean NOT NULL DEFAULT true,
  sort_order integer NOT NULL DEFAULT 100,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

INSERT INTO public.momo_networks (code, name, float_account_code, sort_order)
VALUES ('mtn', 'MTN Mobile Money', '1110', 10),
       ('airtel', 'Airtel Money', '1120', 20)
ON CONFLICT (code) DO NOTHING;

CREATE TABLE IF NOT EXISTS public.fx_currencies (
  code text PRIMARY KEY CHECK (code ~ '^[A-Z]{3}$' AND code <> 'UGX'),
  name text NOT NULL CHECK (length(trim(name)) BETWEEN 2 AND 40),
  active boolean NOT NULL DEFAULT true,
  sort_order integer NOT NULL DEFAULT 100,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

INSERT INTO public.fx_currencies (code, name, sort_order)
VALUES ('USD', 'US Dollar', 10),
       ('EUR', 'Euro', 20),
       ('GBP', 'Pound Sterling', 30),
       ('KES', 'Kenyan Shilling', 40)
ON CONFLICT (code) DO NOTHING;

-- Keep any currency that already has a published rate.
INSERT INTO public.fx_currencies (code, name)
SELECT DISTINCT currency, currency FROM public.fx_rates
ON CONFLICT (code) DO NOTHING;

-- Access helper ------------------------------------------------------------

CREATE OR REPLACE FUNCTION private.can_manage_reference()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT private.has_role(auth.uid(),'super_admin')
      OR private.has_role(auth.uid(),'company_owner')
      OR private.has_role(auth.uid(),'general_manager')
$$;

REVOKE ALL ON FUNCTION private.can_manage_reference() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.can_manage_reference() TO authenticated;

-- Counter work: any active staff member, except an auditor (read-only by design).
CREATE OR REPLACE FUNCTION private.can_manage_currencies()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.active)
     AND NOT private.has_role(auth.uid(),'auditor')
$$;

REVOKE ALL ON FUNCTION private.can_manage_currencies() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.can_manage_currencies() TO authenticated;

-- Mobile money networks: add / edit / deactivate / delete -------------------

CREATE OR REPLACE FUNCTION public.save_momo_network(
  _code text,
  _name text,
  _float_account_code text,
  _active boolean DEFAULT true,
  _sort_order integer DEFAULT 100
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT private.can_manage_reference() THEN
    RAISE EXCEPTION 'Forbidden: your roles cannot change mobile money networks';
  END IF;
  IF _code IS NULL OR _code !~ '^[a-z0-9_]{2,20}$' THEN
    RAISE EXCEPTION 'Use a short lowercase code such as mpesa';
  END IF;
  IF length(trim(coalesce(_name,''))) < 2 THEN
    RAISE EXCEPTION 'Give the network a name';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.accounts a WHERE a.code = _float_account_code AND a.active) THEN
    RAISE EXCEPTION 'Choose an active float account';
  END IF;

  INSERT INTO public.momo_networks (code, name, float_account_code, active, sort_order)
  VALUES (_code, trim(_name), _float_account_code, coalesce(_active, true), coalesce(_sort_order, 100))
  ON CONFLICT (code) DO UPDATE
    SET name = excluded.name,
        float_account_code = excluded.float_account_code,
        active = excluded.active,
        sort_order = excluded.sort_order,
        updated_at = now();

  -- Moving a wallet to a different float account keeps history honest: closed
  -- transactions already posted against the old account and are unaffected.
END;
$$;

REVOKE ALL ON FUNCTION public.save_momo_network(text,text,text,boolean,integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_momo_network(text,text,text,boolean,integer) TO authenticated;

CREATE OR REPLACE FUNCTION public.delete_momo_network(_code text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT private.can_manage_reference() THEN
    RAISE EXCEPTION 'Forbidden: your roles cannot change mobile money networks';
  END IF;
  IF EXISTS (SELECT 1 FROM public.momo_transactions t WHERE t.network = _code) THEN
    RAISE EXCEPTION 'This network has transactions. Deactivate it instead of deleting it';
  END IF;

  DELETE FROM public.momo_networks WHERE code = _code;
END;
$$;

REVOKE ALL ON FUNCTION public.delete_momo_network(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_momo_network(text) TO authenticated;

-- Forex currencies: add / edit / delete ------------------------------------

CREATE OR REPLACE FUNCTION public.save_fx_currency(
  _code text,
  _name text,
  _active boolean DEFAULT true,
  _sort_order integer DEFAULT 100
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _normalised text := upper(trim(coalesce(_code,'')));
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT private.can_manage_currencies() THEN
    RAISE EXCEPTION 'Forbidden: your profile cannot change currencies';
  END IF;
  IF _normalised !~ '^[A-Z]{3}$' OR _normalised = 'UGX' THEN
    RAISE EXCEPTION 'Use a three letter currency code such as AED, and not the base currency';
  END IF;
  IF length(trim(coalesce(_name,''))) < 2 THEN
    RAISE EXCEPTION 'Give the currency a name';
  END IF;

  INSERT INTO public.fx_currencies (code, name, active, sort_order)
  VALUES (_normalised, trim(_name), coalesce(_active, true), coalesce(_sort_order, 100))
  ON CONFLICT (code) DO UPDATE
    SET name = excluded.name,
        active = excluded.active,
        sort_order = excluded.sort_order,
        updated_at = now();
END;
$$;

REVOKE ALL ON FUNCTION public.save_fx_currency(text,text,boolean,integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_fx_currency(text,text,boolean,integer) TO authenticated;

CREATE OR REPLACE FUNCTION public.delete_fx_currency(_code text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _normalised text := upper(trim(coalesce(_code,'')));
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT private.can_manage_currencies() THEN
    RAISE EXCEPTION 'Forbidden: your profile cannot change currencies';
  END IF;
  IF EXISTS (SELECT 1 FROM public.fx_rates r WHERE r.currency = _normalised)
     OR EXISTS (SELECT 1 FROM public.fx_transactions t WHERE t.currency = _normalised) THEN
    RAISE EXCEPTION 'This currency has rates or trades. Deactivate it instead of deleting it';
  END IF;

  DELETE FROM public.fx_currencies WHERE code = _normalised;
END;
$$;

REVOKE ALL ON FUNCTION public.delete_fx_currency(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_fx_currency(text) TO authenticated;

-- Network check on recorded transactions ------------------------------------

-- Networks are now data, so the old two-value constraint has to go.
DO $$
DECLARE
  _constraint text;
BEGIN
  SELECT c.conname INTO _constraint
  FROM pg_constraint c
  WHERE c.conrelid = 'public.momo_transactions'::regclass
    AND c.contype = 'c'
    AND pg_get_constraintdef(c.oid) ILIKE '%network%'
    AND pg_get_constraintdef(c.oid) ILIKE '%mtn%';

  IF _constraint IS NOT NULL THEN
    EXECUTE format('ALTER TABLE public.momo_transactions DROP CONSTRAINT %I', _constraint);
  END IF;
END $$;

-- Recording, now resolving the float account from momo_networks -------------

CREATE OR REPLACE FUNCTION public.record_momo_transaction(
  _network text,
  _type text,
  _amount numeric(20,2),
  _commission numeric(20,2),
  _branch_id uuid,
  _customer_id uuid DEFAULT NULL,
  _customer_ref text DEFAULT '',
  _network_ref text DEFAULT '',
  _notes text DEFAULT '',
  _entry_date date DEFAULT NULL,
  _idempotency_key text DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _uid uuid := auth.uid();
  _date date := coalesce(_entry_date, current_date);
  _existing uuid;
  _entry_id uuid;
  _momo_id uuid;
  _float_code text;
  _description text;
  _payout numeric(20,2);
  _lines jsonb;
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _uid AND p.active) THEN
    RAISE EXCEPTION 'Staff profile not found or inactive';
  END IF;
  IF NOT private.can_transact_momo() THEN
    RAISE EXCEPTION 'Forbidden: your roles cannot record mobile money transactions';
  END IF;

  IF _idempotency_key IS NOT NULL THEN
    SELECT id INTO _existing FROM public.momo_transactions WHERE idempotency_key = _idempotency_key;
    IF _existing IS NOT NULL THEN
      RETURN _existing;
    END IF;
  END IF;

  IF _network IS NULL OR _network !~ '^[a-z0-9_]{2,20}$' THEN
    RAISE EXCEPTION 'Unknown mobile money network';
  END IF;
  IF _type IS NULL OR _type NOT IN ('deposit','withdrawal') THEN
    RAISE EXCEPTION 'Unknown transaction type';
  END IF;
  IF _amount IS NULL OR _amount <= 0 THEN
    RAISE EXCEPTION 'Amount must be greater than zero';
  END IF;
  IF _commission IS NULL OR _commission < 0 THEN
    RAISE EXCEPTION 'Commission cannot be negative';
  END IF;
  IF _type = 'withdrawal' AND _commission >= _amount THEN
    RAISE EXCEPTION 'Commission must be less than the withdrawal amount';
  END IF;
  IF _date > current_date THEN
    RAISE EXCEPTION 'Entry date cannot be in the future';
  END IF;
  IF length(coalesce(_customer_ref,'')) > 80
     OR length(coalesce(_network_ref,'')) > 40
     OR length(coalesce(_notes,'')) > 300 THEN
    RAISE EXCEPTION 'One of the text fields is too long';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.branches b WHERE b.id = _branch_id AND b.active) THEN
    RAISE EXCEPTION 'Invalid or inactive branch';
  END IF;
  IF NOT (private.is_staff_admin() OR private.has_role(_uid,'general_manager')
          OR EXISTS (SELECT 1 FROM public.branch_assignments a WHERE a.branch_id = _branch_id AND a.user_id = _uid)) THEN
    RAISE EXCEPTION 'Not assigned to this branch';
  END IF;

  IF _customer_id IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public.customers c WHERE c.id = _customer_id) THEN
    RAISE EXCEPTION 'Unknown customer';
  END IF;

  -- The network decides which wallet account holds the float.
  SELECT n.float_account_code INTO _float_code
    FROM public.momo_networks n
   WHERE n.code = _network AND n.active;
  IF _float_code IS NULL THEN
    RAISE EXCEPTION 'Unknown or inactive mobile money network';
  END IF;

  _description := format('MoMo %s %s of %s%s',
    _type, upper(_network), to_char(_amount, 'FM999,999,999,990.00'),
    CASE WHEN coalesce(_network_ref,'') = '' THEN '' ELSE ' ref ' || trim(_network_ref) END);

  IF _type = 'deposit' THEN
    -- Customer hands over cash (amount + commission); float pays the e-money.
    _lines := jsonb_build_array(
      jsonb_build_object('account_code','1000','side','debit',
        'amount', to_char(_amount + _commission, 'FM999999999999990.00'), 'memo','Cash received'),
      jsonb_build_object('account_code',_float_code,'side','credit',
        'amount', to_char(_amount, 'FM999999999999990.00'), 'memo','MoMo float paid out')
    );
    IF _commission > 0 THEN
      _lines := _lines || jsonb_build_array(
        jsonb_build_object('account_code','4100','side','credit',
          'amount', to_char(_commission, 'FM999999999999990.00'), 'memo','MoMo commission'));
    END IF;
  ELSE
    -- Customer sends e-money; agent pays out cash minus commission.
    _payout := _amount - _commission;
    _lines := jsonb_build_array(
      jsonb_build_object('account_code',_float_code,'side','debit',
        'amount', to_char(_amount, 'FM999999999999990.00'), 'memo','MoMo float received'),
      jsonb_build_object('account_code','1000','side','credit',
        'amount', to_char(_payout, 'FM999999999999990.00'), 'memo','Cash paid out')
    );
    IF _commission > 0 THEN
      _lines := _lines || jsonb_build_array(
        jsonb_build_object('account_code','4100','side','credit',
          'amount', to_char(_commission, 'FM999999999999990.00'), 'memo','MoMo commission'));
    END IF;
  END IF;

  _entry_id := private.post_journal_entry_core(
    _date, _description, 'momo_' || _type, _branch_id, _lines, _idempotency_key, NULL);

  INSERT INTO public.momo_transactions
    (network, type, amount, commission, branch_id, customer_id, customer_ref,
     network_ref, notes, entry_date, journal_entry_id, idempotency_key, created_by)
  VALUES
    (_network, _type, _amount, _commission, _branch_id, _customer_id, trim(coalesce(_customer_ref,'')),
     trim(coalesce(_network_ref,'')), trim(coalesce(_notes,'')), _date, _entry_id,
     _idempotency_key, _uid)
  RETURNING id INTO _momo_id;

  RETURN _momo_id;
EXCEPTION
  WHEN unique_violation THEN
    IF _idempotency_key IS NOT NULL THEN
      SELECT id INTO _existing FROM public.momo_transactions WHERE idempotency_key = _idempotency_key;
      IF _existing IS NOT NULL THEN
        RETURN _existing;
      END IF;
    END IF;
    RAISE;
END;
$$;

REVOKE ALL ON FUNCTION public.record_momo_transaction(text,text,numeric,numeric,uuid,uuid,text,text,text,date,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_momo_transaction(text,text,numeric,numeric,uuid,uuid,text,text,text,date,text) TO authenticated;

-- RLS ----------------------------------------------------------------------

ALTER TABLE public.momo_networks ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.fx_currencies ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS momo_networks_read ON public.momo_networks;
CREATE POLICY momo_networks_read ON public.momo_networks FOR SELECT TO authenticated USING (
  EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.active)
);

DROP POLICY IF EXISTS fx_currencies_read ON public.fx_currencies;
CREATE POLICY fx_currencies_read ON public.fx_currencies FOR SELECT TO authenticated USING (
  EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.active)
);

GRANT SELECT ON public.momo_networks, public.fx_currencies TO authenticated;
GRANT ALL ON public.momo_networks, public.fx_currencies TO service_role;
REVOKE INSERT, UPDATE, DELETE ON public.momo_networks, public.fx_currencies FROM authenticated, anon;

-- Publishing a rate is also counter work, so the insert policy follows the same
-- rule as save_fx_currency(). Rates stay append-only: there is still no UPDATE or
-- DELETE grant, so a published rate cannot be rewritten.
DROP POLICY IF EXISTS fx_rates_insert ON public.fx_rates;
CREATE POLICY fx_rates_insert ON public.fx_rates FOR INSERT TO authenticated WITH CHECK (
  private.can_manage_currencies()
);

-- ===== 20261104160000_branding.sql =====
-- Branding: the name, logo and theme colour the company sees.
--
-- Rules enforced here, not in the UI:
--   * The three branding columns live on the single company_settings row, so the
--     existing policy applies: only super admins and the company owner may
--     change them (private.can_manage_settings()).
--   * The sign-in screen must brand itself before anyone has signed in, and the
--     settings row is readable only by active staff. public_branding() therefore
--     exposes exactly the three non-sensitive branding values to anon too.
--   * Logos are uploaded to a public storage bucket, writable only by the same
--     administrators and limited to raster images, because an SVG can carry
--     script.

ALTER TABLE public.company_settings
  ADD COLUMN IF NOT EXISTS app_name text NOT NULL DEFAULT 'FinDesk',
  ADD COLUMN IF NOT EXISTS logo_url text NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS theme_primary text NOT NULL DEFAULT '#7c3aed';

ALTER TABLE public.company_settings
  DROP CONSTRAINT IF EXISTS company_settings_branding_valid;

ALTER TABLE public.company_settings
  ADD CONSTRAINT company_settings_branding_valid CHECK (
    length(app_name) BETWEEN 1 AND 40
    AND length(logo_url) <= 500
    AND (logo_url = '' OR logo_url ~* '^https://')
    AND theme_primary ~ '^#[0-9a-fA-F]{6}$'
  );

-- The settings migration granted UPDATE per column; the new columns need theirs.
GRANT UPDATE (app_name, logo_url, theme_primary) ON public.company_settings TO authenticated;

-- Public branding ----------------------------------------------------------

CREATE OR REPLACE FUNCTION public.public_branding()
RETURNS TABLE (app_name text, logo_url text, theme_primary text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT s.app_name, s.logo_url, s.theme_primary
  FROM public.company_settings s
  WHERE s.id = true
$$;

REVOKE ALL ON FUNCTION public.public_branding() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.public_branding() TO anon, authenticated;

-- Logo storage ------------------------------------------------------------

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('branding', 'branding', true, 2097152, ARRAY['image/png', 'image/jpeg', 'image/webp'])
ON CONFLICT (id) DO NOTHING;

DROP POLICY IF EXISTS branding_public_read ON storage.objects;
CREATE POLICY branding_public_read ON storage.objects FOR SELECT TO anon, authenticated
  USING (bucket_id = 'branding');

DROP POLICY IF EXISTS branding_admin_insert ON storage.objects;
CREATE POLICY branding_admin_insert ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'branding' AND private.can_manage_settings());

DROP POLICY IF EXISTS branding_admin_update ON storage.objects;
CREATE POLICY branding_admin_update ON storage.objects FOR UPDATE TO authenticated
  USING (bucket_id = 'branding' AND private.can_manage_settings())
  WITH CHECK (bucket_id = 'branding' AND private.can_manage_settings());

DROP POLICY IF EXISTS branding_admin_delete ON storage.objects;
CREATE POLICY branding_admin_delete ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'branding' AND private.can_manage_settings());

-- ===== 20261104170000_reset_company_data.sql =====
-- Resetting a company to a clean book.
--
-- Rules enforced here, not in the UI:
--   * Only a super admin may wipe operational history. The company owner can
--     change settings but cannot destroy the books.
--   * Posted rows are immutable on purpose (private.block_ledger_changes).
--     A reset is the one legitimate exception, so the function lifts those
--     triggers inside its own transaction and restores them before it returns.
--   * The whole wipe is one transaction: a failure leaves the books untouched,
--     never half-erased.
--   * Supabase's safeupdate extension refuses a DELETE without a WHERE clause,
--     so every statement here carries `WHERE true`.
--   * Employees survive, with the setup the app needs to keep working: staff
--     profiles, their roles and branch assignments, branches, the company profile
--     and branding, the chart of accounts, mobile money networks and currencies.
--     Everything staff recorded — activity, customers and the rate history — is
--     removed, so the bureau re-enters the day's rates on a clean book.

CREATE OR REPLACE FUNCTION private.can_reset_company_data()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT private.has_role(auth.uid(), 'super_admin')
$$;

REVOKE ALL ON FUNCTION private.can_reset_company_data() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.can_reset_company_data() TO authenticated;

CREATE OR REPLACE FUNCTION public.reset_company_data(_confirmation text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_counts jsonb := '{}'::jsonb;
  v_n integer;
  r record;
BEGIN
  IF NOT private.can_reset_company_data() THEN
    RAISE EXCEPTION 'Only a super admin can delete company data' USING ERRCODE = '42501';
  END IF;

  IF upper(btrim(coalesce(_confirmation, ''))) <> 'RESET' THEN
    RAISE EXCEPTION 'Type RESET to confirm deleting company data' USING ERRCODE = '22023';
  END IF;

  -- Lift the immutability triggers for this transaction only. They are restored
  -- before returning, and any failure rolls the whole transaction back, so the
  -- books are never left writable.
  FOR r IN
    SELECT * FROM unnest(
      ARRAY['momo_reversals', 'journal_lines', 'journal_entries', 'momo_transactions',
            'fx_transactions', 'expenses', 'incomes', 'currency_transfers'],
      ARRAY['momo_reversals_immutable', 'journal_lines_immutable', 'journal_entries_immutable',
            'momo_transactions_immutable', 'fx_transactions_immutable', 'expenses_immutable',
            'incomes_immutable', 'currency_transfers_immutable']
    ) AS t(tbl, trg)
  LOOP
    BEGIN
      EXECUTE format('ALTER TABLE public.%I DISABLE TRIGGER %I', r.tbl, r.trg);
    EXCEPTION WHEN undefined_table OR undefined_object THEN
      NULL;
    END;
  END LOOP;

  -- Children first: reversals and journal lines, then the transaction records
  -- that point at journal entries, then the entries themselves.
  DELETE FROM public.momo_reversals WHERE true;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  v_counts := v_counts || jsonb_build_object('momo_reversals', v_n);

  DELETE FROM public.journal_lines WHERE true;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  v_counts := v_counts || jsonb_build_object('journal_lines', v_n);

  DELETE FROM public.momo_transactions WHERE true;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  v_counts := v_counts || jsonb_build_object('momo_transactions', v_n);

  DELETE FROM public.fx_transactions WHERE true;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  v_counts := v_counts || jsonb_build_object('fx_transactions', v_n);

  DELETE FROM public.expenses WHERE true;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  v_counts := v_counts || jsonb_build_object('expenses', v_n);

  DELETE FROM public.incomes WHERE true;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  v_counts := v_counts || jsonb_build_object('incomes', v_n);

  DELETE FROM public.currency_transfers WHERE true;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  v_counts := v_counts || jsonb_build_object('currency_transfers', v_n);

  DELETE FROM public.journal_entries WHERE true;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  v_counts := v_counts || jsonb_build_object('journal_entries', v_n);

  DELETE FROM public.customers WHERE true;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  v_counts := v_counts || jsonb_build_object('customers', v_n);

  -- Rates are entered by staff each day, so they are history, not setup.
  DELETE FROM public.fx_rates WHERE true;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  v_counts := v_counts || jsonb_build_object('fx_rates', v_n);

  FOR r IN
    SELECT * FROM unnest(
      ARRAY['momo_reversals', 'journal_lines', 'journal_entries', 'momo_transactions',
            'fx_transactions', 'expenses', 'incomes', 'currency_transfers'],
      ARRAY['momo_reversals_immutable', 'journal_lines_immutable', 'journal_entries_immutable',
            'momo_transactions_immutable', 'fx_transactions_immutable', 'expenses_immutable',
            'incomes_immutable', 'currency_transfers_immutable']
    ) AS t(tbl, trg)
  LOOP
    BEGIN
      EXECUTE format('ALTER TABLE public.%I ENABLE TRIGGER %I', r.tbl, r.trg);
    EXCEPTION WHEN undefined_table OR undefined_object THEN
      NULL;
    END;
  END LOOP;

  -- References and customer codes start from 1 again, so a fresh book reads
  -- like a new install rather than a continuation of deleted history.
  IF to_regclass('public.journal_entry_ref_seq') IS NOT NULL THEN
    PERFORM setval('public.journal_entry_ref_seq', 1, false);
  END IF;
  IF to_regclass('public.customer_code_seq') IS NOT NULL THEN
    PERFORM setval('public.customer_code_seq', 1, false);
  END IF;

  -- The per-row audit entries written by the deletes above go too: a clean book
  -- includes a clean trail. One record of the reset itself survives.
  DELETE FROM public.audit_log WHERE true;
  INSERT INTO public.audit_log(actor_id, table_name, action, record_id, old_data, new_data)
  VALUES (
    auth.uid(),
    'platform',
    'RESET',
    NULL,
    NULL,
    jsonb_build_object('deleted', v_counts, 'at', now())
  );

  RETURN jsonb_build_object('deleted', v_counts);
END $$;

REVOKE ALL ON FUNCTION public.reset_company_data(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reset_company_data(text) TO authenticated;

-- ===== 20261105100000_settings_phone_length.sql =====
-- Allow several phone numbers in the company profile.
--
-- The profile phone is printed on receipts and other documents, and a bureau
-- usually publishes more than one line ("+256 757 094429 / +256 751 090").
-- Only the length ceiling grows, from 30 to 60 characters; every other rule in
-- the constraint stays as it was, so no existing row can become invalid.

ALTER TABLE public.company_settings
  DROP CONSTRAINT IF EXISTS company_settings_text_lengths;

ALTER TABLE public.company_settings
  ADD CONSTRAINT company_settings_text_lengths CHECK (
    length(company_name) BETWEEN 1 AND 80
    AND length(legal_name) <= 120
    AND length(address) <= 200
    AND length(phone) <= 60
    AND length(email) <= 120
    AND length(tax_number) <= 40
    AND length(receipt_footer) <= 200
    AND cardinality(currency_codes) BETWEEN 1 AND 12
  );

-- ===== 20261105120000_public_receipts.sql =====
-- Public receipt lookup for the QR code printed on every receipt.
--
-- A scanned QR code opens /receipt/<kind>/<id> without a sign-in, so the page
-- needs one receipt by its full record id. The receipt tables stay closed to
-- anonymous readers; this security-definer function is the only public path
-- and returns just the fields the printed receipt shows, never the whole row.
-- Lookup is by the unguessable record id, so it cannot enumerate receipts.

CREATE OR REPLACE FUNCTION public.get_public_receipt(_kind text, _id uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT CASE
    WHEN _kind = 'fx' THEN (
      SELECT jsonb_build_object(
        'kind', 'fx',
        'id', f.id,
        'type', f.type,
        'currency', f.currency,
        'foreignAmount', f.foreign_amount,
        'rate', f.rate,
        'ugxAmount', f.ugx_amount,
        'costAmount', f.cost_amount,
        'margin', f.margin,
        'settlement', f.settlement,
        'receiptNo', f.receipt_no,
        'customerRef', f.customer_ref,
        'notes', f.notes,
        'entryDate', f.entry_date,
        'branchName', b.name,
        'servedBy', COALESCE(p.display_name, '')
      )
      FROM public.fx_transactions f
      JOIN public.branches b ON b.id = f.branch_id
      LEFT JOIN public.profiles p ON p.id = f.created_by
      WHERE f.id = _id
    )
    WHEN _kind = 'momo' THEN (
      SELECT jsonb_build_object(
        'kind', 'momo',
        'id', m.id,
        'network', m.network,
        'networkName', COALESCE(n.name, m.network),
        'type', m.type,
        'amount', m.amount,
        'commission', m.commission,
        'customer', COALESCE(c.name, NULLIF(m.customer_ref, ''), 'Walk-in'),
        'networkRef', m.network_ref,
        'notes', m.notes,
        'entryDate', m.entry_date,
        'branchName', b.name,
        'servedBy', COALESCE(p.display_name, '')
      )
      FROM public.momo_transactions m
      JOIN public.branches b ON b.id = m.branch_id
      LEFT JOIN public.momo_networks n ON n.code = m.network
      LEFT JOIN public.customers c ON c.id = m.customer_id
      LEFT JOIN public.profiles p ON p.id = m.created_by
      WHERE m.id = _id
    )
    ELSE NULL
  END;
$$;

-- Company header shown on the public receipt; only the printed fields.
CREATE OR REPLACE FUNCTION public.get_public_receipt_company()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT jsonb_build_object(
    'companyName', s.company_name,
    'address', s.address,
    'phone', s.phone,
    'email', s.email,
    'taxNumber', s.tax_number,
    'receiptFormat', s.receipt_format,
    'receiptFooter', s.receipt_footer
  )
  FROM public.company_settings s
  WHERE s.id
$$;

REVOKE ALL ON FUNCTION public.get_public_receipt(text, uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.get_public_receipt_company() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_public_receipt(text, uuid) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_public_receipt_company() TO anon, authenticated;

-- ===== 20261105140000_security_hardening.sql =====
-- Security hardening.
--
-- 1. A new sign-in now starts inactive. The profile trigger creates a row for
--    every auth user, including a self-service sign-up if email signup is ever
--    left enabled, and an active profile can read exchange rates, accounts and
--    branding through RLS. Administrators now activate staff explicitly.
-- 2. The one-time bootstrap still works: while the company has no roles at all
--    the claim activates its own profile as part of granting super_admin.
-- 3. public.has_role was reachable over the REST API by any signed-in user, so
--    one employee could ask whether a colleague holds a given role. Policies
--    call private.has_role, so the API-facing wrapper can be closed.

ALTER TABLE public.profiles ALTER COLUMN active SET DEFAULT false;

CREATE OR REPLACE FUNCTION private.claim_initial_admin()
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _uid uuid := auth.uid();
  _has_roles boolean;
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('findesk.claim_initial_admin'));

  SELECT EXISTS (SELECT 1 FROM public.user_roles) INTO _has_roles;
  IF _has_roles THEN
    RETURN false;
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _uid) THEN
    RAISE EXCEPTION 'Staff profile not found';
  END IF;

  UPDATE public.profiles SET active = true WHERE id = _uid AND NOT active;

  INSERT INTO public.user_roles (user_id, role)
  VALUES (_uid, 'super_admin')
  ON CONFLICT (user_id, role) DO NOTHING;

  RETURN true;
END;
$$;

REVOKE ALL ON FUNCTION private.claim_initial_admin() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.claim_initial_admin() TO authenticated;

REVOKE EXECUTE ON FUNCTION public.has_role(uuid, public.app_role) FROM authenticated;

-- ===== 20261105160000_momo_network_float.sql =====
-- Every mobile money network gets a float account of its own when it is added.
--
-- Why: a new wallet used to be pointed at an account picked from the chart of
-- accounts, so two wallets (or a wallet and the till) could post to one balance
-- and per-network reconciliation became guesswork. Adding a network now creates
-- the asset account that holds its float, so each wallet's money is separate
-- from the first transaction.
--
-- Existing rows are untouched. Editing a network can still move it to another
-- active account, and transactions already posted stay on the account they used,
-- so history keeps resolving.
--
-- Accounts live in 1130-1990, ten apart: 1100 is the bank account and 1110/1120
-- are the seeded MTN and Airtel floats, so a generated code never collides with
-- them or with a code added later by hand.

CREATE OR REPLACE FUNCTION private.create_momo_float_account(_name text)
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _label text := format('Mobile money float — %s', trim(_name));
  _existing text;
  _next integer := 1130;
BEGIN
  -- Serialise allocation: two managers adding networks at the same moment must
  -- not be handed the same code.
  PERFORM pg_advisory_xact_lock(hashtext('findesk.momo_float_account'));

  -- A retried save must not leave a wallet with two float accounts.
  SELECT a.code INTO _existing
    FROM public.accounts a
   WHERE a.name = _label AND a.type = 'asset'
   ORDER BY a.code
   LIMIT 1;
  IF _existing IS NOT NULL THEN
    RETURN _existing;
  END IF;

  WHILE _next < 2000 AND EXISTS (SELECT 1 FROM public.accounts a WHERE a.code = _next::text) LOOP
    _next := _next + 10;
  END LOOP;
  IF _next >= 2000 THEN
    RAISE EXCEPTION 'No free float account code left. Switch off a wallet you no longer use first';
  END IF;

  INSERT INTO public.accounts (code, name, type, normal_balance, description, is_system)
  VALUES (_next::text, _label, 'asset', 'debit',
          format('%s float held at branches', trim(_name)), true);

  RETURN _next::text;
END;
$$;

REVOKE ALL ON FUNCTION private.create_momo_float_account(text) FROM PUBLIC, anon, authenticated;

-- Same signature, so existing grants stay in place. The float account is now
-- optional: leave it out and a new network gets its own.
CREATE OR REPLACE FUNCTION public.save_momo_network(
  _code text,
  _name text,
  _float_account_code text DEFAULT NULL,
  _active boolean DEFAULT true,
  _sort_order integer DEFAULT 100
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _existing public.momo_networks;
  _float_code text := nullif(trim(coalesce(_float_account_code, '')), '');
  _name_trim text := trim(coalesce(_name, ''));
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT private.can_manage_reference() THEN
    RAISE EXCEPTION 'Forbidden: your roles cannot change mobile money networks';
  END IF;
  IF _code IS NULL OR _code !~ '^[a-z0-9_]{2,20}$' THEN
    RAISE EXCEPTION 'Use a short lowercase code such as mpesa';
  END IF;
  IF length(_name_trim) < 2 THEN
    RAISE EXCEPTION 'Give the network a name';
  END IF;
  IF _float_code IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public.accounts a WHERE a.code = _float_code AND a.active) THEN
    RAISE EXCEPTION 'Choose an active float account';
  END IF;

  SELECT * INTO _existing FROM public.momo_networks n WHERE n.code = _code;
  -- Editing without naming an account keeps the one the wallet already uses.
  _float_code := coalesce(_float_code, _existing.float_account_code);
  IF _float_code IS NULL THEN
    _float_code := private.create_momo_float_account(_name_trim);
  END IF;

  INSERT INTO public.momo_networks (code, name, float_account_code, active, sort_order)
  VALUES (_code, _name_trim, _float_code, coalesce(_active, true), coalesce(_sort_order, 100))
  ON CONFLICT (code) DO UPDATE
    SET name = excluded.name,
        float_account_code = excluded.float_account_code,
        active = excluded.active,
        sort_order = excluded.sort_order,
        updated_at = now();
END;
$$;

REVOKE ALL ON FUNCTION public.save_momo_network(text,text,text,boolean,integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_momo_network(text,text,text,boolean,integer) TO authenticated;

-- ===== 20261105170000_staff_id_cards.sql =====
-- Employee ID cards: a photo, an employee number and a public verification link.
--
-- Rules enforced here, not in the UI:
--   * Every profile gets an unguessable id_card_token. The QR code printed on
--     the card opens /id/<token>, which returns only what the card itself
--     prints — name, employee number, role, branch, status and photo — never
--     the email, phone or any other personal record.
--   * Photos live in a private storage bucket. Only staff admins upload or read
--     them; the verification page receives a short-lived signed link from the
--     server, so a photo URL cannot be guessed or shared forever.
--   * The employee number is unique and generated once per profile. It is the
--     only part of the card an administrator may edit, because it is the number
--     the company already uses on payroll.

CREATE SEQUENCE IF NOT EXISTS public.staff_code_seq START 1;
REVOKE ALL ON SEQUENCE public.staff_code_seq FROM PUBLIC, anon;

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS staff_code text,
  ADD COLUMN IF NOT EXISTS photo_path text,
  ADD COLUMN IF NOT EXISTS id_card_token uuid NOT NULL DEFAULT gen_random_uuid(),
  ADD COLUMN IF NOT EXISTS id_card_issued_at timestamptz;

ALTER TABLE public.profiles
  DROP CONSTRAINT IF EXISTS profiles_staff_code_valid;
ALTER TABLE public.profiles
  ADD CONSTRAINT profiles_staff_code_valid CHECK (
    staff_code IS NULL OR staff_code ~ '^[A-Z0-9][A-Z0-9-]{1,19}$'
  );

-- A photo path is always "<profile uuid>/<file name>": the folder is the owner,
-- so one employee's photo can never be written into another's folder.
ALTER TABLE public.profiles
  DROP CONSTRAINT IF EXISTS profiles_photo_path_valid;
ALTER TABLE public.profiles
  ADD CONSTRAINT profiles_photo_path_valid CHECK (
    photo_path IS NULL OR photo_path ~ '^[0-9a-f-]{36}/[A-Za-z0-9._-]{1,80}$'
  );

CREATE UNIQUE INDEX IF NOT EXISTS profiles_staff_code_key
  ON public.profiles (staff_code) WHERE staff_code IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS profiles_id_card_token_key
  ON public.profiles (id_card_token);

-- Staff who existed before the card get a number in the order they joined.
WITH numbered AS (
  SELECT id, row_number() OVER (ORDER BY created_at, id) AS n
  FROM public.profiles
  WHERE staff_code IS NULL
)
UPDATE public.profiles p
SET staff_code = 'FD-' || lpad(numbered.n::text, 4, '0')
FROM numbered
WHERE p.id = numbered.id;

SELECT setval(
  'public.staff_code_seq',
  GREATEST((SELECT count(*) FROM public.profiles), 1),
  true
);

CREATE OR REPLACE FUNCTION private.assign_staff_code()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.staff_code IS NULL OR trim(NEW.staff_code) = '' THEN
    NEW.staff_code := 'FD-' || lpad(nextval('public.staff_code_seq')::text, 4, '0');
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION private.assign_staff_code() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS profiles_staff_code ON public.profiles;
CREATE TRIGGER profiles_staff_code BEFORE INSERT ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION private.assign_staff_code();

-- Public verification -------------------------------------------------------
--
-- The QR code on a printed card is scanned by someone with no account, so this
-- is the one anonymous read path. It returns the printed fields only.

CREATE OR REPLACE FUNCTION public.get_staff_id_card(_token uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT jsonb_build_object(
    'displayName', p.display_name,
    'staffCode', coalesce(p.staff_code, ''),
    'active', p.active,
    'photoPath', coalesce(p.photo_path, ''),
    'branchName', coalesce((
      SELECT b.name
      FROM public.branch_assignments a
      JOIN public.branches b ON b.id = a.branch_id
      WHERE a.user_id = p.id
      ORDER BY b.code
      LIMIT 1
    ), ''),
    'roles', coalesce((
      SELECT jsonb_agg(r.role ORDER BY r.role)
      FROM public.user_roles r
      WHERE r.user_id = p.id
    ), '[]'::jsonb),
    'companyName', coalesce((
      SELECT s.company_name FROM public.company_settings s WHERE s.id
    ), '')
  )
  FROM public.profiles p
  WHERE p.id_card_token = _token
$$;

REVOKE ALL ON FUNCTION public.get_staff_id_card(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_staff_id_card(uuid) TO anon, authenticated;

-- Photo storage -------------------------------------------------------------
--
-- Private on purpose: a face is personal data. The verification page asks the
-- server for a signed link that expires in minutes.

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'staff-photos',
  'staff-photos',
  false,
  5242880,
  ARRAY['image/png', 'image/jpeg', 'image/webp']
)
ON CONFLICT (id) DO NOTHING;

DROP POLICY IF EXISTS staff_photos_admin_read ON storage.objects;
CREATE POLICY staff_photos_admin_read ON storage.objects FOR SELECT TO authenticated
  USING (
    bucket_id = 'staff-photos'
    AND (public.is_staff_admin() OR (storage.foldername(name))[1] = auth.uid()::text)
  );

DROP POLICY IF EXISTS staff_photos_admin_insert ON storage.objects;
CREATE POLICY staff_photos_admin_insert ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'staff-photos' AND public.is_staff_admin());

DROP POLICY IF EXISTS staff_photos_admin_update ON storage.objects;
CREATE POLICY staff_photos_admin_update ON storage.objects FOR UPDATE TO authenticated
  USING (bucket_id = 'staff-photos' AND public.is_staff_admin())
  WITH CHECK (bucket_id = 'staff-photos' AND public.is_staff_admin());

DROP POLICY IF EXISTS staff_photos_admin_delete ON storage.objects;
CREATE POLICY staff_photos_admin_delete ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'staff-photos' AND public.is_staff_admin());

GRANT USAGE ON SEQUENCE public.staff_code_seq TO service_role;

-- ===== 20261106100000_momo_currency_floats.sql =====
-- Foreign currency mobile money floats: a USD deposit is paid out of a USD float.
--
-- Why: a USD deposit used to be converted to UGX and posted against the UGX
-- float, so the USD money had no wallet of its own. Each network now has one
-- float account per traded currency. The ledger stays in UGX (the base currency)
-- and every foreign amount is valued at the published buy rate, so the USD float
-- holds the UGX value of the USD it was funded with. The transaction keeps the
-- original USD amount and rate, so the customer's amount is never lost.
--
-- UGX transactions keep posting to momo_networks.float_account_code, unchanged.

ALTER TABLE public.momo_transactions
  ADD COLUMN IF NOT EXISTS currency text NOT NULL DEFAULT 'UGX',
  ADD COLUMN IF NOT EXISTS foreign_amount numeric(20,2),
  ADD COLUMN IF NOT EXISTS rate numeric(18,6);

ALTER TABLE public.momo_transactions
  DROP CONSTRAINT IF EXISTS momo_transactions_currency_format,
  ADD CONSTRAINT momo_transactions_currency_format CHECK (currency ~ '^[A-Z]{3}$'),
  DROP CONSTRAINT IF EXISTS momo_transactions_foreign_consistent,
  ADD CONSTRAINT momo_transactions_foreign_consistent CHECK (
    (currency = 'UGX' AND foreign_amount IS NULL AND rate IS NULL)
    OR (currency <> 'UGX' AND foreign_amount > 0 AND rate > 0)
  );

-- One float account per network and foreign currency.
CREATE TABLE IF NOT EXISTS public.momo_currency_floats (
  network text NOT NULL REFERENCES public.momo_networks(code),
  currency text NOT NULL REFERENCES public.fx_currencies(code),
  float_account_code text NOT NULL UNIQUE REFERENCES public.accounts(code),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (network, currency)
);

ALTER TABLE public.momo_currency_floats ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS momo_currency_floats_read ON public.momo_currency_floats;
CREATE POLICY momo_currency_floats_read ON public.momo_currency_floats FOR SELECT TO authenticated USING (
  EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.active)
);

GRANT SELECT ON public.momo_currency_floats TO authenticated;
GRANT ALL ON public.momo_currency_floats TO service_role;
REVOKE INSERT, UPDATE, DELETE ON public.momo_currency_floats FROM authenticated, anon;

-- Resolves (and on first use creates) the float account for a network in a currency.
-- UGX uses the network's own float account, exactly as before.
CREATE OR REPLACE FUNCTION private.momo_float_account(_network text, _currency text)
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _code text;
  _name text;
BEGIN
  IF _currency = 'UGX' THEN
    SELECT n.float_account_code INTO _code FROM public.momo_networks n WHERE n.code = _network;
    RETURN _code;
  END IF;

  SELECT f.float_account_code INTO _code
    FROM public.momo_currency_floats f
   WHERE f.network = _network AND f.currency = _currency;
  IF _code IS NOT NULL THEN
    RETURN _code;
  END IF;

  SELECT n.name INTO _name FROM public.momo_networks n WHERE n.code = _network;
  _code := private.create_momo_float_account(format('%s %s', _name, _currency));

  INSERT INTO public.momo_currency_floats (network, currency, float_account_code)
  VALUES (_network, _currency, _code)
  ON CONFLICT (network, currency) DO NOTHING;

  -- A concurrent first use may have created the row first; keep the stored one.
  SELECT f.float_account_code INTO _code
    FROM public.momo_currency_floats f
   WHERE f.network = _network AND f.currency = _currency;
  RETURN _code;
END;
$$;

REVOKE ALL ON FUNCTION private.momo_float_account(text, text) FROM PUBLIC, anon, authenticated;

-- Recording takes the currency. The old 11-argument signature is dropped so
-- clients cannot reach the UGX-only version by accident.
DROP FUNCTION IF EXISTS public.record_momo_transaction(text,text,numeric,numeric,uuid,uuid,text,text,text,date,text);

CREATE OR REPLACE FUNCTION public.record_momo_transaction(
  _network text,
  _type text,
  _amount numeric(20,2),
  _commission numeric(20,2),
  _branch_id uuid,
  _customer_id uuid DEFAULT NULL,
  _customer_ref text DEFAULT '',
  _network_ref text DEFAULT '',
  _notes text DEFAULT '',
  _entry_date date DEFAULT NULL,
  _idempotency_key text DEFAULT NULL,
  _currency text DEFAULT 'UGX',
  _foreign_amount numeric(20,2) DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _uid uuid := auth.uid();
  _date date := coalesce(_entry_date, current_date);
  _existing uuid;
  _entry_id uuid;
  _momo_id uuid;
  _float_code text;
  _rate numeric(18,6);
  _description text;
  _payout numeric(20,2);
  _lines jsonb;
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _uid AND p.active) THEN
    RAISE EXCEPTION 'Staff profile not found or inactive';
  END IF;
  IF NOT private.can_transact_momo() THEN
    RAISE EXCEPTION 'Forbidden: your roles cannot record mobile money transactions';
  END IF;
  IF _idempotency_key IS NOT NULL THEN
    SELECT id INTO _existing FROM public.momo_transactions WHERE idempotency_key = _idempotency_key;
    IF _existing IS NOT NULL THEN
      RETURN _existing;
    END IF;
  END IF;
  IF _currency IS NULL OR _currency !~ '^[A-Z]{3}$' THEN
    RAISE EXCEPTION 'Unknown currency';
  END IF;
  IF _currency <> 'UGX' THEN
    IF _foreign_amount IS NULL OR _foreign_amount <= 0 THEN
      RAISE EXCEPTION 'Foreign amount must be greater than zero';
    END IF;
    SELECT r.buy_rate INTO _rate
      FROM public.fx_rates r
     WHERE r.currency = _currency AND r.effective_from <= _date
     ORDER BY r.effective_from DESC, r.created_at DESC
     LIMIT 1;
    IF _rate IS NULL THEN
      RAISE EXCEPTION 'No published rate for %', _currency;
    END IF;
    -- The ledger is UGX: the foreign amount is valued at the published buy rate.
    -- Whole shillings, as the forex ledger rounds UGX values.
    _amount := round(_foreign_amount * _rate, 0);
  END IF;
  IF _type IS NULL OR _type NOT IN ('deposit','withdrawal') THEN
    RAISE EXCEPTION 'Unknown transaction type';
  END IF;
  IF _amount IS NULL OR _amount <= 0 THEN
    RAISE EXCEPTION 'Amount must be greater than zero';
  END IF;
  IF _commission IS NULL OR _commission < 0 THEN
    RAISE EXCEPTION 'Commission cannot be negative';
  END IF;
  IF _type = 'withdrawal' AND _commission >= _amount THEN
    RAISE EXCEPTION 'Commission must be less than the withdrawal amount';
  END IF;
  IF _date > current_date THEN
    RAISE EXCEPTION 'Entry date cannot be in the future';
  END IF;
  IF length(coalesce(_customer_ref,'')) > 80
     OR length(coalesce(_network_ref,'')) > 40
     OR length(coalesce(_notes,'')) > 300 THEN
    RAISE EXCEPTION 'One of the text fields is too long';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.branches b WHERE b.id = _branch_id AND b.active) THEN
    RAISE EXCEPTION 'Invalid or inactive branch';
  END IF;
  IF NOT (private.is_staff_admin() OR private.has_role(_uid,'general_manager')
          OR EXISTS (SELECT 1 FROM public.branch_assignments a WHERE a.branch_id = _branch_id AND a.user_id = _uid)) THEN
    RAISE EXCEPTION 'Not assigned to this branch';
  END IF;
  IF _customer_id IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public.customers c WHERE c.id = _customer_id) THEN
    RAISE EXCEPTION 'Unknown customer';
  END IF;
  IF _network IS NULL OR _network !~ '^[a-z0-9_]{2,20}$' THEN
    RAISE EXCEPTION 'Unknown mobile money network';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.momo_networks n WHERE n.code = _network AND n.active) THEN
    RAISE EXCEPTION 'Unknown or inactive mobile money network';
  END IF;
  -- The network and currency decide which float holds the money.
  _float_code := private.momo_float_account(_network, _currency);
  IF _float_code IS NULL THEN
    RAISE EXCEPTION 'No float account for % in %', _network, _currency;
  END IF;
  _description := format('MoMo %s %s of %s%s%s',
    _type, upper(_network), to_char(_amount, 'FM999,999,999,990.00'),
    CASE WHEN _currency = 'UGX' THEN '' ELSE format(' (%s %s)', _currency, _foreign_amount) END,
    CASE WHEN coalesce(_network_ref,'') = '' THEN '' ELSE ' ref ' || trim(_network_ref) END);
  IF _type = 'deposit' THEN
    _lines := jsonb_build_array(
      jsonb_build_object('account_code','1000','side','debit',
        'amount', to_char(_amount + _commission, 'FM999999999999990.00'), 'memo','Cash received'),
      jsonb_build_object('account_code',_float_code,'side','credit',
        'amount', to_char(_amount, 'FM999999999999990.00'), 'memo','MoMo float paid out')
    );
  ELSE
    _payout := _amount - _commission;
    _lines := jsonb_build_array(
      jsonb_build_object('account_code',_float_code,'side','debit',
        'amount', to_char(_amount, 'FM999999999999990.00'), 'memo','MoMo float received'),
      jsonb_build_object('account_code','1000','side','credit',
        'amount', to_char(_payout, 'FM999999999999990.00'), 'memo','Cash paid out')
    );
  END IF;
  IF _commission > 0 THEN
    _lines := _lines || jsonb_build_array(
      jsonb_build_object('account_code','4100','side','credit',
        'amount', to_char(_commission, 'FM999999999999990.00'), 'memo','MoMo commission'));
  END IF;

  _entry_id := private.post_journal_entry_core(
    _date, _description, 'momo_' || _type, _branch_id, _lines, _idempotency_key, NULL);

  INSERT INTO public.momo_transactions
    (network, type, amount, commission, branch_id, customer_id, customer_ref,
     network_ref, notes, entry_date, journal_entry_id, idempotency_key, created_by,
     currency, foreign_amount, rate)
  VALUES
    (_network, _type, _amount, _commission, _branch_id, _customer_id, trim(coalesce(_customer_ref,'')),
     trim(coalesce(_network_ref,'')), trim(coalesce(_notes,'')), _date, _entry_id,
     _idempotency_key, _uid,
     _currency, CASE WHEN _currency = 'UGX' THEN NULL ELSE _foreign_amount END,
     CASE WHEN _currency = 'UGX' THEN NULL ELSE _rate END)
  RETURNING id INTO _momo_id;

  RETURN _momo_id;
EXCEPTION
  WHEN unique_violation THEN
    IF _idempotency_key IS NOT NULL THEN
      SELECT id INTO _existing FROM public.momo_transactions WHERE idempotency_key = _idempotency_key;
      IF _existing IS NOT NULL THEN
        RETURN _existing;
      END IF;
    END IF;
    RAISE;
END;
$$;

REVOKE ALL ON FUNCTION public.record_momo_transaction(text,text,numeric,numeric,uuid,uuid,text,text,text,date,text,text,numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_momo_transaction(text,text,numeric,numeric,uuid,uuid,text,text,text,date,text,text,numeric) TO authenticated;

-- ===== 20261106100000_staff_id_card_contacts.sql =====
-- Employee ID card contact details: a phone number per employee, and the
-- verification page reads the office contacts and branch address the card prints.

ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS phone text;

ALTER TABLE public.profiles DROP CONSTRAINT IF EXISTS profiles_phone_valid;
ALTER TABLE public.profiles
  ADD CONSTRAINT profiles_phone_valid CHECK (
    phone IS NULL OR (char_length(phone) <= 40 AND phone ~ '^[0-9+() /,-]*$')
  );

CREATE OR REPLACE FUNCTION public.get_staff_id_card(_token uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT jsonb_build_object(
    'displayName', p.display_name,
    'staffCode', coalesce(p.staff_code, ''),
    'active', p.active,
    'photoPath', coalesce(p.photo_path, ''),
    'email', coalesce(p.email, ''),
    'phone', coalesce(p.phone, ''),
    'branchName', coalesce((
      SELECT b.name FROM public.branch_assignments a
      JOIN public.branches b ON b.id = a.branch_id
      WHERE a.user_id = p.id ORDER BY b.code LIMIT 1), ''),
    'branchAddress', coalesce((
      SELECT b.address FROM public.branch_assignments a
      JOIN public.branches b ON b.id = a.branch_id
      WHERE a.user_id = p.id ORDER BY b.code LIMIT 1), ''),
    'roles', coalesce((
      SELECT jsonb_agg(r.role ORDER BY r.role) FROM public.user_roles r
      WHERE r.user_id = p.id), '[]'::jsonb),
    'companyName', coalesce((SELECT s.company_name FROM public.company_settings s WHERE s.id), ''),
    'companyAddress', coalesce((SELECT s.address FROM public.company_settings s WHERE s.id), ''),
    'companyPhone', coalesce((SELECT s.phone FROM public.company_settings s WHERE s.id), ''),
    'companyEmail', coalesce((SELECT s.email FROM public.company_settings s WHERE s.id), '')
  )
  FROM public.profiles p
  WHERE p.id_card_token = _token
$$;
REVOKE ALL ON FUNCTION public.get_staff_id_card(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_staff_id_card(uuid) TO anon, authenticated;

-- ===== 20261113120000_service_requests.sql =====
-- Customer service requests: a public request form with one chat thread each.
--
-- Rules enforced here, not in the UI:
--   * Both tables are closed to anon and authenticated. A visitor holding the
--     unguessable token can read and add messages to that one request through
--     security-definer functions; staff list and answer through functions that
--     check their role. Nobody can page through other customers' phone numbers.
--   * A request waits, becomes answered when staff reply, and returns to
--     waiting when the customer writes again.
--   * Submissions are capped per phone number, so the public form cannot be used
--     to flood the inbox.

CREATE SEQUENCE IF NOT EXISTS public.service_request_seq;

CREATE TABLE IF NOT EXISTS public.service_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  ticket_no text NOT NULL UNIQUE DEFAULT (
    'REQ-' || lpad(nextval('public.service_request_seq')::text, 5, '0')
  ),
  token text NOT NULL UNIQUE DEFAULT replace(
    gen_random_uuid()::text || gen_random_uuid()::text, '-', ''
  ),
  customer_name text NOT NULL,
  phone text NOT NULL,
  email text NOT NULL DEFAULT '',
  service text NOT NULL,
  status text NOT NULL DEFAULT 'waiting',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT service_requests_name_valid CHECK (length(btrim(customer_name)) BETWEEN 2 AND 80),
  CONSTRAINT service_requests_phone_valid CHECK (phone ~ '^[0-9+ ()-]{7,20}$'),
  CONSTRAINT service_requests_email_valid CHECK (
    email = ''
    OR (length(email) <= 120 AND email ~* '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$')
  ),
  CONSTRAINT service_requests_service_valid CHECK (
    service IN ('forex', 'mobile_money', 'cash_transfer', 'account', 'other')
  ),
  CONSTRAINT service_requests_status_valid CHECK (status IN ('waiting', 'answered', 'closed'))
);

CREATE TABLE IF NOT EXISTS public.service_request_messages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  request_id uuid NOT NULL REFERENCES public.service_requests(id) ON DELETE CASCADE,
  author_kind text NOT NULL,
  author_id uuid REFERENCES public.profiles(id),
  author_name text NOT NULL DEFAULT '',
  body text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT service_request_messages_kind_valid CHECK (author_kind IN ('customer', 'staff')),
  CONSTRAINT service_request_messages_body_valid CHECK (length(btrim(body)) BETWEEN 1 AND 2000)
);

CREATE INDEX IF NOT EXISTS service_requests_status_idx
  ON public.service_requests (status, updated_at DESC);
CREATE INDEX IF NOT EXISTS service_requests_phone_idx
  ON public.service_requests (phone, created_at DESC);
CREATE INDEX IF NOT EXISTS service_request_messages_request_idx
  ON public.service_request_messages (request_id, created_at);

-- Deny by default: readers and writers go through the functions below.
ALTER TABLE public.service_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.service_request_messages ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.service_requests FROM anon, authenticated;
REVOKE ALL ON public.service_request_messages FROM anon, authenticated;
REVOKE ALL ON SEQUENCE public.service_request_seq FROM anon, authenticated;

-- Who may answer customers. Tellers included: they are the people a walk-in
-- customer actually reaches.
CREATE OR REPLACE FUNCTION private.can_serve_requests()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT private.has_role(auth.uid(), 'super_admin')
      OR private.has_role(auth.uid(), 'company_owner')
      OR private.has_role(auth.uid(), 'general_manager')
      OR private.has_role(auth.uid(), 'branch_manager')
      OR private.has_role(auth.uid(), 'supervisor')
      OR private.has_role(auth.uid(), 'forex_teller')
      OR private.has_role(auth.uid(), 'mobile_money_teller')
$$;

REVOKE ALL ON FUNCTION private.can_serve_requests() FROM PUBLIC;

-- Public: create a request and its opening message -------------------------

CREATE OR REPLACE FUNCTION public.create_service_request(
  _name text,
  _phone text,
  _email text,
  _service text,
  _message text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _clean_name text := btrim(COALESCE(_name, ''));
  _clean_phone text := btrim(COALESCE(_phone, ''));
  _clean_email text := lower(btrim(COALESCE(_email, '')));
  _clean_service text := btrim(COALESCE(_service, ''));
  _clean_message text := btrim(COALESCE(_message, ''));
  _row public.service_requests;
BEGIN
  IF length(_clean_name) < 2 OR length(_clean_name) > 80 THEN
    RAISE EXCEPTION 'Enter the name we should call you by.';
  END IF;
  IF _clean_phone !~ '^[0-9+ ()-]{7,20}$' THEN
    RAISE EXCEPTION 'Enter a phone number we can reach you on.';
  END IF;
  IF _clean_email <> '' AND (
    length(_clean_email) > 120
    OR _clean_email !~* '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'
  ) THEN
    RAISE EXCEPTION 'That email address does not look right.';
  END IF;
  IF _clean_service NOT IN ('forex', 'mobile_money', 'cash_transfer', 'account', 'other') THEN
    RAISE EXCEPTION 'Choose the service you need.';
  END IF;
  IF length(_clean_message) < 5 OR length(_clean_message) > 2000 THEN
    RAISE EXCEPTION 'Tell us what you need in a few words.';
  END IF;

  -- Five requests an hour from one number is generous for a real customer and
  -- useless for a script.
  IF (
    SELECT count(*) FROM public.service_requests r
    WHERE r.phone = _clean_phone AND r.created_at > now() - interval '1 hour'
  ) >= 5 THEN
    RAISE EXCEPTION 'Too many requests from this number. Please wait an hour or call the branch.';
  END IF;

  INSERT INTO public.service_requests (customer_name, phone, email, service)
  VALUES (_clean_name, _clean_phone, _clean_email, _clean_service)
  RETURNING * INTO _row;

  INSERT INTO public.service_request_messages (request_id, author_kind, author_name, body)
  VALUES (_row.id, 'customer', _clean_name, _clean_message);

  RETURN jsonb_build_object(
    'token', _row.token,
    'ticketNo', _row.ticket_no,
    'createdAt', _row.created_at
  );
END;
$$;

-- Public: read one thread by its token --------------------------------------

CREATE OR REPLACE FUNCTION public.get_service_request(_token text)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT jsonb_build_object(
    'ticketNo', r.ticket_no,
    'customerName', r.customer_name,
    'service', r.service,
    'status', r.status,
    'createdAt', r.created_at,
    'updatedAt', r.updated_at,
    'messages', COALESCE((
      SELECT jsonb_agg(
        jsonb_build_object(
          'id', m.id,
          'authorKind', m.author_kind,
          'authorName', m.author_name,
          'body', m.body,
          'createdAt', m.created_at
        )
        ORDER BY m.created_at
      )
      FROM public.service_request_messages m
      WHERE m.request_id = r.id
    ), '[]'::jsonb)
  )
  FROM public.service_requests r
  WHERE r.token = btrim(COALESCE(_token, ''))
$$;

-- Public: the customer writes again -----------------------------------------

CREATE OR REPLACE FUNCTION public.add_service_request_message(_token text, _message text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _row public.service_requests;
  _body text := btrim(COALESCE(_message, ''));
BEGIN
  IF length(_body) < 1 OR length(_body) > 2000 THEN
    RAISE EXCEPTION 'Keep your message under 2000 characters.';
  END IF;

  SELECT * INTO _row
  FROM public.service_requests r
  WHERE r.token = btrim(COALESCE(_token, ''))
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'This request link is not valid.';
  END IF;
  IF _row.status = 'closed' THEN
    RAISE EXCEPTION 'This request was closed. Start a new request.';
  END IF;

  INSERT INTO public.service_request_messages (request_id, author_kind, author_name, body)
  VALUES (_row.id, 'customer', _row.customer_name, _body);

  UPDATE public.service_requests
  SET status = 'waiting', updated_at = now()
  WHERE id = _row.id;

  RETURN jsonb_build_object('ok', true);
END;
$$;

-- Staff: the inbox ----------------------------------------------------------

CREATE OR REPLACE FUNCTION public.staff_service_requests()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT private.can_serve_requests() THEN
    RAISE EXCEPTION 'Only staff can read service requests.';
  END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(
      jsonb_build_object(
        'id', r.id,
        'ticketNo', r.ticket_no,
        'customerName', r.customer_name,
        'phone', r.phone,
        'email', r.email,
        'service', r.service,
        'status', r.status,
        'createdAt', r.created_at,
        'updatedAt', r.updated_at,
        'lastBody', COALESCE(last.body, ''),
        'lastAuthorKind', COALESCE(last.author_kind, 'customer'),
        'messageCount', COALESCE(cnt.total, 0)
      )
      ORDER BY
        CASE r.status WHEN 'waiting' THEN 0 WHEN 'answered' THEN 1 ELSE 2 END,
        r.updated_at DESC
    )
    FROM public.service_requests r
    LEFT JOIN LATERAL (
      SELECT m.body, m.author_kind
      FROM public.service_request_messages m
      WHERE m.request_id = r.id
      ORDER BY m.created_at DESC
      LIMIT 1
    ) last ON true
    LEFT JOIN LATERAL (
      SELECT count(*)::int AS total
      FROM public.service_request_messages m
      WHERE m.request_id = r.id
    ) cnt ON true
  ), '[]'::jsonb);
END;
$$;

CREATE OR REPLACE FUNCTION public.staff_service_request(_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT private.can_serve_requests() THEN
    RAISE EXCEPTION 'Only staff can read service requests.';
  END IF;

  RETURN (
    SELECT jsonb_build_object(
      'id', r.id,
      'ticketNo', r.ticket_no,
      'customerName', r.customer_name,
      'phone', r.phone,
      'email', r.email,
      'service', r.service,
      'status', r.status,
      'createdAt', r.created_at,
      'updatedAt', r.updated_at,
      'messages', COALESCE((
        SELECT jsonb_agg(
          jsonb_build_object(
            'id', m.id,
            'authorKind', m.author_kind,
            'authorName', m.author_name,
            'body', m.body,
            'createdAt', m.created_at
          )
          ORDER BY m.created_at
        )
        FROM public.service_request_messages m
        WHERE m.request_id = r.id
      ), '[]'::jsonb)
    )
    FROM public.service_requests r
    WHERE r.id = _id
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.staff_reply_service_request(_id uuid, _message text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _uid uuid := auth.uid();
  _name text;
  _status text;
  _body text := btrim(COALESCE(_message, ''));
BEGIN
  IF _uid IS NULL OR NOT private.can_serve_requests() THEN
    RAISE EXCEPTION 'Only staff can reply to service requests.';
  END IF;
  IF length(_body) < 1 OR length(_body) > 2000 THEN
    RAISE EXCEPTION 'Keep replies under 2000 characters.';
  END IF;

  SELECT r.status INTO _status FROM public.service_requests r WHERE r.id = _id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'That request no longer exists.';
  END IF;
  IF _status = 'closed' THEN
    RAISE EXCEPTION 'Reopen the request before replying.';
  END IF;

  SELECT COALESCE(NULLIF(btrim(p.display_name), ''), p.email, 'Staff')
  INTO _name
  FROM public.profiles p
  WHERE p.id = _uid;

  INSERT INTO public.service_request_messages (request_id, author_kind, author_id, author_name, body)
  VALUES (_id, 'staff', _uid, COALESCE(_name, 'Staff'), _body);

  UPDATE public.service_requests
  SET status = 'answered', updated_at = now()
  WHERE id = _id;

  RETURN jsonb_build_object('ok', true);
END;
$$;

CREATE OR REPLACE FUNCTION public.set_service_request_status(_id uuid, _status text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _clean text := btrim(COALESCE(_status, ''));
BEGIN
  IF auth.uid() IS NULL OR NOT private.can_serve_requests() THEN
    RAISE EXCEPTION 'Only staff can change a service request.';
  END IF;
  IF _clean NOT IN ('waiting', 'answered', 'closed') THEN
    RAISE EXCEPTION 'Unknown request status.';
  END IF;

  UPDATE public.service_requests
  SET status = _clean, updated_at = now()
  WHERE id = _id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'That request no longer exists.';
  END IF;

  RETURN jsonb_build_object('ok', true);
END;
$$;

-- Execute rights ------------------------------------------------------------

REVOKE ALL ON FUNCTION public.create_service_request(text, text, text, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.get_service_request(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.add_service_request_message(text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.staff_service_requests() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.staff_service_request(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.staff_reply_service_request(uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.set_service_request_status(uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.create_service_request(text, text, text, text, text)
  TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_service_request(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.add_service_request_message(text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.staff_service_requests() TO authenticated;
GRANT EXECUTE ON FUNCTION public.staff_service_request(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.staff_reply_service_request(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_service_request_status(uuid, text) TO authenticated;

-- ===== 20261113130000_service_request_realtime.sql =====
-- Instant delivery for service requests.
--
-- Every new message and every status change pings two broadcast topics: the
-- staff inbox and the customer's own thread. The ping carries a request id and
-- a status only — never a message body, name or phone number — because these
-- are public channels; clients treat it purely as a cue to refetch through the
-- authorised functions.
--
-- Broadcast rather than postgres_changes: the tables have no SELECT policy for
-- anonymous visitors, and a customer holds nothing but a token, so row-level
-- change streams could never reach them. realtime.send() runs as the table
-- owner and can publish without opening the tables.

CREATE OR REPLACE FUNCTION private.service_request_ping(_request_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _token text;
  _status text;
  _payload jsonb;
BEGIN
  SELECT r.token, r.status INTO _token, _status
  FROM public.service_requests r
  WHERE r.id = _request_id;

  IF _token IS NULL THEN
    RETURN;
  END IF;

  _payload := jsonb_build_object('requestId', _request_id, 'status', _status);

  PERFORM realtime.send(_payload, 'changed', 'service-requests:staff', false);
  PERFORM realtime.send(_payload, 'changed', 'service-request:' || _token, false);
END;
$$;

REVOKE ALL ON FUNCTION private.service_request_ping(uuid) FROM PUBLIC;

CREATE OR REPLACE FUNCTION private.on_service_request_message()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM private.service_request_ping(NEW.request_id);
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS service_request_messages_ping ON public.service_request_messages;
CREATE TRIGGER service_request_messages_ping
  AFTER INSERT ON public.service_request_messages
  FOR EACH ROW
  EXECUTE FUNCTION private.on_service_request_message();

CREATE OR REPLACE FUNCTION private.on_service_request_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM private.service_request_ping(NEW.id);
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS service_requests_ping ON public.service_requests;
CREATE TRIGGER service_requests_ping
  AFTER UPDATE ON public.service_requests
  FOR EACH ROW
  WHEN (OLD.status IS DISTINCT FROM NEW.status)
  EXECUTE FUNCTION private.on_service_request_change();

-- ===== 20261117100000_public_receipt_momo_currency.sql =====
-- Public mobile money receipts keep the currency the customer paid in.
--
-- Why: a USD deposit used to print as shillings on the QR page, because the
-- lookup returned only the UGX ledger amount. The transaction already stores
-- its currency, foreign amount and rate, so the public receipt returns them
-- too and the printed sheet shows what the customer actually handed over.
-- Additive only: the UGX fields are unchanged, so older clients keep working.

CREATE OR REPLACE FUNCTION public.get_public_receipt(_kind text, _id uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT CASE
    WHEN _kind = 'fx' THEN (
      SELECT jsonb_build_object(
        'kind', 'fx',
        'id', f.id,
        'type', f.type,
        'currency', f.currency,
        'foreignAmount', f.foreign_amount,
        'rate', f.rate,
        'ugxAmount', f.ugx_amount,
        'costAmount', f.cost_amount,
        'margin', f.margin,
        'settlement', f.settlement,
        'receiptNo', f.receipt_no,
        'customerRef', f.customer_ref,
        'notes', f.notes,
        'entryDate', f.entry_date,
        'branchName', b.name,
        'servedBy', COALESCE(p.display_name, '')
      )
      FROM public.fx_transactions f
      JOIN public.branches b ON b.id = f.branch_id
      LEFT JOIN public.profiles p ON p.id = f.created_by
      WHERE f.id = _id
    )
    WHEN _kind = 'momo' THEN (
      SELECT jsonb_build_object(
        'kind', 'momo',
        'id', m.id,
        'network', m.network,
        'networkName', COALESCE(n.name, m.network),
        'type', m.type,
        'amount', m.amount,
        'commission', m.commission,
        'currency', m.currency,
        'foreignAmount', m.foreign_amount,
        'rate', m.rate,
        'customer', COALESCE(c.name, NULLIF(m.customer_ref, ''), 'Walk-in'),
        'networkRef', m.network_ref,
        'notes', m.notes,
        'entryDate', m.entry_date,
        'branchName', b.name,
        'servedBy', COALESCE(p.display_name, '')
      )
      FROM public.momo_transactions m
      JOIN public.branches b ON b.id = m.branch_id
      LEFT JOIN public.momo_networks n ON n.code = m.network
      LEFT JOIN public.customers c ON c.id = m.customer_id
      LEFT JOIN public.profiles p ON p.id = m.created_by
      WHERE m.id = _id
    )
    ELSE NULL
  END;
$$;

REVOKE ALL ON FUNCTION public.get_public_receipt(text, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_public_receipt(text, uuid) TO anon, authenticated;

-- ===== 20261117120000_momo_corrections.sql =====
-- Super-admin corrections for mobile money transactions.
--
-- momo_transactions rows are immutable and posted entries are never edited, so a
-- correction is recorded the accounting way, in one transaction:
--   1. the original is reversed (mirror-image journal entry + momo_reversals row
--      naming who corrected it and why);
--   2. the corrected transaction is recorded as a new row and posting.
-- If either step fails, nothing is written: the caller keeps the original intact
-- and can retry. Only a super admin or company owner may correct, matching the
-- transactions.correct permission in the app's role matrix.
--
-- Migration: supabase/migrations/20261117120000_momo_corrections.sql

CREATE OR REPLACE FUNCTION public.correct_momo_transaction(
  _momo_id uuid,
  _network text,
  _type text,
  _amount numeric(20,2),
  _commission numeric(20,2),
  _branch_id uuid,
  _customer_id uuid DEFAULT NULL,
  _customer_ref text DEFAULT '',
  _network_ref text DEFAULT '',
  _notes text DEFAULT '',
  _entry_date date DEFAULT NULL,
  _idempotency_key text DEFAULT NULL,
  _currency text DEFAULT 'UGX',
  _foreign_amount numeric(20,2) DEFAULT NULL,
  _reason text DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _uid uuid := auth.uid();
  _momo public.momo_transactions%ROWTYPE;
  _reason_text text := trim(coalesce(_reason, ''));
  _new_id uuid;
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _uid AND p.active) THEN
    RAISE EXCEPTION 'Staff profile not found or inactive';
  END IF;
  IF NOT (private.has_role(_uid, 'super_admin') OR private.has_role(_uid, 'company_owner')) THEN
    RAISE EXCEPTION 'Forbidden: only a super admin can correct a transaction';
  END IF;
  IF length(_reason_text) < 4 THEN
    RAISE EXCEPTION 'Give a reason of at least 4 characters';
  END IF;
  IF length(_reason_text) > 300 THEN
    RAISE EXCEPTION 'Reason can have at most 300 characters';
  END IF;

  SELECT * INTO _momo FROM public.momo_transactions WHERE id = _momo_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Unknown mobile money transaction';
  END IF;
  IF NOT private.can_view_branch(_momo.branch_id) THEN
    RAISE EXCEPTION 'Forbidden: not assigned to this branch';
  END IF;
  IF EXISTS (SELECT 1 FROM public.momo_reversals r WHERE r.momo_id = _momo_id) THEN
    RAISE EXCEPTION 'This transaction has already been reversed';
  END IF;

  -- Cancel the original first, then post the replacement. Both calls run inside
  -- this function's transaction: a rejected correction rolls back the reversal.
  PERFORM public.reverse_momo_transaction(_momo_id, _reason_text);

  _new_id := public.record_momo_transaction(
    _network, _type, _amount, _commission, _branch_id, _customer_id, _customer_ref,
    _network_ref, _notes, _entry_date, _idempotency_key, _currency, _foreign_amount);

  RETURN _new_id;
END;
$$;

REVOKE ALL ON FUNCTION public.correct_momo_transaction(
  uuid, text, text, numeric, numeric, uuid, uuid, text, text, text, date, text, text, numeric, text
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.correct_momo_transaction(
  uuid, text, text, numeric, numeric, uuid, uuid, text, text, text, date, text, text, numeric, text
) TO authenticated;

-- ===== 20261117140000_momo_staff_floats.sql =====
-- Employee mobile money floats.
--
-- Why: an agent's e-money float sits in the network's float account, and every
-- teller was drawing on all of it. A super admin can now entrust part of that
-- float to one employee, and that employee's deposits are checked against what
-- is left. The money itself does not move: the ledger keeps posting to the
-- network's float account, so balances, reports and receipts are unchanged.
--
-- How the remaining figure works:
--   * every allocation is recorded, signed (a negative amount takes float back);
--   * a deposit reduces the employee's remaining float, a withdrawal adds to it,
--     because the wallet receives e-money back from the customer;
--   * transactions recorded before the first allocation are not charged, so
--     giving someone a float today starts from today;
--   * reversed transactions never count.
-- Only a super admin or company owner may allocate, matching the
-- floats.allocate permission in the app's role matrix. Allocations are
-- append-only, like the ledger.
--
-- Migration: supabase/migrations/20261117140000_momo_staff_floats.sql

CREATE TABLE IF NOT EXISTS public.momo_staff_floats (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id),
  network text NOT NULL REFERENCES public.momo_networks(code),
  currency text NOT NULL,
  amount numeric(20,2) NOT NULL,
  note text NOT NULL DEFAULT '',
  created_by uuid NOT NULL DEFAULT auth.uid() REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT momo_staff_float_currency_format CHECK (currency ~ '^[A-Z]{3}$'),
  CONSTRAINT momo_staff_float_amount_nonzero CHECK (amount <> 0),
  CONSTRAINT momo_staff_float_note_valid CHECK (length(note) <= 300)
);

CREATE INDEX IF NOT EXISTS momo_staff_floats_user_idx
  ON public.momo_staff_floats (user_id, network, currency);

ALTER TABLE public.momo_staff_floats ENABLE ROW LEVEL SECURITY;

-- An employee reads their own allocation; administrators read all of them.
DROP POLICY IF EXISTS momo_staff_floats_read ON public.momo_staff_floats;
CREATE POLICY momo_staff_floats_read ON public.momo_staff_floats FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR private.is_staff_admin());

GRANT SELECT ON public.momo_staff_floats TO authenticated;
GRANT ALL ON public.momo_staff_floats TO service_role;
REVOKE INSERT, UPDATE, DELETE ON public.momo_staff_floats FROM authenticated, anon;

DROP TRIGGER IF EXISTS momo_staff_floats_immutable ON public.momo_staff_floats;
CREATE TRIGGER momo_staff_floats_immutable BEFORE UPDATE OR DELETE ON public.momo_staff_floats
  FOR EACH ROW EXECUTE FUNCTION private.block_ledger_changes();

-- Positions: given, used and left per employee, network and currency.
-- Security invoker, so the row-level policies above decide who sees whose float.
CREATE OR REPLACE VIEW public.momo_staff_float_positions
WITH (security_invoker = true) AS
WITH given AS (
  SELECT
    f.user_id,
    f.network,
    f.currency,
    sum(f.amount)::numeric(20,2) AS allocated,
    min(f.created_at) AS first_at
  FROM public.momo_staff_floats f
  GROUP BY f.user_id, f.network, f.currency
)
SELECT
  g.user_id,
  g.network,
  g.currency,
  g.allocated,
  coalesce(
    sum(CASE WHEN m.type = 'deposit' THEN -v.value ELSE v.value END),
    0
  )::numeric(20,2) AS movement,
  (
    g.allocated + coalesce(
      sum(CASE WHEN m.type = 'deposit' THEN -v.value ELSE v.value END),
      0
    )
  )::numeric(20,2) AS remaining
FROM given g
LEFT JOIN public.momo_transactions m
  ON m.created_by = g.user_id
 AND m.network = g.network
 AND m.currency = g.currency
 AND m.created_at >= g.first_at
 AND NOT EXISTS (SELECT 1 FROM public.momo_reversals r WHERE r.momo_id = m.id)
LEFT JOIN LATERAL (
  SELECT CASE WHEN m.currency = 'UGX' THEN m.amount ELSE m.foreign_amount END AS value
) v ON true
GROUP BY g.user_id, g.network, g.currency, g.allocated;

REVOKE ALL ON public.momo_staff_float_positions FROM anon;
GRANT SELECT ON public.momo_staff_float_positions TO authenticated, service_role;

-- What one employee has left. NULL means they were never given a float, so no
-- limit applies. SECURITY DEFINER: the check must not depend on what the caller
-- can read.
CREATE OR REPLACE FUNCTION private.momo_staff_float_remaining(
  _user_id uuid,
  _network text,
  _currency text
) RETURNS numeric
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT p.remaining
  FROM public.momo_staff_float_positions p
  WHERE p.user_id = _user_id AND p.network = _network AND p.currency = _currency
$$;

REVOKE ALL ON FUNCTION private.momo_staff_float_remaining(uuid, text, text)
  FROM PUBLIC, anon, authenticated;

-- A deposit may never pay out more than the employee has left.
CREATE OR REPLACE FUNCTION private.enforce_momo_staff_float()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _remaining numeric;
  _requested numeric;
BEGIN
  IF NEW.type <> 'deposit' OR NEW.created_by IS NULL THEN
    RETURN NEW;
  END IF;
  _remaining := private.momo_staff_float_remaining(NEW.created_by, NEW.network, NEW.currency);
  IF _remaining IS NULL THEN
    RETURN NEW;
  END IF;
  _requested := CASE WHEN NEW.currency = 'UGX' THEN NEW.amount ELSE NEW.foreign_amount END;
  IF _requested > _remaining THEN
    RAISE EXCEPTION 'That deposit is more than the float left on this wallet: % % remaining',
      to_char(_remaining, 'FM999,999,990.00'), NEW.currency;
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION private.enforce_momo_staff_float() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS momo_transactions_staff_float ON public.momo_transactions;
CREATE TRIGGER momo_transactions_staff_float BEFORE INSERT ON public.momo_transactions
  FOR EACH ROW EXECUTE FUNCTION private.enforce_momo_staff_float();

-- Allocating and taking back ------------------------------------------------

CREATE OR REPLACE FUNCTION public.allocate_momo_staff_float(
  _user_id uuid,
  _network text,
  _currency text,
  _amount numeric(20,2),
  _note text DEFAULT ''
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _uid uuid := auth.uid();
  _id uuid;
  _remaining numeric;
  _note_text text := trim(coalesce(_note, ''));
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _uid AND p.active) THEN
    RAISE EXCEPTION 'Staff profile not found or inactive';
  END IF;
  IF NOT (private.has_role(_uid, 'super_admin') OR private.has_role(_uid, 'company_owner')) THEN
    RAISE EXCEPTION 'Forbidden: only a super admin can give a float';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _user_id AND p.active) THEN
    RAISE EXCEPTION 'Unknown staff profile';
  END IF;
  IF _currency IS NULL OR _currency !~ '^[A-Z]{3}$' THEN
    RAISE EXCEPTION 'Unknown currency';
  END IF;
  IF _currency <> 'UGX'
     AND NOT EXISTS (SELECT 1 FROM public.fx_currencies c WHERE c.code = _currency) THEN
    RAISE EXCEPTION 'Unknown currency';
  END IF;
  IF _network IS NULL
     OR NOT EXISTS (SELECT 1 FROM public.momo_networks n WHERE n.code = _network AND n.active) THEN
    RAISE EXCEPTION 'Unknown or inactive mobile money network';
  END IF;
  IF _amount IS NULL OR _amount = 0 THEN
    RAISE EXCEPTION 'Enter a float amount';
  END IF;
  IF length(_note_text) > 300 THEN
    RAISE EXCEPTION 'Note can have at most 300 characters';
  END IF;

  INSERT INTO public.momo_staff_floats (user_id, network, currency, amount, note, created_by)
  VALUES (_user_id, _network, _currency, _amount, _note_text, _uid)
  RETURNING id INTO _id;

  -- Taking float back must not leave the employee owing more than they hold.
  _remaining := private.momo_staff_float_remaining(_user_id, _network, _currency);
  IF _remaining < 0 THEN
    RAISE EXCEPTION 'That takes back more float than the employee has left';
  END IF;

  RETURN _id;
END;
$$;

REVOKE ALL ON FUNCTION public.allocate_momo_staff_float(uuid, text, text, numeric, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.allocate_momo_staff_float(uuid, text, text, numeric, text)
  TO authenticated;

-- ===== 20261117160000_momo_reversal_replacement.sql =====
-- Link a correction to the transaction that replaced it.
--
-- A correction reverses the original, then posts a replacement. The replacement
-- id only exists after the reversal row is written, so momo_reversals gets a
-- nullable replacement_id that is filled exactly once, by correct_momo_transaction.
-- Every other change to a reversal row stays blocked, as before.
--
-- Plain reversals (no replacement) keep replacement_id NULL.
--
-- Migration: supabase/migrations/20261117160000_momo_reversal_replacement.sql

ALTER TABLE public.momo_reversals
  ADD COLUMN IF NOT EXISTS replacement_id uuid REFERENCES public.momo_transactions(id);

CREATE UNIQUE INDEX IF NOT EXISTS momo_reversals_replacement_idx
  ON public.momo_reversals (replacement_id)
  WHERE replacement_id IS NOT NULL;

-- Keeps the existing trigger name, so the company reset (which disables
-- momo_reversals_immutable by name) still works unchanged.
CREATE OR REPLACE FUNCTION private.block_reversal_changes()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP = 'UPDATE'
     AND OLD.replacement_id IS NULL
     AND NEW.replacement_id IS NOT NULL
     AND NEW.id = OLD.id
     AND NEW.momo_id = OLD.momo_id
     AND NEW.reason = OLD.reason
     AND NEW.journal_entry_id = OLD.journal_entry_id
     AND NEW.reversed_by = OLD.reversed_by
     AND NEW.created_at = OLD.created_at THEN
    RETURN NEW;
  END IF;
  RAISE EXCEPTION 'Posted ledger entries are immutable — post a reversing entry instead';
END;
$$;

REVOKE ALL ON FUNCTION private.block_reversal_changes() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS momo_reversals_immutable ON public.momo_reversals;
CREATE TRIGGER momo_reversals_immutable BEFORE UPDATE OR DELETE ON public.momo_reversals
  FOR EACH ROW EXECUTE FUNCTION private.block_reversal_changes();

-- Same signature as before; it now also links the reversal to its replacement.
CREATE OR REPLACE FUNCTION public.correct_momo_transaction(
  _momo_id uuid,
  _network text,
  _type text,
  _amount numeric(20,2),
  _commission numeric(20,2),
  _branch_id uuid,
  _customer_id uuid DEFAULT NULL,
  _customer_ref text DEFAULT '',
  _network_ref text DEFAULT '',
  _notes text DEFAULT '',
  _entry_date date DEFAULT NULL,
  _idempotency_key text DEFAULT NULL,
  _currency text DEFAULT 'UGX',
  _foreign_amount numeric(20,2) DEFAULT NULL,
  _reason text DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _uid uuid := auth.uid();
  _momo public.momo_transactions%ROWTYPE;
  _reason_text text := trim(coalesce(_reason, ''));
  _new_id uuid;
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _uid AND p.active) THEN
    RAISE EXCEPTION 'Staff profile not found or inactive';
  END IF;
  IF NOT (private.has_role(_uid, 'super_admin') OR private.has_role(_uid, 'company_owner')) THEN
    RAISE EXCEPTION 'Forbidden: only a super admin can correct a transaction';
  END IF;
  IF length(_reason_text) < 4 THEN
    RAISE EXCEPTION 'Give a reason of at least 4 characters';
  END IF;
  IF length(_reason_text) > 300 THEN
    RAISE EXCEPTION 'Reason can have at most 300 characters';
  END IF;

  SELECT * INTO _momo FROM public.momo_transactions WHERE id = _momo_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Unknown mobile money transaction';
  END IF;
  IF NOT private.can_view_branch(_momo.branch_id) THEN
    RAISE EXCEPTION 'Forbidden: not assigned to this branch';
  END IF;
  IF EXISTS (SELECT 1 FROM public.momo_reversals r WHERE r.momo_id = _momo_id) THEN
    RAISE EXCEPTION 'This transaction has already been reversed';
  END IF;

  -- Cancel the original first, then post the replacement. Both calls run inside
  -- this function's transaction: a rejected correction rolls back the reversal.
  PERFORM public.reverse_momo_transaction(_momo_id, _reason_text);

  _new_id := public.record_momo_transaction(
    _network, _type, _amount, _commission, _branch_id, _customer_id, _customer_ref,
    _network_ref, _notes, _entry_date, _idempotency_key, _currency, _foreign_amount);

  UPDATE public.momo_reversals
     SET replacement_id = _new_id
   WHERE momo_id = _momo_id;

  RETURN _new_id;
END;
$$;

REVOKE ALL ON FUNCTION public.correct_momo_transaction(
  uuid, text, text, numeric, numeric, uuid, uuid, text, text, text, date, text, text, numeric, text
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.correct_momo_transaction(
  uuid, text, text, numeric, numeric, uuid, uuid, text, text, text, date, text, text, numeric, text
) TO authenticated;

-- ===== 20261126100000_fx_amendments.sql =====
-- Correcting a posted forex trade.
--
-- fx_transactions rows and their journal entries are immutable, so "editing" a
-- trade cannot change history. amend_fx_transaction() therefore records a
-- correction in one transaction:
--   1. a mirror-image journal entry that cancels the original posting, linked by
--      journal_entries.reverses_entry_id (UNIQUE, so an entry reverses once);
--   2. the corrected trade as a new fx_transactions row, posted here at the
--      rates the caller supplies — a correction may fix a rate that was struck
--      differently from the published one, so the published rate is not
--      re-imposed;
--   3. an audit row in fx_amendments naming the original, the replacement, who
--      corrected it, when and why.
-- Only a super admin or company owner may correct, matching the
-- transactions.correct permission and correct_momo_transaction(), and only for
-- a branch they can see. Nothing is deleted: the original stays for audit.

CREATE TABLE IF NOT EXISTS public.fx_amendments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  fx_id uuid NOT NULL UNIQUE REFERENCES public.fx_transactions(id),
  replacement_id uuid NOT NULL UNIQUE REFERENCES public.fx_transactions(id),
  reason text NOT NULL,
  reversal_entry_id uuid NOT NULL UNIQUE REFERENCES public.journal_entries(id),
  amended_by uuid NOT NULL DEFAULT auth.uid() REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT fx_amendment_reason_valid CHECK (length(trim(reason)) BETWEEN 4 AND 300)
);

CREATE INDEX IF NOT EXISTS fx_amendments_fx_idx ON public.fx_amendments (fx_id);
CREATE INDEX IF NOT EXISTS fx_amendments_replacement_idx ON public.fx_amendments (replacement_id);

-- Correction ---------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.amend_fx_transaction(
  _fx_id uuid,
  _type text,
  _currency text,
  _foreign_amount numeric(20,2),
  _rate numeric(18,6),
  _cost_rate numeric(18,6),
  _settlement text,
  _branch_id uuid,
  _customer_ref text,
  _receipt_no text,
  _notes text,
  _entry_date date,
  _reason text
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _uid uuid := auth.uid();
  _original public.fx_transactions%ROWTYPE;
  _date date := coalesce(_entry_date, current_date);
  _reason_text text := trim(coalesce(_reason, ''));
  _lines jsonb;
  _reversal_entry_id uuid;
  _replacement_id uuid;
  _entry_id uuid;
  _settlement_code text;
  _ugx numeric(20,2);
  _cost numeric(20,2);
  _margin numeric(20,2);
  _description text;
  _new_lines jsonb;
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _uid AND p.active) THEN
    RAISE EXCEPTION 'Staff profile not found or inactive';
  END IF;
  IF NOT (private.has_role(_uid, 'super_admin') OR private.has_role(_uid, 'company_owner')) THEN
    RAISE EXCEPTION 'Forbidden: only a super admin can correct a transaction';
  END IF;

  SELECT * INTO _original FROM public.fx_transactions WHERE id = _fx_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Unknown forex transaction';
  END IF;
  IF NOT private.can_view_branch(_original.branch_id) THEN
    RAISE EXCEPTION 'Forbidden: not assigned to this branch';
  END IF;
  IF EXISTS (SELECT 1 FROM public.fx_amendments a WHERE a.fx_id = _fx_id) THEN
    RAISE EXCEPTION 'This trade has already been corrected';
  END IF;
  IF _original.journal_entry_id IS NULL THEN
    RAISE EXCEPTION 'This trade has no journal entry to correct';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.journal_entries e WHERE e.reverses_entry_id = _original.journal_entry_id
  ) THEN
    RAISE EXCEPTION 'This trade has already been reversed';
  END IF;

  IF length(_reason_text) < 4 THEN
    RAISE EXCEPTION 'Give a reason of at least 4 characters';
  END IF;
  IF length(_reason_text) > 300 THEN
    RAISE EXCEPTION 'Reason can have at most 300 characters';
  END IF;

  -- The corrected trade is validated as if it were a new one, except that the
  -- rates are whatever the caller enters.
  IF _type IS NULL OR _type NOT IN ('buy','sell') THEN
    RAISE EXCEPTION 'Unknown forex transaction type';
  END IF;
  IF _currency IS NULL OR _currency !~ '^[A-Z]{3}$' OR _currency = 'UGX' THEN
    RAISE EXCEPTION 'Unknown currency';
  END IF;
  IF _foreign_amount IS NULL OR _foreign_amount <= 0 THEN
    RAISE EXCEPTION 'Foreign amount must be greater than zero';
  END IF;
  IF _rate IS NULL OR _rate <= 0 OR _cost_rate IS NULL OR _cost_rate <= 0 THEN
    RAISE EXCEPTION 'Rates must be greater than zero';
  END IF;
  IF _settlement IS NULL OR _settlement NOT IN ('cash','bank') THEN
    RAISE EXCEPTION 'Settlement must be cash or bank';
  END IF;
  IF _date > current_date THEN
    RAISE EXCEPTION 'Entry date cannot be in the future';
  END IF;
  IF length(coalesce(_customer_ref,'')) > 80
     OR length(coalesce(_receipt_no,'')) > 40
     OR length(coalesce(_notes,'')) > 300 THEN
    RAISE EXCEPTION 'One of the text fields is too long';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.branches b WHERE b.id = _branch_id AND b.active) THEN
    RAISE EXCEPTION 'Invalid or inactive branch';
  END IF;

  -- Nothing to correct: refuse rather than reverse and re-post an identical
  -- trade, which would only add noise to the ledger.
  IF _type = _original.type
     AND _currency = _original.currency
     AND _foreign_amount = _original.foreign_amount
     AND _rate = _original.rate
     AND _cost_rate = _original.cost_rate
     AND _settlement = _original.settlement
     AND _branch_id = _original.branch_id
     AND trim(coalesce(_customer_ref, '')) = _original.customer_ref
     AND trim(coalesce(_receipt_no, '')) = _original.receipt_no
     AND trim(coalesce(_notes, '')) = _original.notes
     AND _date = _original.entry_date THEN
    RAISE EXCEPTION 'Nothing has changed on this trade';
  END IF;

  -- Mirror the original posting: every debit becomes a credit and vice versa,
  -- for the exact amounts that were posted.
  SELECT jsonb_agg(jsonb_build_object(
           'account_code', a.code,
           'side', CASE WHEN l.side = 'debit' THEN 'credit' ELSE 'debit' END,
           'amount', to_char(l.amount, 'FM999999999999990.00'),
           'memo', left('Correction reversal: ' || coalesce(nullif(l.memo, ''), a.code), 120)))
    INTO _lines
  FROM public.journal_lines l
  JOIN public.accounts a ON a.id = l.account_id
  WHERE l.entry_id = _original.journal_entry_id;

  IF _lines IS NULL THEN
    RAISE EXCEPTION 'The original journal entry has no lines';
  END IF;

  -- Correct today, not in the past: the reversal belongs to the period in which
  -- the mistake was found, which is what auditors expect.
  _reversal_entry_id := private.post_journal_entry_core(
    current_date,
    format('Correction reversal of forex %s %s %s — %s',
      _original.type, to_char(_original.foreign_amount, 'FM999,999,999,990.00'),
      _original.currency, _reason_text),
    'fx_reversal', _original.branch_id, _lines, NULL, _original.journal_entry_id);

  -- Authoritative money math: NUMERIC only, rounded to whole shillings, exactly
  -- as record_fx_transaction() does it.
  _ugx := round(_foreign_amount * _rate, 0);
  _cost := round(_foreign_amount * _cost_rate, 0);
  _margin := _ugx - _cost;
  IF _ugx <= 0 OR _cost <= 0 THEN
    RAISE EXCEPTION 'The trade value rounds to zero; increase the amount';
  END IF;

  _settlement_code := CASE _settlement WHEN 'bank' THEN '1100' ELSE '1000' END;
  _description := format('Forex %s %s %s at %s UGX (corrected)',
    _type, to_char(_foreign_amount, 'FM999,999,999,990.00'), _currency, _rate);

  IF _type = 'buy' THEN
    -- We buy foreign currency and pay out UGX: inventory up, cash/bank down.
    _new_lines := jsonb_build_array(
      jsonb_build_object('account_code','1010','side','debit',
        'amount', to_char(_cost, 'FM999999999999990.00'), 'memo','Foreign currency bought'),
      jsonb_build_object('account_code',_settlement_code,'side','credit',
        'amount', to_char(_ugx, 'FM999999999999990.00'), 'memo','UGX paid out')
    );
  ELSE
    -- We sell foreign currency and receive UGX: cash/bank up, inventory down
    -- at cost, margin to income (a negative margin debits income).
    _new_lines := jsonb_build_array(
      jsonb_build_object('account_code',_settlement_code,'side','debit',
        'amount', to_char(_ugx, 'FM999999999999990.00'), 'memo','UGX received'),
      jsonb_build_object('account_code','1010','side','credit',
        'amount', to_char(_cost, 'FM999999999999990.00'), 'memo','Foreign currency sold at cost')
    );
    IF _margin > 0 THEN
      _new_lines := _new_lines || jsonb_build_array(
        jsonb_build_object('account_code','4000','side','credit',
          'amount', to_char(_margin, 'FM999999999999990.00'), 'memo','Forex margin'));
    ELSIF _margin < 0 THEN
      _new_lines := _new_lines || jsonb_build_array(
        jsonb_build_object('account_code','4000','side','debit',
          'amount', to_char(-_margin, 'FM999999999999990.00'), 'memo','Forex margin (loss)'));
    END IF;
  END IF;

  _entry_id := private.post_journal_entry_core(
    _date, _description, 'forex_' || _type, _branch_id, _new_lines,
    'fx-amend-entry:' || _fx_id::text, NULL);

  -- The idempotency key makes a second correction of the same trade impossible
  -- even if the audit row is lost.
  INSERT INTO public.fx_transactions
    (type, currency, foreign_amount, rate, cost_rate, ugx_amount, cost_amount, margin,
     settlement, branch_id, customer_ref, receipt_no, notes, entry_date,
     journal_entry_id, idempotency_key, created_by)
  VALUES
    (_type, _currency, _foreign_amount, _rate, _cost_rate, _ugx, _cost, _margin,
     _settlement, _branch_id, trim(coalesce(_customer_ref,'')), trim(coalesce(_receipt_no,'')),
     trim(coalesce(_notes,'')), _date, _entry_id, 'fx-amend:' || _fx_id::text, _uid)
  RETURNING id INTO _replacement_id;

  INSERT INTO public.fx_amendments (fx_id, replacement_id, reason, reversal_entry_id, amended_by)
  VALUES (_fx_id, _replacement_id, _reason_text, _reversal_entry_id, _uid);

  RETURN _replacement_id;
END;
$$;

REVOKE ALL ON FUNCTION public.amend_fx_transaction(uuid,text,text,numeric,numeric,numeric,text,uuid,text,text,text,date,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.amend_fx_transaction(uuid,text,text,numeric,numeric,numeric,text,uuid,text,text,text,date,text) TO authenticated;

-- RLS ----------------------------------------------------------------------

ALTER TABLE public.fx_amendments ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS fx_amendments_read ON public.fx_amendments;
CREATE POLICY fx_amendments_read ON public.fx_amendments FOR SELECT TO authenticated USING (
  EXISTS (
    SELECT 1 FROM public.fx_transactions f
    WHERE f.id = fx_amendments.fx_id
      AND private.can_view_branch(f.branch_id)
  )
  AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.active)
);

GRANT SELECT ON public.fx_amendments TO authenticated;
GRANT ALL ON public.fx_amendments TO service_role;
REVOKE INSERT, UPDATE, DELETE ON public.fx_amendments FROM authenticated, anon;

DROP TRIGGER IF EXISTS fx_amendments_immutable ON public.fx_amendments;
CREATE TRIGGER fx_amendments_immutable BEFORE UPDATE OR DELETE ON public.fx_amendments
  FOR EACH ROW EXECUTE FUNCTION private.block_ledger_changes();

-- ===== 20261126120000_fx_deletions.sql =====
-- Deleting a posted forex trade.
--
-- A posted trade cannot be erased: its journal entry is immutable and the
-- ledger is the record of what happened at the counter. void_fx_transaction()
-- therefore records a deletion in one transaction:
--   1. a mirror-image journal entry that cancels the original posting, dated
--      today (the deletion belongs to the period it was found in), linked by
--      journal_entries.reverses_entry_id (UNIQUE, so an entry reverses once);
--   2. an audit row in fx_deletions naming the trade, who deleted it, when and
--      why. The trade then disappears from the bureau's list, and its reversal
--      keeps the balances honest.
--
-- Only a super admin or company owner may delete, matching the
-- transactions.correct permission and amend_fx_transaction(). A branch-scoped
-- user may only delete within a branch they can see.

CREATE TABLE IF NOT EXISTS public.fx_deletions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  fx_id uuid NOT NULL UNIQUE REFERENCES public.fx_transactions(id),
  reason text NOT NULL,
  reversal_entry_id uuid NOT NULL UNIQUE REFERENCES public.journal_entries(id),
  deleted_by uuid NOT NULL DEFAULT auth.uid() REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT fx_deletion_reason_valid CHECK (length(trim(reason)) BETWEEN 4 AND 300)
);

CREATE INDEX IF NOT EXISTS fx_deletions_fx_idx ON public.fx_deletions (fx_id);

-- Deletion -----------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.void_fx_transaction(_fx_id uuid, _reason text)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _uid uuid := auth.uid();
  _trade public.fx_transactions%ROWTYPE;
  _reason_text text := trim(coalesce(_reason, ''));
  _lines jsonb;
  _reversal_entry_id uuid;
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _uid AND p.active) THEN
    RAISE EXCEPTION 'Staff profile not found or inactive';
  END IF;
  IF NOT (private.has_role(_uid, 'super_admin') OR private.has_role(_uid, 'company_owner')) THEN
    RAISE EXCEPTION 'Forbidden: only a super admin can delete a transaction';
  END IF;

  SELECT * INTO _trade FROM public.fx_transactions WHERE id = _fx_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Unknown forex transaction';
  END IF;
  IF NOT private.can_view_branch(_trade.branch_id) THEN
    RAISE EXCEPTION 'Forbidden: not assigned to this branch';
  END IF;
  IF EXISTS (SELECT 1 FROM public.fx_deletions d WHERE d.fx_id = _fx_id) THEN
    RAISE EXCEPTION 'This trade has already been deleted';
  END IF;
  IF _trade.journal_entry_id IS NULL THEN
    RAISE EXCEPTION 'This trade has no journal entry to reverse';
  END IF;
  -- A correction reverses the original too, so this also catches a trade that
  -- was already corrected rather than deleted.
  IF EXISTS (
    SELECT 1 FROM public.journal_entries e WHERE e.reverses_entry_id = _trade.journal_entry_id
  ) THEN
    RAISE EXCEPTION 'This trade has already been reversed';
  END IF;

  IF length(_reason_text) < 4 THEN
    RAISE EXCEPTION 'Give a reason of at least 4 characters';
  END IF;
  IF length(_reason_text) > 300 THEN
    RAISE EXCEPTION 'Reason can have at most 300 characters';
  END IF;

  -- Mirror the original posting: every debit becomes a credit and vice versa,
  -- for the exact amounts that were posted.
  SELECT jsonb_agg(jsonb_build_object(
           'account_code', a.code,
           'side', CASE WHEN l.side = 'debit' THEN 'credit' ELSE 'debit' END,
           'amount', to_char(l.amount, 'FM999999999999990.00'),
           'memo', left('Deletion reversal: ' || coalesce(nullif(l.memo, ''), a.code), 120)))
    INTO _lines
  FROM public.journal_lines l
  JOIN public.accounts a ON a.id = l.account_id
  WHERE l.entry_id = _trade.journal_entry_id;

  IF _lines IS NULL THEN
    RAISE EXCEPTION 'The original journal entry has no lines';
  END IF;

  _reversal_entry_id := private.post_journal_entry_core(
    current_date,
    format('Deletion of forex %s %s %s — %s',
      _trade.type, to_char(_trade.foreign_amount, 'FM999,999,999,990.00'),
      _trade.currency, _reason_text),
    'fx_reversal', _trade.branch_id, _lines, NULL, _trade.journal_entry_id);

  INSERT INTO public.fx_deletions (fx_id, reason, reversal_entry_id, deleted_by)
  VALUES (_fx_id, _reason_text, _reversal_entry_id, _uid);

  RETURN _reversal_entry_id;
END;
$$;

REVOKE ALL ON FUNCTION public.void_fx_transaction(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.void_fx_transaction(uuid, text) TO authenticated;

-- RLS ----------------------------------------------------------------------

ALTER TABLE public.fx_deletions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS fx_deletions_read ON public.fx_deletions;
CREATE POLICY fx_deletions_read ON public.fx_deletions FOR SELECT TO authenticated USING (
  EXISTS (
    SELECT 1 FROM public.fx_transactions f
    WHERE f.id = fx_deletions.fx_id
      AND private.can_view_branch(f.branch_id)
  )
  AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.active)
);

GRANT SELECT ON public.fx_deletions TO authenticated;
GRANT ALL ON public.fx_deletions TO service_role;
REVOKE INSERT, UPDATE, DELETE ON public.fx_deletions FROM authenticated, anon;

DROP TRIGGER IF EXISTS fx_deletions_immutable ON public.fx_deletions;
CREATE TRIGGER fx_deletions_immutable BEFORE UPDATE OR DELETE ON public.fx_deletions
  FOR EACH ROW EXECUTE FUNCTION private.block_ledger_changes();

COMMIT;
