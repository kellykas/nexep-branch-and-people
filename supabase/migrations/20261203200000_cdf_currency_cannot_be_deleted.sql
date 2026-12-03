-- The Congolese franc belongs to every company, not to the admin's currency list.
--
-- Each network holds a CDF mobile money float and a CDF cash float, and
-- private.ensure_cdf_currency seeds the fx_currencies row that puts CDF in the
-- Add float picker. Deleting that row left the float accounts behind and dropped
-- CDF from every currency picker until a CDF funding happened to recreate it, so
-- delete_fx_currency now refuses it: deactivating is the way to take a currency
-- out of circulation, and CDF is not one of them.

BEGIN;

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
  IF _normalised = 'CDF' THEN
    RAISE EXCEPTION 'The Congolese franc is always available for the floats. It cannot be deleted';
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
