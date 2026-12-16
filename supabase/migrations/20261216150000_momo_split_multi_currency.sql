-- Record a split mobile money withdrawal in two or more currencies as ONE
-- transaction.
--
-- Before this migration a split withdrawal created two momo_transactions rows
-- and two journal entries. Now it creates one momo_transactions row and one
-- journal entry:
--   * the row keeps the total USD value in amount and the single commission;
--   * split_lines stores each currency leg: currency, amount, rate, usd_value
--     and the float account that was debited;
--   * the journal entry debits every float for its USD value, credits cash
--     (1000) for the total minus commission, and credits commission (4100)
--     once.
--
-- The old two-currency RPC stays as a wrapper so existing callers and tests
-- keep working.

BEGIN;

-- 1. Store the currency legs on the single transaction row -------------------

ALTER TABLE public.momo_transactions
  ADD COLUMN IF NOT EXISTS split_lines jsonb;

ALTER TABLE public.momo_transactions
  DROP CONSTRAINT IF EXISTS momo_transactions_split_lines_valid,
  ADD CONSTRAINT momo_transactions_split_lines_valid CHECK (
    split_lines IS NULL OR (
      jsonb_typeof(split_lines) = 'array'
      AND jsonb_array_length(split_lines) >= 2
      AND type = 'withdrawal'
      AND currency = 'USD'
      AND foreign_amount IS NULL
      AND rate IS NULL
    )
  );

-- 2. Record a split withdrawal in two or more currencies ---------------------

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
       WHERE r.currency = _currency AND r.effective_from <= _date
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

-- 3. Keep the old two-currency RPC as a wrapper ------------------------------

CREATE OR REPLACE FUNCTION public.record_momo_withdrawal_split(
  _network text,
  _branch_id uuid,
  _ugx_amount numeric,
  _commission numeric,
  _foreign_currency text,
  _foreign_amount numeric,
  _customer_id uuid DEFAULT NULL,
  _customer_ref text DEFAULT '',
  _network_ref text DEFAULT '',
  _notes text DEFAULT '',
  _entry_date date DEFAULT NULL,
  _idempotency_key text DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _id uuid;
  _lines jsonb;
BEGIN
  IF _foreign_currency IS NULL OR _foreign_currency !~ '^[A-Z]{3}$' OR _foreign_currency = 'USD' THEN
    RAISE EXCEPTION 'Choose a foreign currency for the split';
  END IF;
  IF _foreign_amount IS NULL OR _foreign_amount <= 0 THEN
    RAISE EXCEPTION 'Foreign amount must be greater than zero';
  END IF;
  IF _ugx_amount IS NULL OR _ugx_amount <= 0 THEN
    RAISE EXCEPTION 'USD amount must be greater than zero';
  END IF;

  _lines := jsonb_build_array(
    jsonb_build_object('currency', 'USD', 'amount', _ugx_amount),
    jsonb_build_object('currency', _foreign_currency, 'amount', _foreign_amount)
  );

  _id := public.record_momo_withdrawal_split_lines(
    _network, _branch_id, _lines, _commission, _customer_id, _customer_ref,
    _network_ref, _notes, _entry_date, _idempotency_key);

  RETURN jsonb_build_object('id', _id, 'ugx', _id, 'foreign', _id);
END;
$$;

REVOKE ALL ON FUNCTION public.record_momo_withdrawal_split(
  text, uuid, numeric, numeric, text, numeric, uuid, text, text, text, date, text
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_momo_withdrawal_split(
  text, uuid, numeric, numeric, text, numeric, uuid, text, text, text, date, text
) TO authenticated;

-- 4. Staff float positions expand each split leg -----------------------------

CREATE OR REPLACE VIEW public.momo_staff_float_positions WITH (security_invoker = true) AS
WITH given AS (
  SELECT f.user_id,
         f.network,
         f.currency,
         sum(f.amount)::numeric(20,2) AS allocated,
         min(f.created_at) AS first_at
    FROM public.momo_staff_floats f
   GROUP BY f.user_id, f.network, f.currency
)
SELECT g.user_id,
       g.network,
       g.currency,
       g.allocated,
       COALESCE(sum(
         CASE
           WHEN m.type = 'deposit' THEN -v.value
           ELSE v.value
         END), 0::numeric)::numeric(20,2) AS movement,
       (g.allocated + COALESCE(sum(
         CASE
           WHEN m.type = 'deposit' THEN -v.value
           ELSE v.value
         END), 0::numeric))::numeric(20,2) AS remaining
  FROM given g
  LEFT JOIN public.momo_transactions m
    ON m.created_by = g.user_id
   AND m.network = g.network
   AND m.created_at >= g.first_at
   AND NOT EXISTS (SELECT 1 FROM public.momo_reversals r WHERE r.momo_id = m.id)
  LEFT JOIN LATERAL (
    SELECT CASE
      WHEN m.split_lines IS NOT NULL THEN (
        SELECT sum((line->>'amount')::numeric)
          FROM jsonb_array_elements(m.split_lines) line
         WHERE line->>'currency' = g.currency
      )
      WHEN m.currency = g.currency THEN
        CASE WHEN m.currency = 'USD' THEN m.amount ELSE m.foreign_amount END
      ELSE NULL
    END AS value
  ) v ON true
 GROUP BY g.user_id, g.network, g.currency, g.allocated;

-- 5. Public receipt includes the split legs ----------------------------------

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
      JOIN public.branches b ON b.id = f.branch_id AND b.company_id = f.company_id
      LEFT JOIN public.profiles p ON p.id = f.created_by AND p.company_id = f.company_id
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
        'splitLines', m.split_lines,
        'customer', COALESCE(c.name, NULLIF(m.customer_ref, ''), 'Walk-in'),
        'networkRef', m.network_ref,
        'notes', m.notes,
        'entryDate', m.entry_date,
        'branchName', b.name,
        'servedBy', COALESCE(p.display_name, '')
      )
      FROM public.momo_transactions m
      JOIN public.branches b ON b.id = m.branch_id AND b.company_id = m.company_id
      LEFT JOIN public.momo_networks n ON n.company_id = m.company_id AND n.code = m.network
      LEFT JOIN public.customers c ON c.id = m.customer_id AND c.company_id = m.company_id
      LEFT JOIN public.profiles p ON p.id = m.created_by AND p.company_id = m.company_id
      WHERE m.id = _id
    )
    ELSE NULL
  END;
$$;

REVOKE ALL ON FUNCTION public.get_public_receipt(text, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_public_receipt(text, uuid) TO anon, authenticated;

-- 6. A split withdrawal cannot be corrected in place -------------------------
-- Correcting would reverse the split entry and repost a single-currency row,
-- losing the other legs. Reverse it and record a new split instead.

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
  IF _momo.split_lines IS NOT NULL THEN
    RAISE EXCEPTION 'Split withdrawals cannot be corrected; reverse and record a new one';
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

COMMIT;
