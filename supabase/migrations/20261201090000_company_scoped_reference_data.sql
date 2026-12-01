-- Multi-company follow-up: branding and reference-data maintenance.
--
-- 20261130120000 moved company_settings, momo_networks and fx_currencies onto
-- (company_id, code) keys. Three things were left unscoped or stale:
--
--   * public_branding() still filtered on company_settings.id, a column the
--     multi-company migration removed, so every call failed.
--   * save_momo_network / save_fx_currency still used ON CONFLICT (code), which
--     no longer matches a unique constraint at all (the save is rejected).
--   * delete_momo_network / delete_fx_currency still matched on code only, and
--     the "has history" guards counted every company's rows, so one company
--     could delete or be blocked by another company's data.
--
-- The public function signatures are unchanged: the services layer calls them
-- with the same arguments.

BEGIN;

-- 1. Branding --------------------------------------------------------------

-- Signed-in staff see their own company. Anonymous visitors (the sign-in
-- screen) only get branding while exactly one company is active, because with
-- several there is no correct answer and guessing would leak one company's
-- name to another's customers.
CREATE OR REPLACE FUNCTION public.public_branding()
RETURNS TABLE (app_name text, logo_url text, theme_primary text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT s.app_name, s.logo_url, s.theme_primary
  FROM public.company_settings s
  WHERE s.company_id = private.current_company_id()
     OR (
       private.current_company_id() IS NULL
       AND (SELECT count(*) FROM public.companies c WHERE c.active) = 1
       AND s.company_id = (SELECT c.id FROM public.companies c WHERE c.active LIMIT 1)
     )
  LIMIT 1
$$;

REVOKE ALL ON FUNCTION public.public_branding() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.public_branding() TO anon, authenticated;

-- 2. Mobile money networks -------------------------------------------------

CREATE OR REPLACE FUNCTION public.save_momo_network(
  _code text,
  _name text,
  _float_account_code text DEFAULT NULL,
  _active boolean DEFAULT true,
  _sort_order integer DEFAULT 100
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _company uuid := private.current_company_id();
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF _company IS NULL THEN
    RAISE EXCEPTION 'No company context for this action';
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
  IF NOT EXISTS (
    SELECT 1 FROM public.accounts a
    WHERE a.company_id = _company AND a.code = _float_account_code AND a.active
  ) THEN
    RAISE EXCEPTION 'Choose an active float account';
  END IF;

  INSERT INTO public.momo_networks (company_id, code, name, float_account_code, active, sort_order)
  VALUES (_company, _code, trim(_name), _float_account_code, coalesce(_active, true), coalesce(_sort_order, 100))
  ON CONFLICT (company_id, code) DO UPDATE
    SET name = excluded.name,
        float_account_code = excluded.float_account_code,
        active = excluded.active,
        sort_order = excluded.sort_order,
        updated_at = now();
END;
$$;

REVOKE ALL ON FUNCTION public.save_momo_network(text,text,text,boolean,integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_momo_network(text,text,text,boolean,integer) TO authenticated;

CREATE OR REPLACE FUNCTION public.delete_momo_network(_code text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _company uuid := private.current_company_id();
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF _company IS NULL THEN
    RAISE EXCEPTION 'No company context for this action';
  END IF;
  IF NOT private.can_manage_reference() THEN
    RAISE EXCEPTION 'Forbidden: your roles cannot change mobile money networks';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.momo_transactions t
    WHERE t.company_id = _company AND t.network = _code
  ) THEN
    RAISE EXCEPTION 'This network has transactions. Deactivate it instead of deleting it';
  END IF;

  DELETE FROM public.momo_networks WHERE company_id = _company AND code = _code;
END;
$$;

REVOKE ALL ON FUNCTION public.delete_momo_network(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_momo_network(text) TO authenticated;

-- 3. Forex currencies ------------------------------------------------------

CREATE OR REPLACE FUNCTION public.save_fx_currency(
  _code text,
  _name text,
  _active boolean DEFAULT true,
  _sort_order integer DEFAULT 100
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _company uuid := private.current_company_id();
  _normalised text := upper(trim(coalesce(_code,'')));
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF _company IS NULL THEN
    RAISE EXCEPTION 'No company context for this action';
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

  INSERT INTO public.fx_currencies (company_id, code, name, active, sort_order)
  VALUES (_company, _normalised, trim(_name), coalesce(_active, true), coalesce(_sort_order, 100))
  ON CONFLICT (company_id, code) DO UPDATE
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
  _company uuid := private.current_company_id();
  _normalised text := upper(trim(coalesce(_code,'')));
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF _company IS NULL THEN
    RAISE EXCEPTION 'No company context for this action';
  END IF;
  IF NOT private.can_manage_currencies() THEN
    RAISE EXCEPTION 'Forbidden: your profile cannot change currencies';
  END IF;
  IF EXISTS (
       SELECT 1 FROM public.fx_rates r
       WHERE r.company_id = _company AND r.currency = _normalised
     )
     OR EXISTS (
       SELECT 1 FROM public.fx_transactions t
       WHERE t.company_id = _company AND t.currency = _normalised
     ) THEN
    RAISE EXCEPTION 'This currency has rates or trades. Deactivate it instead of deleting it';
  END IF;

  DELETE FROM public.fx_currencies WHERE company_id = _company AND code = _normalised;
END;
$$;

REVOKE ALL ON FUNCTION public.delete_fx_currency(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_fx_currency(text) TO authenticated;

COMMIT;
