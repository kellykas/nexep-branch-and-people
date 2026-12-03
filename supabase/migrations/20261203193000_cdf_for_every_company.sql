-- Every company has the Congolese franc, from the moment it is created.
--
-- The float model gives each network a CDF float, but CDF existed as a currency
-- only where a migration happened to seed it: the float migrations inserted it
-- for the companies that existed then, and fund_momo_float inserted it lazily on
-- the first CDF funding. A company created afterwards got its CDF floats and no
-- fx_currencies row, so CDF never appeared in the Add float picker.
--
-- private.ensure_cdf_currency is now the one place that seeds CDF. A deferred
-- trigger runs it for every new company, which also catches the settings row
-- provisioning writes after the company, and the loop below backfills the
-- companies that already exist.

BEGIN;

CREATE OR REPLACE FUNCTION private.ensure_cdf_currency(_company uuid)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF _company IS NULL THEN
    RETURN;
  END IF;

  INSERT INTO public.fx_currencies (company_id, code, name, active, sort_order)
  VALUES (_company, 'CDF', 'Congolese Franc', true, 50)
  ON CONFLICT (company_id, code) DO NOTHING;

  -- The settings list mirrors the currencies the app offers, and the table caps
  -- it at twelve, so only append into a list that has room.
  UPDATE public.company_settings
     SET currency_codes = array_append(currency_codes, 'CDF')
   WHERE company_id = _company
     AND NOT currency_codes @> ARRAY['CDF']
     AND cardinality(currency_codes) < 12;
END;
$$;

-- Backfill: the companies that predate this migration.
DO $$
DECLARE
  _company uuid;
BEGIN
  FOR _company IN SELECT c.id FROM public.companies c LOOP
    PERFORM private.ensure_cdf_currency(_company);
  END LOOP;
END;
$$;

-- New companies. Deferred so provisioning has finished writing its defaults
-- (it seeds the currency list without CDF) before the list is topped up.
CREATE OR REPLACE FUNCTION private.seed_company_cdf()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM private.ensure_cdf_currency(NEW.id);
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS companies_seed_cdf ON public.companies;
CREATE CONSTRAINT TRIGGER companies_seed_cdf
  AFTER INSERT ON public.companies
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION private.seed_company_cdf();

-- Funding keeps its guard for a currency the company does not have, but the CDF
-- branch now goes through the one seed instead of carrying its own copy.
CREATE OR REPLACE FUNCTION public.fund_momo_float(
  _network text,
  _currency text,
  _amount numeric(20,2),
  _source text,
  _branch_id uuid,
  _note text DEFAULT '',
  _idempotency_key text DEFAULT NULL,
  _float_type text DEFAULT 'mobile_money'
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _uid uuid := auth.uid();
  _company uuid;
  _float_code text;
  _counter text;
  _entry_id uuid;
  _description text;
  _rate numeric(18,6);
  _foreign numeric(20,2);
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  SELECT p.company_id INTO _company
    FROM public.profiles p
   WHERE p.id = _uid AND p.active;
  IF _company IS NULL THEN
    RAISE EXCEPTION 'Staff profile not found or inactive';
  END IF;
  IF NOT private.is_staff_admin() THEN
    RAISE EXCEPTION 'Forbidden: only the company owner can add float';
  END IF;

  IF _float_type IS NULL OR _float_type NOT IN ('mobile_money', 'cash') THEN
    RAISE EXCEPTION 'Choose the float to add to: mobile money or cash';
  END IF;
  IF _currency IS NULL OR _currency !~ '^[A-Z]{3}$' THEN
    RAISE EXCEPTION 'Unknown currency';
  END IF;
  IF _amount IS NULL OR _amount <= 0 THEN
    RAISE EXCEPTION 'Amount must be greater than zero';
  END IF;
  IF _source IS NULL OR _source NOT IN ('cash', 'bank') THEN
    RAISE EXCEPTION 'Choose where the money comes from: cash or bank';
  END IF;
  IF length(coalesce(_note, '')) > 200 THEN
    RAISE EXCEPTION 'Keep the note under 200 characters';
  END IF;
  IF _network IS NULL
     OR NOT EXISTS (SELECT 1 FROM public.momo_networks n
                     WHERE n.code = _network AND n.company_id = _company AND n.active) THEN
    RAISE EXCEPTION 'Unknown or inactive mobile money network';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.branches b
                  WHERE b.id = _branch_id AND b.company_id = _company AND b.active) THEN
    RAISE EXCEPTION 'Invalid or inactive branch';
  END IF;

  -- A currency has to exist for the company before a float can hold it.
  IF _currency <> 'UGX'
     AND NOT EXISTS (SELECT 1 FROM public.fx_currencies f
                      WHERE f.company_id = _company AND f.code = _currency) THEN
    IF _currency = 'CDF' THEN
      PERFORM private.ensure_cdf_currency(_company);
    ELSE
      RAISE EXCEPTION 'That currency is not set up for this company';
    END IF;
  END IF;

  -- Replaying the same request must not add the money twice.
  IF _idempotency_key IS NOT NULL THEN
    SELECT je.id INTO _entry_id
      FROM public.journal_entries je
     WHERE je.company_id = _company AND je.idempotency_key = _idempotency_key;
    IF _entry_id IS NOT NULL THEN
      RETURN _entry_id;
    END IF;
  END IF;

  -- The ledger is UGX. A foreign float holds the UGX value of the money it was
  -- funded with, at the published buy rate, so funding 100 USD posts what the
  -- rate says those dollars are worth, not 100 shillings.
  _foreign := _amount;
  IF _currency <> 'UGX' THEN
    SELECT r.buy_rate INTO _rate
      FROM public.fx_rates r
     WHERE r.company_id = _company
       AND r.currency = _currency
       AND r.effective_from <= current_date
     ORDER BY r.effective_from DESC, r.created_at DESC
     LIMIT 1;
    IF _rate IS NULL THEN
      RAISE EXCEPTION 'No published rate for %', _currency;
    END IF;
    _amount := round(_foreign * _rate, 0);
  END IF;

  _float_code := private.network_float_account(_network, _float_type, _currency);
  IF _float_code IS NULL THEN
    RAISE EXCEPTION 'No % float for % in %', _float_type, _network, _currency;
  END IF;
  _counter := CASE _source WHEN 'cash' THEN '1000' ELSE '1100' END;

  _description := format('%s float added to %s%s from %s%s',
    CASE _float_type WHEN 'cash' THEN 'Cash' ELSE 'Mobile money' END,
    upper(_network),
    CASE WHEN _currency = 'UGX' THEN ''
         ELSE ' ' || _foreign || ' ' || _currency END,
    CASE _source WHEN 'cash' THEN 'cash' ELSE 'the bank account' END,
    CASE WHEN coalesce(trim(_note), '') = '' THEN '' ELSE ' — ' || trim(_note) END);

  _entry_id := private.post_journal_entry_core(
    current_date, _description, 'momo_float_funding', _branch_id,
    jsonb_build_array(
      jsonb_build_object('account_code', _float_code, 'side', 'debit',
        'amount', to_char(_amount, 'FM999999999999990.00'), 'memo', 'Float funded'),
      jsonb_build_object('account_code', _counter, 'side', 'credit',
        'amount', to_char(_amount, 'FM999999999999990.00'),
        'memo', CASE _float_type WHEN 'cash' THEN 'Money into cash float'
                                  ELSE 'Money into mobile money float' END)
    ), _idempotency_key, NULL);

  RETURN _entry_id;
EXCEPTION
  WHEN unique_violation THEN
    IF _idempotency_key IS NOT NULL THEN
      SELECT je.id INTO _entry_id
        FROM public.journal_entries je
       WHERE je.company_id = _company AND je.idempotency_key = _idempotency_key;
      IF _entry_id IS NOT NULL THEN
        RETURN _entry_id;
      END IF;
    END IF;
    RAISE;
END;
$$;

REVOKE ALL ON FUNCTION public.fund_momo_float(text,text,numeric,text,uuid,text,text,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fund_momo_float(text,text,numeric,text,uuid,text,text,text) TO authenticated;

COMMIT;
