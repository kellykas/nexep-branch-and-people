-- Company-scoped posting (stage 2 of 3).
--
-- Stage 1 added company_id and isolation policies, but every posting function
-- runs SECURITY DEFINER, so row-level security does not apply inside it. A
-- function that resolved an account, a branch or a parent row by id or code
-- alone could therefore reach another company's data.
--
-- Two layers close that:
--
--   1. Choice. Posting resolves ONE company up front (private.resolve_company)
--      and every account lookup, idempotency check and inserted row uses it.
--      The mobile money float helpers resolve their accounts inside that same
--      company, so a company can never pick up another company's float account.
--
--   2. Structure. Composite foreign keys tie (company_id, branch_id),
--      (company_id, account_id), (company_id, entry_id), (company_id,
--      customer_id) and (company_id, momo_id) to the parent's own company. If a
--      function ever resolved the wrong row, the write is rejected instead of
--      landing in the wrong company's books. This covers the functions this
--      migration does not rewrite: forex, expenses, income, transfers,
--      corrections, reversals and pending withdrawals all insert rows that
--      reference a branch, an account, a journal entry, a customer or an
--      original transaction.

BEGIN;

-- 1. One company per action -------------------------------------------------

CREATE OR REPLACE FUNCTION private.resolve_company(_branch_id uuid)
RETURNS uuid
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  _caller uuid := private.current_company_id();
  _branch uuid;
BEGIN
  IF _branch_id IS NOT NULL THEN
    SELECT b.company_id INTO _branch
      FROM public.branches b
     WHERE b.id = _branch_id AND b.active;

    IF _branch IS NULL THEN
      RAISE EXCEPTION 'Invalid or inactive branch';
    END IF;
    IF NOT private.is_platform_staff() AND _branch IS DISTINCT FROM _caller THEN
      RAISE EXCEPTION 'Not assigned to this branch';
    END IF;
    RETURN _branch;
  END IF;

  IF _caller IS NULL THEN
    RAISE EXCEPTION 'No company context for this action';
  END IF;
  RETURN _caller;
END;
$$;

REVOKE ALL ON FUNCTION private.resolve_company(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.resolve_company(uuid) TO authenticated, service_role;

-- 2. The ledger core resolves accounts inside one company --------------------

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
  _company uuid;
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

  -- The single company this entry belongs to. Raises if the branch is not the
  -- caller's (unless platform staff), so a foreign branch can never be used.
  _company := private.resolve_company(_branch_id);

  IF _idempotency_key IS NOT NULL THEN
    SELECT id INTO _existing
      FROM public.journal_entries
     WHERE idempotency_key = _idempotency_key
       AND company_id = _company;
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
    IF NOT (private.can_view_all_branches()
            OR EXISTS (SELECT 1 FROM public.branch_assignments a
                        WHERE a.branch_id = _branch_id AND a.user_id = _uid)) THEN
      RAISE EXCEPTION 'Not assigned to this branch';
    END IF;
  END IF;

  IF _reverses_entry_id IS NOT NULL THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.journal_entries e
       WHERE e.id = _reverses_entry_id AND e.company_id = _company
    ) THEN
      RAISE EXCEPTION 'The entry being reversed does not exist';
    END IF;
  END IF;

  _reference := 'JV-' || to_char(_entry_date,'YYYY') || '-'
    || lpad(nextval('public.journal_entry_ref_seq')::text, 6, '0');

  INSERT INTO public.journal_entries
    (company_id, reference, entry_date, description, entry_type, branch_id,
     idempotency_key, reverses_entry_id, created_by)
  VALUES
    (_company, _reference, _entry_date, trim(_description),
     coalesce(nullif(trim(_entry_type),''),'manual'), _branch_id,
     _idempotency_key, _reverses_entry_id, _uid)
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

    -- Only this company's chart of accounts is considered.
    SELECT * INTO _account FROM public.accounts a
     WHERE a.active
       AND a.company_id = _company
       AND (a.code = _line->>'account_code' OR a.id::text = _line->>'account_id');
    IF _account.id IS NULL THEN
      RAISE EXCEPTION 'Line % references an unknown or inactive account', _line_no;
    END IF;

    INSERT INTO public.journal_lines
      (company_id, entry_id, account_id, branch_id, side, amount, memo)
    VALUES
      (_company, _entry_id, _account.id,
       coalesce((_line->>'branch_id')::uuid, _branch_id),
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
      SELECT id INTO _existing
        FROM public.journal_entries
       WHERE idempotency_key = _idempotency_key
         AND company_id = _company;
      IF _existing IS NOT NULL THEN
        RETURN _existing;
      END IF;
    END IF;
    RAISE;
END;
$$;

REVOKE ALL ON FUNCTION private.post_journal_entry_core(date,text,text,uuid,jsonb,text,uuid)
  FROM PUBLIC, anon, authenticated, service_role;

-- 3. Mobile money floats resolve inside the caller's company -----------------

CREATE OR REPLACE FUNCTION private.create_momo_float_account(_name text)
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _company uuid := private.current_company_id();
  _label text := format('Mobile money float — %s', trim(_name));
  _existing text;
  _next integer := 1130;
BEGIN
  IF _company IS NULL THEN
    RAISE EXCEPTION 'No company context for this action';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('findesk.momo_float_account'));

  SELECT a.code INTO _existing
    FROM public.accounts a
   WHERE a.company_id = _company
     AND a.name = _label
     AND a.type = 'asset'
   ORDER BY a.code
   LIMIT 1;
  IF _existing IS NOT NULL THEN
    RETURN _existing;
  END IF;

  WHILE _next < 2000
    AND EXISTS (SELECT 1 FROM public.accounts a
                 WHERE a.company_id = _company AND a.code = _next::text)
  LOOP
    _next := _next + 10;
  END LOOP;
  IF _next >= 2000 THEN
    RAISE EXCEPTION 'No free float account code left. Switch off a wallet you no longer use first';
  END IF;

  INSERT INTO public.accounts (company_id, code, name, type, normal_balance, description, is_system)
  VALUES (_company, _next::text, _label, 'asset', 'debit',
          format('%s float held at branches', trim(_name)), true);

  RETURN _next::text;
END;
$$;

CREATE OR REPLACE FUNCTION private.momo_float_account(_network text, _currency text)
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _company uuid := private.current_company_id();
  _code text;
  _name text;
BEGIN
  IF _company IS NULL THEN
    RAISE EXCEPTION 'No company context for this action';
  END IF;

  IF _currency = 'UGX' THEN
    SELECT n.float_account_code INTO _code
      FROM public.momo_networks n
     WHERE n.code = _network AND n.company_id = _company;
    RETURN _code;
  END IF;

  SELECT f.float_account_code INTO _code
    FROM public.momo_currency_floats f
   WHERE f.network = _network
     AND f.currency = _currency
     AND f.company_id = _company;
  IF _code IS NOT NULL THEN
    RETURN _code;
  END IF;

  SELECT n.name INTO _name
    FROM public.momo_networks n
   WHERE n.code = _network AND n.company_id = _company;
  _code := private.create_momo_float_account(format('%s %s', _name, _currency));

  INSERT INTO public.momo_currency_floats (company_id, network, currency, float_account_code)
  VALUES (_company, _network, _currency, _code)
  ON CONFLICT (company_id, network, currency) DO NOTHING;

  SELECT f.float_account_code INTO _code
    FROM public.momo_currency_floats f
   WHERE f.network = _network
     AND f.currency = _currency
     AND f.company_id = _company;
  RETURN _code;
END;
$$;

REVOKE ALL ON FUNCTION private.create_momo_float_account(text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.momo_float_account(text,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.create_momo_float_account(text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION private.momo_float_account(text,text) TO authenticated, service_role;

-- 4. Structural guarantee ----------------------------------------------------
--
-- Parents first: a (company_id, id) pair must be unique so children can point
-- at it.

DO $$
DECLARE
  _parent text;
  _parents text[] := ARRAY[
    'branches', 'accounts', 'customers', 'journal_entries',
    'momo_transactions', 'fx_transactions', 'profiles', 'service_requests'
  ];
BEGIN
  FOREACH _parent IN ARRAY _parents LOOP
    EXECUTE format('ALTER TABLE public.%I DROP CONSTRAINT IF EXISTS %I',
      _parent, _parent || '_company_id_key');
    EXECUTE format('ALTER TABLE public.%I ADD CONSTRAINT %I UNIQUE (company_id, id)',
      _parent, _parent || '_company_id_key');
  END LOOP;
END $$;

DO $$
DECLARE
  _row record;
BEGIN
  FOR _row IN
    SELECT * FROM (VALUES
      ('branch_assignments', 'branch_id', 'branches'),
      ('customers', 'branch_id', 'branches'),
      ('expenses', 'branch_id', 'branches'),
      ('fx_transactions', 'branch_id', 'branches'),
      ('incomes', 'branch_id', 'branches'),
      ('journal_entries', 'branch_id', 'branches'),
      ('journal_lines', 'branch_id', 'branches'),
      ('momo_pending_withdrawals', 'branch_id', 'branches'),
      ('momo_transactions', 'branch_id', 'branches'),
      ('currency_transfers', 'from_branch_id', 'branches'),
      ('currency_transfers', 'to_branch_id', 'branches'),
      ('journal_lines', 'account_id', 'accounts'),
      ('journal_lines', 'entry_id', 'journal_entries'),
      ('expenses', 'journal_entry_id', 'journal_entries'),
      ('fx_transactions', 'journal_entry_id', 'journal_entries'),
      ('incomes', 'journal_entry_id', 'journal_entries'),
      ('currency_transfers', 'journal_entry_id', 'journal_entries'),
      ('momo_transactions', 'journal_entry_id', 'journal_entries'),
      ('momo_reversals', 'journal_entry_id', 'journal_entries'),
      ('fx_amendments', 'reversal_entry_id', 'journal_entries'),
      ('fx_deletions', 'reversal_entry_id', 'journal_entries'),
      ('momo_reversals', 'momo_id', 'momo_transactions'),
      ('momo_reversals', 'replacement_id', 'momo_transactions'),
      ('momo_pending_withdrawals', 'momo_transaction_id', 'momo_transactions'),
      ('momo_transactions', 'customer_id', 'customers'),
      ('momo_pending_withdrawals', 'customer_id', 'customers'),
      ('fx_amendments', 'fx_id', 'fx_transactions'),
      ('fx_amendments', 'replacement_id', 'fx_transactions'),
      ('fx_deletions', 'fx_id', 'fx_transactions'),
      ('branch_assignments', 'user_id', 'profiles'),
      ('momo_staff_floats', 'user_id', 'profiles'),
      ('service_request_messages', 'author_id', 'profiles'),
      ('service_request_messages', 'request_id', 'service_requests')
    ) AS t(child_table, child_column, parent_table)
  LOOP
    EXECUTE format('ALTER TABLE public.%I DROP CONSTRAINT IF EXISTS %I',
      _row.child_table, _row.child_table || '_' || _row.child_column || '_company_fkey');
    EXECUTE format(
      'ALTER TABLE public.%I ADD CONSTRAINT %I FOREIGN KEY (company_id, %I) REFERENCES public.%I (company_id, id)',
      _row.child_table, _row.child_table || '_' || _row.child_column || '_company_fkey',
      _row.child_column, _row.parent_table);
  END LOOP;
END $$;

COMMIT;
