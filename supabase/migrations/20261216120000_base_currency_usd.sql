-- Switch the base currency from UGX to USD.
--
-- USD becomes the ledger and reporting currency. UGX becomes a tradable
-- foreign currency, like EUR, GBP, KES and CDF. Base-currency amounts now use
-- two decimals, so conversion expressions round to 2 places instead of whole
-- shillings.
--
-- Production financial data is empty, so the seed defaults and per-company
-- currency lists can be converted safely.

BEGIN;

-- Remove the old checks before converting the currency rows.
ALTER TABLE public.fx_currencies DROP CONSTRAINT IF EXISTS fx_currencies_code_check;
ALTER TABLE public.fx_rates DROP CONSTRAINT IF EXISTS fx_rates_currency_check;
ALTER TABLE public.fx_transactions DROP CONSTRAINT IF EXISTS fx_transactions_currency_check;
ALTER TABLE public.fx_transactions DROP CONSTRAINT IF EXISTS fx_amounts_consistent;
ALTER TABLE public.momo_transactions DROP CONSTRAINT IF EXISTS momo_transactions_foreign_consistent;

-- Convert existing company settings and default account labels.
UPDATE public.company_settings
SET base_currency = 'USD',
    currency_codes = (
      SELECT array_agg(code ORDER BY first_pos)
      FROM (
        SELECT code, min(pos) AS first_pos
        FROM (
          SELECT 'USD'::text AS code, 0 AS pos
          UNION ALL
          SELECT CASE WHEN code_item = 'USD' THEN 'UGX' ELSE code_item END, pos
          FROM unnest(coalesce(currency_codes, ARRAY['USD'::text])) WITH ORDINALITY AS t(code_item, pos)
        ) mapped
        GROUP BY code
      ) ordered
    );

UPDATE public.accounts
   SET name = 'Cash on hand — USD'
 WHERE code = '1000' AND name = 'Cash on hand — UGX';

UPDATE public.accounts
   SET description = 'Foreign notes valued in USD at acquisition cost'
 WHERE code = '1010' AND description = 'Foreign notes valued in UGX at acquisition cost';

-- USD is no longer traded as a foreign currency. Replace it with UGX.
DELETE FROM public.fx_rates WHERE currency = 'USD';
DELETE FROM public.fx_currencies WHERE code = 'USD';

INSERT INTO public.fx_currencies (company_id, code, name, active, sort_order)
SELECT c.id, 'UGX', 'Ugandan Shilling', true, 10
FROM public.companies c
WHERE NOT EXISTS (
  SELECT 1 FROM public.fx_currencies f
  WHERE f.company_id = c.id AND f.code = 'UGX'
);

-- New rows and defaults.
ALTER TABLE public.company_settings ALTER COLUMN base_currency SET DEFAULT 'USD';
ALTER TABLE public.company_settings
  ALTER COLUMN currency_codes SET DEFAULT ARRAY['USD', 'UGX', 'EUR', 'GBP', 'KES', 'CDF'];
ALTER TABLE public.momo_transactions ALTER COLUMN currency SET DEFAULT 'USD';

ALTER TABLE public.fx_currencies ADD CONSTRAINT fx_currencies_code_check
  CHECK (code ~ '^[A-Z]{3}$' AND code <> 'USD');
ALTER TABLE public.fx_rates ADD CONSTRAINT fx_rates_currency_check
  CHECK (currency ~ '^[A-Z]{3}$' AND currency <> 'USD');
ALTER TABLE public.fx_transactions ADD CONSTRAINT fx_transactions_currency_check
  CHECK (currency ~ '^[A-Z]{3}$' AND currency <> 'USD');
ALTER TABLE public.fx_transactions ADD CONSTRAINT fx_amounts_consistent
  CHECK (
    ugx_amount = round(foreign_amount * rate, 2)
    AND cost_amount = round(foreign_amount * cost_rate, 2)
    AND margin = ugx_amount - cost_amount
  );
ALTER TABLE public.momo_transactions ADD CONSTRAINT momo_transactions_foreign_consistent
  CHECK (
    (currency = 'USD' AND foreign_amount IS NULL AND rate IS NULL)
    OR (currency <> 'USD' AND foreign_amount > 0 AND rate > 0)
  );

-- Keep the staff float view on the base currency.
CREATE OR REPLACE VIEW public.momo_staff_float_positions WITH (security_invoker = true) AS
 WITH given AS (
         SELECT f.user_id,
            f.network,
            f.currency,
            sum(f.amount)::numeric(20,2) AS allocated,
            min(f.created_at) AS first_at
           FROM momo_staff_floats f
          GROUP BY f.user_id, f.network, f.currency
        )
 SELECT g.user_id,
    g.network,
    g.currency,
    g.allocated,
    COALESCE(sum(
        CASE
            WHEN m.type = 'deposit'::text THEN - v.value
            ELSE v.value
        END), 0::numeric)::numeric(20,2) AS movement,
    (g.allocated + COALESCE(sum(
        CASE
            WHEN m.type = 'deposit'::text THEN - v.value
            ELSE v.value
        END), 0::numeric))::numeric(20,2) AS remaining
   FROM given g
     LEFT JOIN momo_transactions m ON m.created_by = g.user_id AND m.network = g.network AND m.currency = g.currency AND m.created_at >= g.first_at AND NOT (EXISTS ( SELECT 1
           FROM momo_reversals r
          WHERE r.momo_id = m.id))
     LEFT JOIN LATERAL ( SELECT
                CASE
                    WHEN m.currency = 'USD'::text THEN m.amount
                    ELSE m.foreign_amount
                END AS value) v ON true
  GROUP BY g.user_id, g.network, g.currency, g.allocated;

CREATE OR REPLACE FUNCTION private.enforce_momo_staff_float()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  _remaining numeric;
  _requested numeric;
BEGIN
  IF NEW.type <> 'deposit' OR NEW.created_by IS NULL THEN
    RETURN NEW;
  END IF;
  _remaining := private.momo_staff_float_remaining(NEW.created_by, NEW.network, NEW.currency);
  IF _remaining IS NULL THEN
    RETURN NEW;
  END IF;
  _requested := CASE WHEN NEW.currency = 'USD' THEN NEW.amount ELSE NEW.foreign_amount END;
  IF _requested > _remaining THEN
    RAISE EXCEPTION 'That deposit is more than the float left on this wallet: % % remaining',
      to_char(_remaining, 'FM999,999,990.00'), NEW.currency;
  END IF;
  RETURN NEW;
END;
$function$;
CREATE OR REPLACE FUNCTION private.momo_float_account(_network text, _currency text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  _company uuid := private.current_company_id();
  _code text;
  _name text;
BEGIN
  IF _company IS NULL THEN
    RAISE EXCEPTION 'No company context for this action';
  END IF;

  IF _currency = 'USD' THEN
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
$function$;
CREATE OR REPLACE FUNCTION private.seed_company_defaults(_company uuid, _name text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if _company is null then
    raise exception 'A company is required';
  end if;

  insert into public.company_settings (company_id, company_name, base_currency, currency_codes)
  values (_company, _name, 'USD', array['USD', 'UGX', 'EUR', 'GBP', 'KES'])
  on conflict (company_id) do nothing;

  -- The standard chart of accounts every company starts from. Companies may
  -- rename or add accounts afterwards; these are product defaults, not tenant
  -- data copied from another company.
  insert into public.accounts (company_id, code, name, type, normal_balance, description, is_system)
  select _company, v.code, v.name, v.type, v.normal_balance, v.description, true
  from (values
    ('1000', 'Cash on hand — USD', 'asset', 'debit', 'Physical cash held at branches'),
    ('1010', 'Foreign currency holdings (at cost)', 'asset', 'debit', 'Foreign notes valued in USD at acquisition cost'),
    ('1100', 'Bank — operating account', 'asset', 'debit', 'Company bank account'),
    ('1110', 'Mobile money float — MTN', 'asset', 'debit', 'MTN float held at branches'),
    ('1120', 'Mobile money float — Airtel', 'asset', 'debit', 'Airtel float held at branches'),
    ('1200', 'Teller advances and imprest', 'asset', 'debit', 'Cash issued to tellers and staff'),
    ('1300', 'Customer receivables', 'asset', 'debit', 'Amounts owed to the company by customers'),
    ('2000', 'Customer payables', 'liability', 'credit', 'Amounts owed to customers'),
    ('2100', 'Accrued expenses', 'liability', 'credit', 'Expenses incurred but not yet paid'),
    ('2200', 'Tax payable', 'liability', 'credit', 'Taxes collected or owed'),
    ('3000', 'Owner''s capital', 'equity', 'credit', 'Capital contributed by the owner'),
    ('3100', 'Retained earnings', 'equity', 'credit', 'Accumulated results of the business'),
    ('3200', 'Opening balance equity', 'equity', 'credit', 'Used when opening balances are entered'),
    ('4000', 'Forex trading income', 'income', 'credit', 'Margin earned on currency trades'),
    ('4100', 'Mobile money commission', 'income', 'credit', 'Agent commission from MTN and Airtel'),
    ('4200', 'Service charges', 'income', 'credit', 'Fees charged to customers'),
    ('4900', 'Other income', 'income', 'credit', 'Income that does not fit another category'),
    ('5000', 'Salaries and wages', 'expense', 'debit', 'Staff salaries and wages'),
    ('5100', 'Rent', 'expense', 'debit', 'Premises rent'),
    ('5200', 'Utilities', 'expense', 'debit', 'Electricity, water, internet'),
    ('5300', 'Transport and fuel', 'expense', 'debit', 'Transport, fuel and courier costs'),
    ('5400', 'Licences and regulatory fees', 'expense', 'debit', 'Licences, permits and regulatory fees'),
    ('5500', 'Bank charges', 'expense', 'debit', 'Bank and mobile money charges'),
    ('5600', 'Cash shortages', 'expense', 'debit', 'Reconciled cash shortages'),
    ('5900', 'Miscellaneous expenses', 'expense', 'debit', 'Small or one-off expenses')
  ) as v(code, name, type, normal_balance, description)
  on conflict (company_id, code) do nothing;

  insert into public.fx_currencies (company_id, code, name)
  values
    (_company, 'UGX', 'Ugandan Shilling'),
    (_company, 'EUR', 'Euro'),
    (_company, 'GBP', 'Pound Sterling'),
    (_company, 'KES', 'Kenyan Shilling')
  on conflict (company_id, code) do nothing;

  -- Float accounts 1110 and 1120 were created above, so the composite
  -- (company_id, code) foreign key is satisfied.
  insert into public.momo_networks (company_id, code, name, float_account_code, sort_order)
  values
    (_company, 'mtn', 'MTN Mobile Money', '1110', 10),
    (_company, 'airtel', 'Airtel Money', '1120', 20)
  on conflict (company_id, code) do nothing;

  -- Employees are assigned to a branch, and postings resolve one, so a company
  -- without a branch could not operate at all.
  insert into public.branches (company_id, code, name, active)
  values (_company, 'MAIN', 'Main Branch', true)
  on conflict (company_id, code) do nothing;
end;
$function$;
CREATE OR REPLACE FUNCTION public.allocate_momo_staff_float(_user_id uuid, _network text, _currency text, _amount numeric, _note text DEFAULT ''::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  _uid uuid := auth.uid();
  _id uuid;
  _remaining numeric;
  _note_text text := trim(coalesce(_note, ''));
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _uid AND p.active) THEN
    RAISE EXCEPTION 'Staff profile not found or inactive';
  END IF;
  IF NOT (private.has_role(_uid, 'super_admin') OR private.has_role(_uid, 'company_owner')) THEN
    RAISE EXCEPTION 'Forbidden: only a super admin can give a float';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _user_id AND p.active) THEN
    RAISE EXCEPTION 'Unknown staff profile';
  END IF;
  IF _currency IS NULL OR _currency !~ '^[A-Z]{3}$' THEN
    RAISE EXCEPTION 'Unknown currency';
  END IF;
  IF _currency <> 'USD'
     AND NOT EXISTS (SELECT 1 FROM public.fx_currencies c WHERE c.code = _currency) THEN
    RAISE EXCEPTION 'Unknown currency';
  END IF;
  IF _network IS NULL
     OR NOT EXISTS (SELECT 1 FROM public.momo_networks n WHERE n.code = _network AND n.active) THEN
    RAISE EXCEPTION 'Unknown or inactive mobile money network';
  END IF;
  IF _amount IS NULL OR _amount = 0 THEN
    RAISE EXCEPTION 'Enter a float amount';
  END IF;
  IF length(_note_text) > 300 THEN
    RAISE EXCEPTION 'Note can have at most 300 characters';
  END IF;

  INSERT INTO public.momo_staff_floats (user_id, network, currency, amount, note, created_by)
  VALUES (_user_id, _network, _currency, _amount, _note_text, _uid)
  RETURNING id INTO _id;

  -- Taking float back must not leave the employee owing more than they hold.
  _remaining := private.momo_staff_float_remaining(_user_id, _network, _currency);
  IF _remaining < 0 THEN
    RAISE EXCEPTION 'That takes back more float than the employee has left';
  END IF;

  RETURN _id;
END;
$function$;
CREATE OR REPLACE FUNCTION public.amend_fx_transaction(_fx_id uuid, _type text, _currency text, _foreign_amount numeric, _rate numeric, _cost_rate numeric, _settlement text, _branch_id uuid, _customer_ref text, _receipt_no text, _notes text, _entry_date date, _reason text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  _uid uuid := auth.uid();
  _original public.fx_transactions%ROWTYPE;
  _date date := coalesce(_entry_date, current_date);
  _reason_text text := trim(coalesce(_reason, ''));
  _lines jsonb;
  _reversal_entry_id uuid;
  _replacement_id uuid;
  _entry_id uuid;
  _settlement_code text;
  _ugx numeric(20,2);
  _cost numeric(20,2);
  _margin numeric(20,2);
  _description text;
  _new_lines jsonb;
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

  SELECT * INTO _original FROM public.fx_transactions WHERE id = _fx_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Unknown forex transaction';
  END IF;
  IF NOT private.can_view_branch(_original.branch_id) THEN
    RAISE EXCEPTION 'Forbidden: not assigned to this branch';
  END IF;
  IF EXISTS (SELECT 1 FROM public.fx_amendments a WHERE a.fx_id = _fx_id) THEN
    RAISE EXCEPTION 'This trade has already been corrected';
  END IF;
  IF _original.journal_entry_id IS NULL THEN
    RAISE EXCEPTION 'This trade has no journal entry to correct';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.journal_entries e WHERE e.reverses_entry_id = _original.journal_entry_id
  ) THEN
    RAISE EXCEPTION 'This trade has already been reversed';
  END IF;

  IF length(_reason_text) < 4 THEN
    RAISE EXCEPTION 'Give a reason of at least 4 characters';
  END IF;
  IF length(_reason_text) > 300 THEN
    RAISE EXCEPTION 'Reason can have at most 300 characters';
  END IF;

  -- The corrected trade is validated as if it were a new one, except that the
  -- rates are whatever the caller enters.
  IF _type IS NULL OR _type NOT IN ('buy','sell') THEN
    RAISE EXCEPTION 'Unknown forex transaction type';
  END IF;
  IF _currency IS NULL OR _currency !~ '^[A-Z]{3}$' OR _currency = 'USD' THEN
    RAISE EXCEPTION 'Unknown currency';
  END IF;
  IF _foreign_amount IS NULL OR _foreign_amount <= 0 THEN
    RAISE EXCEPTION 'Foreign amount must be greater than zero';
  END IF;
  IF _rate IS NULL OR _rate <= 0 OR _cost_rate IS NULL OR _cost_rate <= 0 THEN
    RAISE EXCEPTION 'Rates must be greater than zero';
  END IF;
  IF _settlement IS NULL OR _settlement NOT IN ('cash','bank') THEN
    RAISE EXCEPTION 'Settlement must be cash or bank';
  END IF;
  IF _date > current_date THEN
    RAISE EXCEPTION 'Entry date cannot be in the future';
  END IF;
  IF length(coalesce(_customer_ref,'')) > 80
     OR length(coalesce(_receipt_no,'')) > 40
     OR length(coalesce(_notes,'')) > 300 THEN
    RAISE EXCEPTION 'One of the text fields is too long';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.branches b WHERE b.id = _branch_id AND b.active) THEN
    RAISE EXCEPTION 'Invalid or inactive branch';
  END IF;

  -- Nothing to correct: refuse rather than reverse and re-post an identical
  -- trade, which would only add noise to the ledger.
  IF _type = _original.type
     AND _currency = _original.currency
     AND _foreign_amount = _original.foreign_amount
     AND _rate = _original.rate
     AND _cost_rate = _original.cost_rate
     AND _settlement = _original.settlement
     AND _branch_id = _original.branch_id
     AND trim(coalesce(_customer_ref, '')) = _original.customer_ref
     AND trim(coalesce(_receipt_no, '')) = _original.receipt_no
     AND trim(coalesce(_notes, '')) = _original.notes
     AND _date = _original.entry_date THEN
    RAISE EXCEPTION 'Nothing has changed on this trade';
  END IF;

  -- Mirror the original posting: every debit becomes a credit and vice versa,
  -- for the exact amounts that were posted.
  SELECT jsonb_agg(jsonb_build_object(
           'account_code', a.code,
           'side', CASE WHEN l.side = 'debit' THEN 'credit' ELSE 'debit' END,
           'amount', to_char(l.amount, 'FM999999999999990.00'),
           'memo', left('Correction reversal: ' || coalesce(nullif(l.memo, ''), a.code), 120)))
    INTO _lines
  FROM public.journal_lines l
  JOIN public.accounts a ON a.id = l.account_id
  WHERE l.entry_id = _original.journal_entry_id;

  IF _lines IS NULL THEN
    RAISE EXCEPTION 'The original journal entry has no lines';
  END IF;

  -- Correct today, not in the past: the reversal belongs to the period in which
  -- the mistake was found, which is what auditors expect.
  _reversal_entry_id := private.post_journal_entry_core(
    current_date,
    format('Correction reversal of forex %s %s %s — %s',
      _original.type, to_char(_original.foreign_amount, 'FM999,999,999,990.00'),
      _original.currency, _reason_text),
    'fx_reversal', _original.branch_id, _lines, NULL, _original.journal_entry_id);

  -- Authoritative money math: NUMERIC only, rounded to cents, exactly
  -- as record_fx_transaction() does it.
  _ugx := round(_foreign_amount * _rate, 2);
  _cost := round(_foreign_amount * _cost_rate, 2);
  _margin := _ugx - _cost;
  IF _ugx <= 0 OR _cost <= 0 THEN
    RAISE EXCEPTION 'The trade value rounds to zero; increase the amount';
  END IF;

  _settlement_code := CASE _settlement WHEN 'bank' THEN '1100' ELSE '1000' END;
  _description := format('Forex %s %s %s at %s USD (corrected)',
    _type, to_char(_foreign_amount, 'FM999,999,999,990.00'), _currency, _rate);

  IF _type = 'buy' THEN
    -- We buy foreign currency and pay out USD: inventory up, cash/bank down.
    _new_lines := jsonb_build_array(
      jsonb_build_object('account_code','1010','side','debit',
        'amount', to_char(_cost, 'FM999999999999990.00'), 'memo','Foreign currency bought'),
      jsonb_build_object('account_code',_settlement_code,'side','credit',
        'amount', to_char(_ugx, 'FM999999999999990.00'), 'memo','USD paid out')
    );
  ELSE
    -- We sell foreign currency and receive USD: cash/bank up, inventory down
    -- at cost, margin to income (a negative margin debits income).
    _new_lines := jsonb_build_array(
      jsonb_build_object('account_code',_settlement_code,'side','debit',
        'amount', to_char(_ugx, 'FM999999999999990.00'), 'memo','USD received'),
      jsonb_build_object('account_code','1010','side','credit',
        'amount', to_char(_cost, 'FM999999999999990.00'), 'memo','Foreign currency sold at cost')
    );
    IF _margin > 0 THEN
      _new_lines := _new_lines || jsonb_build_array(
        jsonb_build_object('account_code','4000','side','credit',
          'amount', to_char(_margin, 'FM999999999999990.00'), 'memo','Forex margin'));
    ELSIF _margin < 0 THEN
      _new_lines := _new_lines || jsonb_build_array(
        jsonb_build_object('account_code','4000','side','debit',
          'amount', to_char(-_margin, 'FM999999999999990.00'), 'memo','Forex margin (loss)'));
    END IF;
  END IF;

  _entry_id := private.post_journal_entry_core(
    _date, _description, 'forex_' || _type, _branch_id, _new_lines,
    'fx-amend-entry:' || _fx_id::text, NULL);

  -- The idempotency key makes a second correction of the same trade impossible
  -- even if the audit row is lost.
  INSERT INTO public.fx_transactions
    (type, currency, foreign_amount, rate, cost_rate, ugx_amount, cost_amount, margin,
     settlement, branch_id, customer_ref, receipt_no, notes, entry_date,
     journal_entry_id, idempotency_key, created_by)
  VALUES
    (_type, _currency, _foreign_amount, _rate, _cost_rate, _ugx, _cost, _margin,
     _settlement, _branch_id, trim(coalesce(_customer_ref,'')), trim(coalesce(_receipt_no,'')),
     trim(coalesce(_notes,'')), _date, _entry_id, 'fx-amend:' || _fx_id::text, _uid)
  RETURNING id INTO _replacement_id;

  INSERT INTO public.fx_amendments (fx_id, replacement_id, reason, reversal_entry_id, amended_by)
  VALUES (_fx_id, _replacement_id, _reason_text, _reversal_entry_id, _uid);

  RETURN _replacement_id;
END;
$function$;
CREATE OR REPLACE FUNCTION public.collect_pending_momo_withdrawal(_pending_id uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  _uid uuid := auth.uid();
  _row public.momo_pending_withdrawals%ROWTYPE;
  _momo_id uuid;
BEGIN
  SELECT * INTO _row FROM public.momo_pending_withdrawals WHERE id = _pending_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pending withdrawal not found';
  END IF;

  PERFORM private.assert_momo_pending_access(_row.branch_id);

  IF _row.status <> 'pending' THEN
    RAISE EXCEPTION 'This withdrawal is already %', _row.status;
  END IF;

  -- Collection date is today; record_momo_transaction posts the journal entry,
  -- moves the float and cash, and writes the transaction row.
  _momo_id := public.record_momo_transaction(
    _row.network, 'withdrawal', _row.amount, _row.commission, _row.branch_id,
    _row.customer_id, _row.customer_ref, _row.network_ref, _row.notes,
    NULL, 'momo_pending:' || _row.id::text, 'USD', NULL);

  UPDATE public.momo_pending_withdrawals
     SET status = 'collected',
         momo_transaction_id = _momo_id,
         collected_at = now(),
         collected_by = _uid
   WHERE id = _row.id;

  RETURN _momo_id;
END;
$function$;
CREATE OR REPLACE FUNCTION public.correct_momo_transaction(_momo_id uuid, _network text, _type text, _amount numeric, _commission numeric, _branch_id uuid, _customer_id uuid DEFAULT NULL::uuid, _customer_ref text DEFAULT ''::text, _network_ref text DEFAULT ''::text, _notes text DEFAULT ''::text, _entry_date date DEFAULT NULL::date, _idempotency_key text DEFAULT NULL::text, _currency text DEFAULT 'USD'::text, _foreign_amount numeric DEFAULT NULL::numeric, _reason text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
$function$;
CREATE OR REPLACE FUNCTION public.fund_momo_float(_network text, _currency text, _amount numeric, _source text, _branch_id uuid, _note text DEFAULT ''::text, _idempotency_key text DEFAULT NULL::text, _float_type text DEFAULT 'mobile_money'::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  IF _currency <> 'USD'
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

  -- The ledger is USD. A foreign float holds the USD value of the money it was
  -- funded with, at the published buy rate, so funding 100 EUR posts what the
  -- rate says those euros are worth, not 100 USD.
  _foreign := _amount;
  IF _currency <> 'USD' THEN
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
    _amount := round(_foreign * _rate, 2);
  END IF;

  _float_code := private.network_float_account(_network, _float_type, _currency);
  IF _float_code IS NULL THEN
    RAISE EXCEPTION 'No % float for % in %', _float_type, _network, _currency;
  END IF;
  _counter := CASE _source WHEN 'cash' THEN '1000' ELSE '1100' END;

  _description := format('%s float added to %s%s from %s%s',
    CASE _float_type WHEN 'cash' THEN 'Cash' ELSE 'Mobile money' END,
    upper(_network),
    CASE WHEN _currency = 'USD' THEN ''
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
$function$;
CREATE OR REPLACE FUNCTION public.fund_momo_float(_network text, _currency text, _amount numeric, _source text, _branch_id uuid, _note text DEFAULT ''::text, _idempotency_key text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  IF _currency <> 'USD'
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

  -- The ledger is USD. A foreign float holds the USD value of the money it was
  -- funded with, at the published buy rate, so funding 100 EUR posts what the
  -- rate says those euros are worth, not 100 USD.
  _foreign := _amount;
  IF _currency <> 'USD' THEN
    SELECT r.buy_rate INTO _rate
      FROM public.fx_rates r
     WHERE r.currency = _currency
       AND r.effective_from <= current_date
     ORDER BY r.effective_from DESC, r.created_at DESC
     LIMIT 1;
    IF _rate IS NULL THEN
      RAISE EXCEPTION 'No published rate for %', _currency;
    END IF;
    _amount := round(_foreign * _rate, 2);
  END IF;

  _float_code := private.momo_float_account(_network, _currency);
  IF _float_code IS NULL THEN
    RAISE EXCEPTION 'No float account for % in %', _network, _currency;
  END IF;
  _counter := CASE _source WHEN 'cash' THEN '1000' ELSE '1100' END;

  _description := format('Float added to %s %s%s from %s%s',
    upper(_network),
    CASE WHEN _currency = 'USD' THEN '' ELSE _foreign || ' ' END,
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
$function$;
CREATE OR REPLACE FUNCTION public.record_currency_transfer(_currency text, _amount numeric, _from_branch_id uuid, _to_branch_id uuid, _reference text DEFAULT ''::text, _notes text DEFAULT ''::text, _entry_date date DEFAULT NULL::date, _idempotency_key text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  _uid uuid := auth.uid();
  _date date := coalesce(_entry_date, current_date);
  _existing uuid;
  _transfer_id uuid;
  _entry_id uuid;
  _account_code text;
  _from_code text;
  _to_code text;
  _description text;
  _lines jsonb;
  _amount_text text;
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _uid AND p.active) THEN
    RAISE EXCEPTION 'Staff profile not found or inactive';
  END IF;
  IF NOT private.can_transfer_currency() THEN
    RAISE EXCEPTION 'Forbidden: your roles cannot transfer currency between branches';
  END IF;

  IF _idempotency_key IS NOT NULL THEN
    SELECT id INTO _existing FROM public.currency_transfers WHERE idempotency_key = _idempotency_key;
    IF _existing IS NOT NULL THEN
      RETURN _existing;
    END IF;
  END IF;

  IF _currency IS NULL OR _currency !~ '^[A-Z]{3}$' THEN
    RAISE EXCEPTION 'Unknown currency';
  END IF;
  IF _amount IS NULL OR _amount <= 0 THEN
    RAISE EXCEPTION 'Amount must be greater than zero';
  END IF;
  IF _from_branch_id IS NULL OR _to_branch_id IS NULL THEN
    RAISE EXCEPTION 'Choose both a source and a destination branch';
  END IF;
  IF _from_branch_id = _to_branch_id THEN
    RAISE EXCEPTION 'The source and destination branches must be different';
  END IF;
  IF _date > current_date THEN
    RAISE EXCEPTION 'Entry date cannot be in the future';
  END IF;
  IF length(coalesce(_reference,'')) > 40 OR length(coalesce(_notes,'')) > 300 THEN
    RAISE EXCEPTION 'One of the text fields is too long';
  END IF;

  SELECT b.code INTO _from_code FROM public.branches b
   WHERE b.id = _from_branch_id AND b.active;
  IF _from_code IS NULL THEN
    RAISE EXCEPTION 'Invalid or inactive source branch';
  END IF;
  SELECT b.code INTO _to_code FROM public.branches b
   WHERE b.id = _to_branch_id AND b.active;
  IF _to_code IS NULL THEN
    RAISE EXCEPTION 'Invalid or inactive destination branch';
  END IF;

  -- Both ends must be in scope: you can neither take from nor deliver to a
  -- branch you do not work in.
  IF NOT private.can_view_all_branches() THEN
    IF NOT EXISTS (SELECT 1 FROM public.branch_assignments a
                    WHERE a.branch_id = _from_branch_id AND a.user_id = _uid)
       OR NOT EXISTS (SELECT 1 FROM public.branch_assignments a
                       WHERE a.branch_id = _to_branch_id AND a.user_id = _uid) THEN
      RAISE EXCEPTION 'You are not assigned to both branches in this transfer';
    END IF;
  END IF;

  -- USD cash sits in 1000; every foreign currency shares the inventory account
  -- 1010 and is separated by currency, not by account.
  _account_code := CASE WHEN _currency = 'USD' THEN '1000' ELSE '1010' END;
  _amount_text := to_char(_amount, 'FM999999999999990.00');
  _description := format('Transfer %s %s from %s to %s',
    to_char(_amount, 'FM999,999,999,990.00'), _currency, _from_code, _to_code);

  -- Same account on both sides, different branches: the company total does not
  -- change, only where the cash sits.
  _lines := jsonb_build_array(
    jsonb_build_object('account_code',_account_code,'side','debit','amount',_amount_text,
      'memo',format('Received from %s', _from_code),'branch_id',_to_branch_id),
    jsonb_build_object('account_code',_account_code,'side','credit','amount',_amount_text,
      'memo',format('Sent to %s', _to_code),'branch_id',_from_branch_id)
  );

  _entry_id := private.post_journal_entry_core(
    _date, _description, 'transfer', NULL, _lines, _idempotency_key, NULL);

  INSERT INTO public.currency_transfers
    (currency, amount, from_branch_id, to_branch_id, reference, notes,
     entry_date, journal_entry_id, idempotency_key, created_by)
  VALUES
    (_currency, _amount, _from_branch_id, _to_branch_id,
     trim(coalesce(_reference,'')), trim(coalesce(_notes,'')),
     _date, _entry_id, _idempotency_key, _uid)
  RETURNING id INTO _transfer_id;

  RETURN _transfer_id;
EXCEPTION
  WHEN unique_violation THEN
    IF _idempotency_key IS NOT NULL THEN
      SELECT id INTO _existing FROM public.currency_transfers WHERE idempotency_key = _idempotency_key;
      IF _existing IS NOT NULL THEN
        RETURN _existing;
      END IF;
    END IF;
    RAISE;
END;
$function$;
CREATE OR REPLACE FUNCTION public.record_fx_transaction(_type text, _currency text, _foreign_amount numeric, _rate numeric, _cost_rate numeric, _settlement text, _branch_id uuid, _customer_ref text DEFAULT ''::text, _receipt_no text DEFAULT ''::text, _notes text DEFAULT ''::text, _entry_date date DEFAULT NULL::date, _idempotency_key text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  _uid uuid := auth.uid();
  _date date := coalesce(_entry_date, current_date);
  _existing uuid;
  _entry_id uuid;
  _fx_id uuid;
  _latest_buy numeric(18,6);
  _latest_sell numeric(18,6);
  _expected numeric(18,6);
  _ugx numeric(20,2);
  _cost numeric(20,2);
  _margin numeric(20,2);
  _settlement_code text;
  _description text;
  _lines jsonb;
BEGIN
  IF _uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _uid AND p.active) THEN
    RAISE EXCEPTION 'Staff profile not found or inactive';
  END IF;
  IF NOT private.can_transact_forex() THEN
    RAISE EXCEPTION 'Forbidden: your roles cannot record forex transactions';
  END IF;

  IF _idempotency_key IS NOT NULL THEN
    SELECT id INTO _existing FROM public.fx_transactions WHERE idempotency_key = _idempotency_key;
    IF _existing IS NOT NULL THEN
      RETURN _existing;
    END IF;
  END IF;

  IF _type IS NULL OR _type NOT IN ('buy','sell') THEN
    RAISE EXCEPTION 'Unknown forex transaction type';
  END IF;
  IF _currency IS NULL OR _currency !~ '^[A-Z]{3}$' OR _currency = 'USD' THEN
    RAISE EXCEPTION 'Unknown currency';
  END IF;
  IF _foreign_amount IS NULL OR _foreign_amount <= 0 THEN
    RAISE EXCEPTION 'Foreign amount must be greater than zero';
  END IF;
  IF _rate IS NULL OR _rate <= 0 OR _cost_rate IS NULL OR _cost_rate <= 0 THEN
    RAISE EXCEPTION 'Rates must be greater than zero';
  END IF;
  IF _settlement IS NULL OR _settlement NOT IN ('cash','bank') THEN
    RAISE EXCEPTION 'Settlement must be cash or bank';
  END IF;
  IF _date > current_date THEN
    RAISE EXCEPTION 'Entry date cannot be in the future';
  END IF;
  IF length(coalesce(_customer_ref,'')) > 80
     OR length(coalesce(_receipt_no,'')) > 40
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

  -- The trade must use the latest published rate for its date.
  SELECT buy_rate, sell_rate INTO _latest_buy, _latest_sell
    FROM public.fx_rates
   WHERE currency = _currency AND effective_from <= _date
   ORDER BY effective_from DESC, created_at DESC
   LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'No exchange rate is set for %', _currency;
  END IF;

  _expected := CASE _type WHEN 'buy' THEN _latest_buy ELSE _latest_sell END;
  IF _rate <> _expected THEN
    RAISE EXCEPTION 'The % rate for % is %, not %. Refresh the rates and try again',
      _type, _currency, _expected, _rate;
  END IF;
  IF _cost_rate <> _latest_buy THEN
    RAISE EXCEPTION 'The cost rate for % is %, not %. Refresh the rates and try again',
      _currency, _latest_buy, _cost_rate;
  END IF;

  -- Authoritative money math: NUMERIC only, rounded to cents.
  _ugx := round(_foreign_amount * _rate, 2);
  _cost := round(_foreign_amount * _cost_rate, 2);
  _margin := _ugx - _cost;
  IF _ugx <= 0 OR _cost <= 0 THEN
    RAISE EXCEPTION 'The trade value rounds to zero; increase the amount';
  END IF;

  _settlement_code := CASE _settlement WHEN 'bank' THEN '1100' ELSE '1000' END;
  _description := format('Forex %s %s %s at %s USD',
    _type, to_char(_foreign_amount, 'FM999,999,999,990.00'), _currency, _rate);

  IF _type = 'buy' THEN
    -- We buy foreign currency and pay out USD: inventory up, cash/bank down.
    _lines := jsonb_build_array(
      jsonb_build_object('account_code','1010','side','debit',
        'amount', to_char(_cost, 'FM999999999999990.00'), 'memo','Foreign currency bought'),
      jsonb_build_object('account_code',_settlement_code,'side','credit',
        'amount', to_char(_ugx, 'FM999999999999990.00'), 'memo','USD paid out')
    );
  ELSE
    -- We sell foreign currency and receive USD: cash/bank up, inventory down
    -- at cost, margin to income (a negative margin debits income).
    _lines := jsonb_build_array(
      jsonb_build_object('account_code',_settlement_code,'side','debit',
        'amount', to_char(_ugx, 'FM999999999999990.00'), 'memo','USD received'),
      jsonb_build_object('account_code','1010','side','credit',
        'amount', to_char(_cost, 'FM999999999999990.00'), 'memo','Foreign currency sold at cost')
    );
    IF _margin > 0 THEN
      _lines := _lines || jsonb_build_array(
        jsonb_build_object('account_code','4000','side','credit',
          'amount', to_char(_margin, 'FM999999999999990.00'), 'memo','Forex margin'));
    ELSIF _margin < 0 THEN
      _lines := _lines || jsonb_build_array(
        jsonb_build_object('account_code','4000','side','debit',
          'amount', to_char(-_margin, 'FM999999999999990.00'), 'memo','Forex margin (loss)'));
    END IF;
  END IF;

  -- Posting core, not the public wrapper: the permission check for this
  -- transaction already happened above (can_transact_forex + branch scope).
  _entry_id := private.post_journal_entry_core(
    _date, _description, 'forex_' || _type, _branch_id, _lines, _idempotency_key, NULL);

  INSERT INTO public.fx_transactions
    (type, currency, foreign_amount, rate, cost_rate, ugx_amount, cost_amount, margin,
     settlement, branch_id, customer_ref, receipt_no, notes, entry_date,
     journal_entry_id, idempotency_key, created_by)
  VALUES
    (_type, _currency, _foreign_amount, _rate, _cost_rate, _ugx, _cost, _margin,
     _settlement, _branch_id, trim(coalesce(_customer_ref,'')), trim(coalesce(_receipt_no,'')),
     trim(coalesce(_notes,'')), _date, _entry_id, _idempotency_key, _uid)
  RETURNING id INTO _fx_id;

  RETURN _fx_id;
EXCEPTION
  WHEN unique_violation THEN
    IF _idempotency_key IS NOT NULL THEN
      SELECT id INTO _existing FROM public.fx_transactions WHERE idempotency_key = _idempotency_key;
      IF _existing IS NOT NULL THEN
        RETURN _existing;
      END IF;
    END IF;
    RAISE;
END;
$function$;
CREATE OR REPLACE FUNCTION public.record_momo_transaction(_network text, _type text, _amount numeric, _commission numeric, _branch_id uuid, _customer_id uuid DEFAULT NULL::uuid, _customer_ref text DEFAULT ''::text, _network_ref text DEFAULT ''::text, _notes text DEFAULT ''::text, _entry_date date DEFAULT NULL::date, _idempotency_key text DEFAULT NULL::text, _currency text DEFAULT 'USD'::text, _foreign_amount numeric DEFAULT NULL::numeric)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  _uid uuid := auth.uid();
  _date date := coalesce(_entry_date, current_date);
  _existing uuid;
  _entry_id uuid;
  _momo_id uuid;
  _float_code text;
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
    _lines := jsonb_build_array(
      jsonb_build_object('account_code',_float_code,'side','debit',
        'amount', to_char(_amount, 'FM999999999999990.00'), 'memo','MoMo float received'),
      jsonb_build_object('account_code','1000','side','credit',
        'amount', to_char(_payout, 'FM999999999999990.00'), 'memo','Cash paid out')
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
$function$;
CREATE OR REPLACE FUNCTION public.record_momo_withdrawal_split(_network text, _branch_id uuid, _ugx_amount numeric, _commission numeric, _foreign_currency text, _foreign_amount numeric, _customer_id uuid DEFAULT NULL::uuid, _customer_ref text DEFAULT ''::text, _network_ref text DEFAULT ''::text, _notes text DEFAULT ''::text, _entry_date date DEFAULT NULL::date, _idempotency_key text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  _foreign_ugx numeric(20,2);
  _rate numeric(18,6);
  _ugx_id uuid;
  _foreign_id uuid;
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

  -- Value the foreign leg at the same published buy rate record_momo_transaction
  -- uses, so the commission base is the true total in USD.
  SELECT r.buy_rate INTO _rate
    FROM public.fx_rates r
   WHERE r.currency = _foreign_currency
     AND r.effective_from <= coalesce(_entry_date, current_date)
   ORDER BY r.effective_from DESC, r.created_at DESC
   LIMIT 1;
  IF _rate IS NULL THEN
    RAISE EXCEPTION 'No published rate for %', _foreign_currency;
  END IF;
  _foreign_ugx := round(_foreign_amount * _rate, 2);

  IF _commission IS NULL OR _commission < 0 THEN
    RAISE EXCEPTION 'Commission cannot be negative';
  END IF;

  -- The USD leg carries the single commission and must stay above it.
  _ugx_id := public.record_momo_transaction(
    _network, 'withdrawal', _ugx_amount, _commission, _branch_id, _customer_id,
    _customer_ref, _network_ref, _notes, _entry_date,
    CASE WHEN _idempotency_key IS NULL THEN NULL ELSE _idempotency_key || ':ugx' END,
    'USD', NULL);

  _foreign_id := public.record_momo_transaction(
    _network, 'withdrawal', _foreign_ugx, 0, _branch_id, _customer_id,
    _customer_ref, _network_ref, _notes, _entry_date,
    CASE WHEN _idempotency_key IS NULL THEN NULL ELSE _idempotency_key || ':foreign' END,
    _foreign_currency, _foreign_amount);

  RETURN jsonb_build_object('ugx', _ugx_id, 'foreign', _foreign_id);
END;
$function$;
CREATE OR REPLACE FUNCTION public.save_fx_currency(_code text, _name text, _active boolean DEFAULT true, _sort_order integer DEFAULT 100)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  IF _normalised !~ '^[A-Z]{3}$' OR _normalised = 'USD' THEN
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
$function$;
COMMIT;
