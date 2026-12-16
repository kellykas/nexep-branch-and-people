-- A mobile money withdrawal pays the customer out of the network's CASH
-- float, not out of cash on hand (1000).
--
-- Before this migration every withdrawal credited 1000 for the payout, so the
-- network's cash floats (1210/1220/1230 for Airtel, 1270/1280/1290 for M-Pesa,
-- and the matching accounts of every other network) never moved. Now:
--
--   * a withdrawal debits the network's mobile money float for the amount,
--     credits the network's cash float in the withdrawal currency for the
--     payout (amount minus commission), and credits commission income (4100);
--   * a split withdrawal credits each leg's cash float for its USD value, with
--     the single commission taken off the first line (and off the next lines
--     if the first line is smaller than the commission);
--   * deposits are unchanged: they debit 1000 and credit the mobile money
--     float, and a cash float is still funded through Add float.
--
-- Reversal and correction mirror the original journal lines, so they follow
-- the new posting automatically. Entries posted before this migration keep
-- their original lines.

BEGIN;

-- 1. Single (or single-currency) withdrawal ----------------------------------

CREATE OR REPLACE FUNCTION public.record_momo_transaction(
  _network text,
  _type text,
  _amount numeric,
  _commission numeric,
  _branch_id uuid,
  _customer_id uuid DEFAULT NULL,
  _customer_ref text DEFAULT '',
  _network_ref text DEFAULT '',
  _notes text DEFAULT '',
  _entry_date date DEFAULT NULL,
  _idempotency_key text DEFAULT NULL,
  _currency text DEFAULT 'USD',
  _foreign_amount numeric DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _uid uuid := auth.uid();
  _date date := coalesce(_entry_date, current_date);
  _existing uuid;
  _entry_id uuid;
  _momo_id uuid;
  _float_code text;
  _cash_code text;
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
  IF _currency <> 'USD' THEN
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
    -- The ledger is USD: the foreign amount is valued at the published buy rate.
    -- Rounded to cents, as the forex ledger rounds USD values.
    _amount := round(_foreign_amount * _rate, 2);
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
    CASE WHEN _currency = 'USD' THEN '' ELSE format(' (%s %s)', _currency, _foreign_amount) END,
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
    -- The customer is paid out of the network's cash float for this currency,
    -- so the cash float goes down by what was paid out.
    _cash_code := private.network_float_account(_network, 'cash', _currency);
    IF _cash_code IS NULL THEN
      RAISE EXCEPTION 'No cash float for % in %', _network, _currency;
    END IF;
    _lines := jsonb_build_array(
      jsonb_build_object('account_code',_float_code,'side','debit',
        'amount', to_char(_amount, 'FM999999999999990.00'), 'memo','MoMo float received'),
      jsonb_build_object('account_code',_cash_code,'side','credit',
        'amount', to_char(_payout, 'FM999999999999990.00'), 'memo','Cash float paid out')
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
     _currency, CASE WHEN _currency = 'USD' THEN NULL ELSE _foreign_amount END,
     CASE WHEN _currency = 'USD' THEN NULL ELSE _rate END)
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

REVOKE ALL ON FUNCTION public.record_momo_transaction(
  text, text, numeric, numeric, uuid, uuid, text, text, text, date, text, text, numeric
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_momo_transaction(
  text, text, numeric, numeric, uuid, uuid, text, text, text, date, text, text, numeric
) TO authenticated;

-- 2. Split withdrawal in two or more currencies ------------------------------

CREATE OR REPLACE FUNCTION public.record_momo_withdrawal_split_lines(
  _network text,
  _branch_id uuid,
  _lines jsonb,
  _commission numeric,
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
  _company uuid;
  _date date := coalesce(_entry_date, current_date);
  _existing uuid;
  _entry_id uuid;
  _momo_id uuid;
  _line jsonb;
  _currency text;
  _amount numeric(20,2);
  _rate numeric(18,6);
  _usd numeric(20,2);
  _total numeric(20,2) := 0;
  _remaining numeric(20,2);
  _line_usd numeric(20,2);
  _absorb numeric(20,2);
  _credit numeric(20,2);
  _float_code text;
  _cash_code text;
  _seen text[] := ARRAY[]::text[];
  _split_lines jsonb := '[]'::jsonb;
  _cash_legs jsonb := '[]'::jsonb;
  _journal_lines jsonb := '[]'::jsonb;
  _summary text := '';
  _description text;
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

  _company := private.resolve_company(_branch_id);

  IF _idempotency_key IS NOT NULL THEN
    SELECT id INTO _existing
      FROM public.momo_transactions
     WHERE company_id = _company AND idempotency_key = _idempotency_key;
    IF _existing IS NOT NULL THEN
      RETURN _existing;
    END IF;
  END IF;

  IF _lines IS NULL OR jsonb_typeof(_lines) <> 'array' OR jsonb_array_length(_lines) < 2 THEN
    RAISE EXCEPTION 'A split withdrawal needs at least two currencies';
  END IF;
  IF _commission IS NULL OR _commission < 0 THEN
    RAISE EXCEPTION 'Commission cannot be negative';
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
     AND NOT EXISTS (SELECT 1 FROM public.customers c WHERE c.id = _customer_id AND c.company_id = _company) THEN
    RAISE EXCEPTION 'Unknown customer';
  END IF;
  IF _network IS NULL OR _network !~ '^[a-z0-9_]{2,20}$' THEN
    RAISE EXCEPTION 'Unknown mobile money network';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.momo_networks n WHERE n.code = _network AND n.company_id = _company AND n.active) THEN
    RAISE EXCEPTION 'Unknown or inactive mobile money network';
  END IF;

  FOR _line IN SELECT * FROM jsonb_array_elements(_lines) LOOP
    IF jsonb_typeof(_line) <> 'object' THEN
      RAISE EXCEPTION 'Each split line must be an object';
    END IF;

    _currency := upper(trim(coalesce(_line->>'currency', '')));
    IF _currency !~ '^[A-Z]{3}$' THEN
      RAISE EXCEPTION 'Unknown currency in split withdrawal';
    END IF;
    IF _currency = ANY(_seen) THEN
      RAISE EXCEPTION 'Each currency can appear only once in a split withdrawal';
    END IF;
    _seen := array_append(_seen, _currency);

    _amount := (_line->>'amount')::numeric(20,2);
    IF _amount IS NULL OR _amount <= 0 THEN
      RAISE EXCEPTION 'Each split amount must be greater than zero';
    END IF;

    IF _currency = 'USD' THEN
      _rate := NULL;
      _usd := round(_amount, 2);
    ELSE
      SELECT r.buy_rate INTO _rate
        FROM public.fx_rates r
       WHERE r.company_id = _company AND r.currency = _currency AND r.effective_from <= _date
       ORDER BY r.effective_from DESC, r.created_at DESC
       LIMIT 1;
      IF _rate IS NULL THEN
        RAISE EXCEPTION 'No published rate for %', _currency;
      END IF;
      _usd := round(_amount * _rate, 2);
    END IF;
    IF _usd IS NULL OR _usd <= 0 THEN
      RAISE EXCEPTION 'Each split line must have a value greater than zero';
    END IF;

    SELECT f.float_account_code INTO _float_code
      FROM public.momo_network_floats f
     WHERE f.company_id = _company
       AND f.network = _network
       AND f.float_type = 'mobile_money'
       AND f.currency = _currency;
    IF _float_code IS NULL THEN
      PERFORM private.ensure_momo_network_floats(_company, _network);
      SELECT f.float_account_code INTO _float_code
        FROM public.momo_network_floats f
       WHERE f.company_id = _company
         AND f.network = _network
         AND f.float_type = 'mobile_money'
         AND f.currency = _currency;
    END IF;
    IF _float_code IS NULL THEN
      RAISE EXCEPTION 'No float account for % in %', _network, _currency;
    END IF;

    -- The customer is paid in this currency out of the network's cash float
    -- for it, so each leg's cash float goes down by what it pays out.
    SELECT f.float_account_code INTO _cash_code
      FROM public.momo_network_floats f
     WHERE f.company_id = _company
       AND f.network = _network
       AND f.float_type = 'cash'
       AND f.currency = _currency;
    IF _cash_code IS NULL THEN
      PERFORM private.ensure_momo_network_floats(_company, _network);
      SELECT f.float_account_code INTO _cash_code
        FROM public.momo_network_floats f
       WHERE f.company_id = _company
         AND f.network = _network
         AND f.float_type = 'cash'
         AND f.currency = _currency;
    END IF;
    IF _cash_code IS NULL THEN
      RAISE EXCEPTION 'No cash float for % in %', _network, _currency;
    END IF;

    _total := _total + _usd;
    _summary := concat_ws(' + ', _summary,
      format('%s %s', _currency, to_char(_amount, 'FM999,999,999,990.00')));
    _split_lines := _split_lines || jsonb_build_array(jsonb_build_object(
      'currency', _currency,
      'amount', _amount,
      'rate', _rate,
      'usd_value', _usd,
      'float_account_code', _float_code
    ));
    _cash_legs := _cash_legs || jsonb_build_array(jsonb_build_object(
      'currency', _currency,
      'usd_value', _usd,
      'cash_float_account_code', _cash_code
    ));
    _journal_lines := _journal_lines || jsonb_build_array(jsonb_build_object(
      'account_code', _float_code,
      'side', 'debit',
      'amount', to_char(_usd, 'FM999999999999990.00'),
      'memo', format('MoMo float received (%s %s)', _currency, to_char(_amount, 'FM999999999999990.00'))
    ));
  END LOOP;

  IF _total <= 0 THEN
    RAISE EXCEPTION 'Amount must be greater than zero';
  END IF;
  IF _commission >= _total THEN
    RAISE EXCEPTION 'Commission must be less than the withdrawal amount';
  END IF;

  -- The commission comes off the first line; any part it cannot absorb comes
  -- off the next line, so every cash float credit stays positive and the
  -- credits add up to the total minus commission.
  _remaining := _commission;
  FOR _line IN SELECT * FROM jsonb_array_elements(_cash_legs) LOOP
    _line_usd := (_line->>'usd_value')::numeric(20,2);
    _absorb := least(_line_usd, _remaining);
    _credit := _line_usd - _absorb;
    _remaining := _remaining - _absorb;
    IF _credit > 0 THEN
      _journal_lines := _journal_lines || jsonb_build_array(jsonb_build_object(
        'account_code', _line->>'cash_float_account_code',
        'side', 'credit',
        'amount', to_char(_credit, 'FM999999999999990.00'),
        'memo', format('Cash float paid out (%s)', _line->>'currency')
      ));
    END IF;
  END LOOP;
  IF _remaining <> 0 THEN
    RAISE EXCEPTION 'The split withdrawal payout does not balance';
  END IF;
  IF _commission > 0 THEN
    _journal_lines := _journal_lines || jsonb_build_array(jsonb_build_object(
      'account_code', '4100',
      'side', 'credit',
      'amount', to_char(_commission, 'FM999999999999990.00'),
      'memo', 'MoMo commission'
    ));
  END IF;

  _description := format('MoMo withdrawal %s of %s (%s)',
    upper(_network), to_char(_total, 'FM999,999,999,990.00'), _summary);

  _entry_id := private.post_journal_entry_core(
    _date, _description, 'momo_withdrawal', _branch_id, _journal_lines,
    _idempotency_key, NULL);

  INSERT INTO public.momo_transactions
    (company_id, network, type, amount, commission, branch_id, customer_id,
     customer_ref, network_ref, notes, entry_date, journal_entry_id,
     idempotency_key, created_by, currency, foreign_amount, rate, split_lines)
  VALUES
    (_company, _network, 'withdrawal', _total, _commission, _branch_id, _customer_id,
     trim(coalesce(_customer_ref,'')), trim(coalesce(_network_ref,'')), trim(coalesce(_notes,'')),
     _date, _entry_id, _idempotency_key, _uid, 'USD', NULL, NULL, _split_lines)
  RETURNING id INTO _momo_id;

  RETURN _momo_id;
EXCEPTION
  WHEN unique_violation THEN
    IF _idempotency_key IS NOT NULL THEN
      SELECT id INTO _existing
        FROM public.momo_transactions
       WHERE company_id = _company AND idempotency_key = _idempotency_key;
      IF _existing IS NOT NULL THEN
        RETURN _existing;
      END IF;
    END IF;
    RAISE;
END;
$$;

REVOKE ALL ON FUNCTION public.record_momo_withdrawal_split_lines(
  text, uuid, jsonb, numeric, uuid, text, text, text, date, text
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_momo_withdrawal_split_lines(
  text, uuid, jsonb, numeric, uuid, text, text, text, date, text
) TO authenticated;

COMMIT;
