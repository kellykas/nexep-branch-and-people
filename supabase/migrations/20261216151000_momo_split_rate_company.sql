-- Scope the published rate lookup in record_momo_withdrawal_split_lines() to the
-- transaction's company. fx_rates is company-scoped, so a rate published by
-- another company must not value this company's split withdrawal.

BEGIN;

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
  _payout numeric(20,2);
  _float_code text;
  _seen text[] := ARRAY[]::text[];
  _split_lines jsonb := '[]'::jsonb;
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

  _payout := _total - _commission;
  _journal_lines := _journal_lines || jsonb_build_array(jsonb_build_object(
    'account_code', '1000',
    'side', 'credit',
    'amount', to_char(_payout, 'FM999999999999990.00'),
    'memo', 'Cash paid out'
  ));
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
