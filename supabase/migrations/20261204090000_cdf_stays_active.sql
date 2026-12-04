-- The Congolese franc stays active.
--
-- The Add float picker lists the company's active currencies, and every network
-- holds a CDF float. Deactivating CDF would drop it from the picker, so
-- save_fx_currency now refuses to deactivate it. Everything else about the
-- function is unchanged.

BEGIN;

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
  IF _normalised = 'CDF' AND NOT coalesce(_active, true) THEN
    RAISE EXCEPTION 'The Congolese franc stays active: every network holds a CDF float';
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

COMMIT;
