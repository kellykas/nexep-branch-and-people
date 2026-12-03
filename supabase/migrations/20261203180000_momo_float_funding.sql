-- Adding float to a wallet, and the Congolese franc as a float currency.
--
-- Floats were only reachable through transactions: a deposit pays out of the
-- float, a withdrawal pays into it. There was no way to put opening money into a
-- wallet, so a network held whatever transactions happened to leave in it. This
-- adds fund_momo_float(), which moves money from cash or the bank account into
-- the float of one network in one currency, and posts it as a normal double-entry
-- journal entry. Every later transaction keeps resolving the same float through
-- private.momo_float_account(), so the balance is one number, not a second
-- running total kept beside the ledger.
--
-- The owner and super admin only: this is a movement of company money, the same
-- narrow permission as correcting a posted transaction.
--
-- CDF (Congolese franc) joins USD and the other traded currencies. UGX needs no
-- row here: it trades on the network's own float account.

BEGIN;

INSERT INTO public.fx_currencies (company_id, code, name, active, sort_order)
SELECT c.id, 'CDF', 'Congolese Franc', true, 50
FROM public.companies c
ON CONFLICT (company_id, code) DO NOTHING;

-- Keep the settings' currency list in step, so the currency appears in the
-- pickers without a second step.
UPDATE public.company_settings
SET currency_codes = array_append(currency_codes, 'CDF')
WHERE NOT (currency_codes @> ARRAY['CDF']);

CREATE OR REPLACE FUNCTION public.fund_momo_float(
  _network text,
  _currency text,
  _amount numeric(20,2),
  _source text,
  _branch_id uuid,
  _note text DEFAULT '',
  _idempotency_key text DEFAULT NULL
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
    RAISE EXCEPTION 'Forbidden: only the company owner can add mobile money float';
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

  -- A currency has to exist for the company before a float can hold it. CDF is
  -- seeded for existing companies above and created here for new ones.
  IF _currency <> 'UGX'
     AND NOT EXISTS (SELECT 1 FROM public.fx_currencies f
                      WHERE f.company_id = _company AND f.code = _currency) THEN
    IF _currency = 'CDF' THEN
      INSERT INTO public.fx_currencies (company_id, code, name, active, sort_order)
      VALUES (_company, 'CDF', 'Congolese Franc', true, 50)
      ON CONFLICT (company_id, code) DO NOTHING;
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
     WHERE r.currency = _currency
       AND r.effective_from <= current_date
     ORDER BY r.effective_from DESC, r.created_at DESC
     LIMIT 1;
    IF _rate IS NULL THEN
      RAISE EXCEPTION 'No published rate for %', _currency;
    END IF;
    _amount := round(_foreign * _rate, 0);
  END IF;

  _float_code := private.momo_float_account(_network, _currency);
  IF _float_code IS NULL THEN
    RAISE EXCEPTION 'No float account for % in %', _network, _currency;
  END IF;
  _counter := CASE _source WHEN 'cash' THEN '1000' ELSE '1100' END;

  _description := format('Float added to %s %s%s from %s%s',
    upper(_network),
    CASE WHEN _currency = 'UGX' THEN '' ELSE _foreign || ' ' END,
    _currency,
    CASE _source WHEN 'cash' THEN 'cash' ELSE 'the bank account' END,
    CASE WHEN coalesce(trim(_note), '') = '' THEN '' ELSE ' — ' || trim(_note) END);

  _entry_id := private.post_journal_entry_core(
    current_date, _description, 'momo_float_funding', _branch_id,
    jsonb_build_array(
      jsonb_build_object('account_code', _float_code, 'side', 'debit',
        'amount', to_char(_amount, 'FM999999999999990.00'), 'memo', 'Float funded'),
      jsonb_build_object('account_code', _counter, 'side', 'credit',
        'amount', to_char(_amount, 'FM999999999999990.00'), 'memo', 'Money into mobile money float')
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

REVOKE ALL ON FUNCTION public.fund_momo_float(text,text,numeric,text,uuid,text,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fund_momo_float(text,text,numeric,text,uuid,text,text) TO authenticated;

COMMIT;
