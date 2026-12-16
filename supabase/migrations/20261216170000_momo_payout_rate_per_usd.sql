-- A converted mobile money payout rate is quoted in payout currency units per
-- 1 USD (for example 4235 UGX per USD), the direction admins see in the market,
-- and the payout is the net USD (amount minus commission) times that rate.
-- Replaces the record/correct functions from 20261216153000_momo_payout_conversion,
-- which divided by a USD-per-payout-currency rate. Signatures are unchanged.

BEGIN;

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
  _foreign_amount numeric DEFAULT NULL,
  _payout_network text DEFAULT NULL,
  _payout_currency text DEFAULT NULL,
  _payout_rate numeric DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _uid uuid := auth.uid();
  _date date := coalesce(_entry_date, current_date);
  _company uuid;
  _existing uuid;
  _entry_id uuid;
  _momo_id uuid;
  _float_code text;
  _cash_code text;
  _rate numeric(18,6);
  _description text;
  _payout numeric(20,2);
  _pay_amount numeric(20,2);
  _payout_decimals int;
  _cash_memo text := 'Cash float paid out';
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
  _company := private.resolve_company(_branch_id);
  IF _idempotency_key IS NOT NULL THEN
    SELECT id INTO _existing
      FROM public.momo_transactions
     WHERE idempotency_key = _idempotency_key
       AND company_id = _company;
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
  IF NOT EXISTS (
    SELECT 1 FROM public.branches b
     WHERE b.id = _branch_id AND b.company_id = _company AND b.active
  ) THEN
    RAISE EXCEPTION 'Invalid or inactive branch';
  END IF;
  IF NOT (private.is_staff_admin() OR private.has_role(_uid,'general_manager')
          OR EXISTS (SELECT 1 FROM public.branch_assignments a WHERE a.branch_id = _branch_id AND a.user_id = _uid)) THEN
    RAISE EXCEPTION 'Not assigned to this branch';
  END IF;
  IF _customer_id IS NOT NULL
     AND NOT EXISTS (
       SELECT 1 FROM public.customers c WHERE c.id = _customer_id AND c.company_id = _company
     ) THEN
    RAISE EXCEPTION 'Unknown customer';
  END IF;
  IF _network IS NULL OR _network !~ '^[a-z0-9_]{2,20}$' THEN
    RAISE EXCEPTION 'Unknown mobile money network';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.momo_networks n
     WHERE n.company_id = _company AND n.code = _network AND n.active
  ) THEN
    RAISE EXCEPTION 'Unknown or inactive mobile money network';
  END IF;

  -- A converted payout pays the customer in another currency at the rate the
  -- admin typed. Paying in the withdrawal currency is the normal path.
  _payout_network := nullif(lower(trim(coalesce(_payout_network, ''))), '');
  _payout_currency := nullif(upper(trim(coalesce(_payout_currency, ''))), '');
  IF _payout_currency = _currency THEN
    _payout_network := NULL;
    _payout_currency := NULL;
    _payout_rate := NULL;
  END IF;
  IF _payout_currency IS NULL THEN
    IF _payout_rate IS NOT NULL OR _payout_network IS NOT NULL THEN
      RAISE EXCEPTION 'Choose a payout currency';
    END IF;
  ELSE
    IF _type <> 'withdrawal' THEN
      RAISE EXCEPTION 'Converted payout is only available for withdrawals';
    END IF;
    IF _currency <> 'USD' THEN
      RAISE EXCEPTION 'Converted payout is only available for USD withdrawals';
    END IF;
    IF _payout_rate IS NULL OR _payout_rate <= 0 OR _payout_rate >= 1000000 THEN
      RAISE EXCEPTION 'Enter a payout rate greater than zero';
    END IF;
    _payout_rate := round(_payout_rate, 6);
    IF _payout_rate <= 0 THEN
      RAISE EXCEPTION 'Enter a payout rate greater than zero';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.fx_currencies fc
       WHERE fc.company_id = _company AND fc.code = _payout_currency AND fc.active
    ) THEN
      RAISE EXCEPTION 'Unknown or inactive payout currency';
    END IF;
    IF _payout_network IS NULL THEN
      _payout_network := _network;
    END IF;
    IF _payout_network !~ '^[a-z0-9_]{2,20}$' THEN
      RAISE EXCEPTION 'Unknown mobile money network';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.momo_networks n
       WHERE n.company_id = _company AND n.code = _payout_network AND n.active
    ) THEN
      RAISE EXCEPTION 'Unknown or inactive mobile money network';
    END IF;
    _payout_decimals := CASE WHEN _payout_currency = 'UGX' THEN 0 ELSE 2 END;
    _pay_amount := round((_amount - _commission) * _payout_rate, _payout_decimals);
    IF _pay_amount <= 0 THEN
      RAISE EXCEPTION 'Payout amount must be greater than zero';
    END IF;
  END IF;

  -- The network and currency decide which float holds the money.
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

  _description := format('MoMo %s %s of %s%s%s%s',
    _type, upper(_network), to_char(_amount, 'FM999,999,999,990.00'),
    CASE WHEN _currency = 'USD' THEN '' ELSE format(' (%s %s)', _currency, _foreign_amount) END,
    CASE WHEN _payout_currency IS NULL THEN ''
         ELSE format(' pays %s %s at %s %s per USD',
                     _payout_currency,
                     to_char(_pay_amount, 'FM999,999,999,999,990.00'),
                     _payout_rate::text, _payout_currency) END,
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
    IF _payout_currency IS NULL THEN
      -- Normal withdrawal: the same network's cash float pays the customer.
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
    ELSE
      -- Converted payout: the payout network's cash float for the payout
      -- currency pays the customer. Its USD book value is the net USD paid out.
      SELECT f.float_account_code INTO _cash_code
        FROM public.momo_network_floats f
       WHERE f.company_id = _company
         AND f.network = _payout_network
         AND f.float_type = 'cash'
         AND f.currency = _payout_currency;
      IF _cash_code IS NULL THEN
        PERFORM private.ensure_momo_network_floats(_company, _payout_network);
        SELECT f.float_account_code INTO _cash_code
          FROM public.momo_network_floats f
         WHERE f.company_id = _company
           AND f.network = _payout_network
           AND f.float_type = 'cash'
           AND f.currency = _payout_currency;
      END IF;
      _cash_memo := format('Cash float paid out (%s %s)',
        _payout_currency, to_char(_pay_amount, 'FM999,999,999,999,990.00'));
    END IF;
    IF _cash_code IS NULL THEN
      RAISE EXCEPTION 'No cash float for % in %',
        coalesce(_payout_network, _network), coalesce(_payout_currency, _currency);
    END IF;
    _lines := jsonb_build_array(
      jsonb_build_object('account_code',_float_code,'side','debit',
        'amount', to_char(_amount, 'FM999999999999990.00'), 'memo','MoMo float received'),
      jsonb_build_object('account_code',_cash_code,'side','credit',
        'amount', to_char(_payout, 'FM999999999999990.00'), 'memo',_cash_memo)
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
     currency, foreign_amount, rate,
     payout_network, payout_currency, payout_amount, payout_rate, company_id)
  VALUES
    (_network, _type, _amount, _commission, _branch_id, _customer_id, trim(coalesce(_customer_ref,'')),
     trim(coalesce(_network_ref,'')), trim(coalesce(_notes,'')), _date, _entry_id,
     _idempotency_key, _uid,
     _currency, CASE WHEN _currency = 'USD' THEN NULL ELSE _foreign_amount END,
     CASE WHEN _currency = 'USD' THEN NULL ELSE _rate END,
     CASE WHEN _payout_currency IS NULL THEN NULL ELSE _payout_network END,
     _payout_currency, _pay_amount, _payout_rate,
     _company)
  RETURNING id INTO _momo_id;

  RETURN _momo_id;
EXCEPTION
  WHEN unique_violation THEN
    IF _idempotency_key IS NOT NULL THEN
      SELECT id INTO _existing
        FROM public.momo_transactions
       WHERE idempotency_key = _idempotency_key
         AND company_id = _company;
      IF _existing IS NOT NULL THEN
        RETURN _existing;
      END IF;
    END IF;
    RAISE;
END;
$$;

REVOKE ALL ON FUNCTION public.record_momo_transaction(
  text, text, numeric, numeric, uuid, uuid, text, text, text, date, text, text, numeric,
  text, text, numeric
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_momo_transaction(
  text, text, numeric, numeric, uuid, uuid, text, text, text, date, text, text, numeric,
  text, text, numeric
) TO authenticated;

-- 3. Corrections carry the payout through -------------------------------------

DROP FUNCTION IF EXISTS public.correct_momo_transaction(
  uuid, text, text, numeric, numeric, uuid, uuid, text, text, text, date, text, text, numeric, text
);

CREATE OR REPLACE FUNCTION public.correct_momo_transaction(
  _momo_id uuid,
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
  _foreign_amount numeric DEFAULT NULL,
  _reason text DEFAULT NULL,
  _payout_network text DEFAULT NULL,
  _payout_currency text DEFAULT NULL,
  _payout_rate numeric DEFAULT NULL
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
  IF _momo.split_lines IS NOT NULL THEN
    RAISE EXCEPTION 'Split withdrawals cannot be corrected; reverse and record a new one';
  END IF;

  -- Cancel the original first, then post the replacement. Both calls run inside
  -- this function's transaction: a rejected correction rolls back the reversal.
  PERFORM public.reverse_momo_transaction(_momo_id, _reason_text);

  _new_id := public.record_momo_transaction(
    _network, _type, _amount, _commission, _branch_id, _customer_id, _customer_ref,
    _network_ref, _notes, _entry_date, _idempotency_key, _currency, _foreign_amount,
    _payout_network, _payout_currency, _payout_rate);

  UPDATE public.momo_reversals
     SET replacement_id = _new_id
   WHERE momo_id = _momo_id;

  RETURN _new_id;
END;
$$;

REVOKE ALL ON FUNCTION public.correct_momo_transaction(
  uuid, text, text, numeric, numeric, uuid, uuid, text, text, text, date, text, text, numeric, text,
  text, text, numeric
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.correct_momo_transaction(
  uuid, text, text, numeric, numeric, uuid, uuid, text, text, text, date, text, text, numeric, text,
  text, text, numeric
) TO authenticated;

COMMIT;
