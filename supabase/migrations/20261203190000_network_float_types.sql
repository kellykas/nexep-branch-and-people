-- Two float types per network, each in three currencies.
--
-- A network held one float account (a single UGX account) plus a lazily created
-- account per foreign currency, kept in momo_currency_floats. That made the
-- network's money and the cash an agent keeps in hand the same thing, and left
-- the UGX float outside the per-currency table because fx_currencies has no UGX
-- row for it to reference.
--
-- Now every network holds six floats, all of them asset accounts in the same
-- ledger:
--
--   mobile_money   USD (principal), UGX, CDF   money sitting in the network
--   cash           USD (principal), UGX, CDF   money held in hand for the network
--
-- momo_network_floats is the single source for that mapping. The existing
-- per-currency accounts are carried over unchanged, so no posted entry moves.
-- momo_networks.float_account_code stays as the UGX mobile money float, because
-- transactions and the dashboard already resolve it by that column.
--
-- Transactions keep moving the mobile money float only; a cash float is funded
-- and balanced separately through Add float, choosing the cash type.

BEGIN;

-- 1. One row per network, float type and currency ---------------------------

CREATE TABLE IF NOT EXISTS public.momo_network_floats (
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  network text NOT NULL,
  float_type text NOT NULL CHECK (float_type IN ('mobile_money', 'cash')),
  -- UGX has no fx_currencies row, so the currency is checked by shape and the
  -- functions below decide which currencies a network may actually hold.
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  float_account_code text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (company_id, network, float_type, currency),
  -- One account is one float: two floats may never post to the same balance.
  CONSTRAINT momo_network_floats_company_account_key UNIQUE (company_id, float_account_code),
  CONSTRAINT momo_network_floats_company_network_fkey
    FOREIGN KEY (company_id, network)
    REFERENCES public.momo_networks (company_id, code) ON DELETE CASCADE,
  CONSTRAINT momo_network_floats_company_float_account_fkey
    FOREIGN KEY (company_id, float_account_code)
    REFERENCES public.accounts (company_id, code)
);

ALTER TABLE public.momo_network_floats ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS momo_network_floats_read ON public.momo_network_floats;
CREATE POLICY momo_network_floats_read ON public.momo_network_floats FOR SELECT TO authenticated USING (
  EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.active)
);

-- Same isolation rule as every other tenant table (it ANDs with the rule above).
DROP POLICY IF EXISTS company_isolation ON public.momo_network_floats;
CREATE POLICY company_isolation ON public.momo_network_floats
  AS RESTRICTIVE FOR ALL TO authenticated
  USING (company_id = private.current_company_id() OR private.is_platform_staff())
  WITH CHECK (company_id = private.current_company_id() OR private.is_platform_staff());

GRANT SELECT ON public.momo_network_floats TO authenticated;
GRANT ALL ON public.momo_network_floats TO service_role;
REVOKE INSERT, UPDATE, DELETE ON public.momo_network_floats FROM authenticated, anon;

-- 2. Float accounts ---------------------------------------------------------
--
-- One helper creates an asset account inside a named company, below 2000 so it
-- never collides with the standard chart. The existing mobile money helper
-- keeps its signature and layering, and now shares this code.

CREATE OR REPLACE FUNCTION private.create_float_account(
  _company uuid,
  _name text,
  _description text DEFAULT ''
) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _label text := trim(_name);
  _existing text;
  _next integer := 1130;
BEGIN
  IF _company IS NULL THEN
    RAISE EXCEPTION 'No company context for this action';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('findesk.momo_float_account'));

  -- Reuse a same-named account only while no float holds it: one account is
  -- one float, so a second network with the same display name gets its own.
  SELECT a.code INTO _existing
    FROM public.accounts a
   WHERE a.company_id = _company
     AND a.name = _label
     AND a.type = 'asset'
     AND NOT EXISTS (
       SELECT 1 FROM public.momo_network_floats f
        WHERE f.company_id = a.company_id AND f.float_account_code = a.code
     )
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
          coalesce(nullif(trim(_description), ''), format('%s float held at branches', _label)),
          true);

  RETURN _next::text;
END;
$$;

CREATE OR REPLACE FUNCTION private.create_float_account(
  _name text,
  _description text DEFAULT ''
) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  RETURN private.create_float_account(private.current_company_id(), _name, _description);
END;
$$;

CREATE OR REPLACE FUNCTION private.create_momo_float_account(_name text)
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  RETURN private.create_float_account(
    format('Mobile money float — %s', trim(_name)),
    format('%s mobile money float held at branches', trim(_name)));
END;
$$;

REVOKE ALL ON FUNCTION private.create_float_account(uuid,text,text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.create_float_account(text,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.create_momo_float_account(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.create_float_account(text,text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION private.create_momo_float_account(text) TO authenticated, service_role;

-- 3. Six floats per network -------------------------------------------------
--
-- Called after a network is saved, and on first use of a float account that a
-- network added before this migration does not have yet. An account is only
-- created when there is no float of that type and currency already.

CREATE OR REPLACE FUNCTION private.ensure_momo_network_floats(
  _company uuid,
  _network text
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _name text;
  _ugx text;
  _type text;
  _currency text;
  _prefix text;
  _code text;
BEGIN
  SELECT n.name, n.float_account_code INTO _name, _ugx
    FROM public.momo_networks n
   WHERE n.company_id = _company AND n.code = _network;
  IF _name IS NULL THEN
    RAISE EXCEPTION 'Unknown mobile money network';
  END IF;

  -- The UGX mobile money float keeps whatever account the network already had.
  IF _ugx IS NULL THEN
    _ugx := private.create_float_account(_company,
      format('Mobile money float — %s', _name),
      format('%s mobile money float held at branches', _name));
    UPDATE public.momo_networks
       SET float_account_code = _ugx, updated_at = now()
     WHERE company_id = _company AND code = _network;
  END IF;

  FOREACH _type IN ARRAY ARRAY['mobile_money', 'cash'] LOOP
    FOREACH _currency IN ARRAY ARRAY['USD', 'UGX', 'CDF'] LOOP
      SELECT f.float_account_code INTO _code
        FROM public.momo_network_floats f
       WHERE f.company_id = _company
         AND f.network = _network
         AND f.float_type = _type
         AND f.currency = _currency;
      CONTINUE WHEN _code IS NOT NULL;

      IF _type = 'mobile_money' AND _currency = 'UGX' THEN
        _code := _ugx;
      ELSE
        _prefix := CASE _type WHEN 'cash' THEN 'Cash' ELSE 'Mobile money' END;
        _code := private.create_float_account(_company,
          format('%s float — %s%s', _prefix, _name,
                 CASE WHEN _currency = 'UGX' THEN '' ELSE ' ' || _currency END),
          format('%s %s float held at branches', _name,
                 CASE _type WHEN 'cash' THEN 'cash' ELSE 'mobile money' END));
      END IF;

      INSERT INTO public.momo_network_floats
        (company_id, network, float_type, currency, float_account_code)
      VALUES (_company, _network, _type, _currency, _code)
      ON CONFLICT (company_id, network, float_type, currency) DO NOTHING;
    END LOOP;
  END LOOP;
END;
$$;

CREATE OR REPLACE FUNCTION private.ensure_momo_network_floats(_network text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM private.ensure_momo_network_floats(private.current_company_id(), _network);
END;
$$;

REVOKE ALL ON FUNCTION private.ensure_momo_network_floats(uuid,text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.ensure_momo_network_floats(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.ensure_momo_network_floats(text) TO authenticated, service_role;

-- 4. Resolving a float ------------------------------------------------------
--
-- A float is addressed by its type and currency. The two-argument helper is
-- kept because record_momo_transaction() resolves the mobile money float
-- through it: a transaction only ever moves the network's mobile money float.

CREATE OR REPLACE FUNCTION private.network_float_account(
  _network text,
  _float_type text,
  _currency text
) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _company uuid := private.current_company_id();
  _code text;
BEGIN
  IF _company IS NULL THEN
    RAISE EXCEPTION 'No company context for this action';
  END IF;
  IF _float_type IS NULL OR _float_type NOT IN ('mobile_money', 'cash') THEN
    RAISE EXCEPTION 'Unknown float type';
  END IF;
  IF _currency IS NULL OR _currency !~ '^[A-Z]{3}$' THEN
    RAISE EXCEPTION 'Unknown currency';
  END IF;

  SELECT f.float_account_code INTO _code
    FROM public.momo_network_floats f
   WHERE f.company_id = _company
     AND f.network = _network
     AND f.float_type = _float_type
     AND f.currency = _currency;
  IF _code IS NOT NULL THEN
    RETURN _code;
  END IF;

  -- A network added before this migration has its floats created here, on
  -- first use, rather than failing the posting.
  PERFORM private.ensure_momo_network_floats(_company, _network);

  SELECT f.float_account_code INTO _code
    FROM public.momo_network_floats f
   WHERE f.company_id = _company
     AND f.network = _network
     AND f.float_type = _float_type
     AND f.currency = _currency;
  IF _code IS NULL THEN
    RAISE EXCEPTION 'No % float for % in %', _float_type, _network, _currency;
  END IF;
  RETURN _code;
END;
$$;

CREATE OR REPLACE FUNCTION private.momo_float_account(_network text, _currency text)
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  RETURN private.network_float_account(_network, 'mobile_money', _currency);
END;
$$;

REVOKE ALL ON FUNCTION private.network_float_account(text,text,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.momo_float_account(text,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.network_float_account(text,text,text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION private.momo_float_account(text,text) TO authenticated, service_role;

-- 5. Backfill ---------------------------------------------------------------
--
-- The accounts already in use stay in use: the UGX float keeps the network's
-- own account, and a foreign-currency float keeps the account
-- momo_currency_floats gave it. The UGX rows go first because older data could
-- point a currency row at the same account as the network's UGX float; the UGX
-- float wins that account and the currency float is recreated below.

INSERT INTO public.momo_network_floats
  (company_id, network, float_type, currency, float_account_code)
SELECT DISTINCT ON (n.company_id, n.float_account_code)
       n.company_id, n.code, 'mobile_money', 'UGX', n.float_account_code
  FROM public.momo_networks n
 WHERE n.float_account_code IS NOT NULL
ON CONFLICT (company_id, network, float_type, currency) DO NOTHING;

INSERT INTO public.momo_network_floats
  (company_id, network, float_type, currency, float_account_code)
SELECT DISTINCT ON (f.company_id, f.float_account_code)
       f.company_id, f.network, 'mobile_money', f.currency, f.float_account_code
  FROM public.momo_currency_floats f
 WHERE f.currency <> 'UGX'
   AND NOT EXISTS (
     SELECT 1 FROM public.momo_network_floats x
      WHERE x.company_id = f.company_id
        AND x.float_account_code = f.float_account_code
   )
ON CONFLICT (company_id, network, float_type, currency) DO NOTHING;

-- Then every network gets the floats it is missing: USD, UGX and CDF for cash,
-- and USD and CDF for mobile money where it had no foreign float yet.
DO $$
DECLARE
  _row record;
BEGIN
  FOR _row IN SELECT n.company_id, n.code FROM public.momo_networks n LOOP
    PERFORM private.ensure_momo_network_floats(_row.company_id, _row.code);
  END LOOP;
END $$;

-- momo_currency_floats is fully carried over, so it is no longer a second
-- source of truth for which account a float posts to.
DROP TABLE IF EXISTS public.momo_currency_floats;

-- 6. Saving a network creates its floats ------------------------------------
--
-- The float account argument stays in the signature for existing callers, but
-- it is now optional: the database creates the six accounts, so the add form
-- no longer chooses one.

CREATE OR REPLACE FUNCTION public.save_momo_network(
  _code text,
  _name text,
  _float_account_code text DEFAULT NULL,
  _active boolean DEFAULT true,
  _sort_order integer DEFAULT 100
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _company uuid := private.current_company_id();
  _current text;
  _ugx text;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF _company IS NULL THEN
    RAISE EXCEPTION 'No company context for this action';
  END IF;
  IF NOT private.can_manage_reference() THEN
    RAISE EXCEPTION 'Forbidden: your roles cannot change mobile money networks';
  END IF;
  IF _code IS NULL OR _code !~ '^[a-z0-9_]{2,20}$' THEN
    RAISE EXCEPTION 'Use a short lowercase code such as mpesa';
  END IF;
  IF length(trim(coalesce(_name,''))) < 2 THEN
    RAISE EXCEPTION 'Give the network a name';
  END IF;

  SELECT n.float_account_code INTO _current
    FROM public.momo_networks n
   WHERE n.company_id = _company AND n.code = _code;

  IF _float_account_code IS NOT NULL THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.accounts a
      WHERE a.company_id = _company AND a.code = _float_account_code AND a.active
    ) THEN
      RAISE EXCEPTION 'Choose an active float account';
    END IF;
    IF EXISTS (
      SELECT 1 FROM public.momo_network_floats f
       WHERE f.company_id = _company
         AND f.float_account_code = _float_account_code
         AND NOT (f.network = _code AND f.float_type = 'mobile_money' AND f.currency = 'UGX')
    ) THEN
      RAISE EXCEPTION 'That account already holds another float';
    END IF;
    _ugx := _float_account_code;
  ELSE
    _ugx := _current;
  END IF;

  -- The network column is the mobile money UGX float and stays required, so a
  -- new network gets its account before the row is written.
  IF _ugx IS NULL THEN
    _ugx := private.create_float_account(_company,
      format('Mobile money float — %s', trim(_name)),
      format('%s mobile money float held at branches', trim(_name)));
  END IF;

  INSERT INTO public.momo_networks (company_id, code, name, float_account_code, active, sort_order)
  VALUES (_company, _code, trim(_name), _ugx, coalesce(_active, true), coalesce(_sort_order, 100))
  ON CONFLICT (company_id, code) DO UPDATE
    SET name = excluded.name,
        float_account_code = coalesce(excluded.float_account_code, public.momo_networks.float_account_code),
        active = excluded.active,
        sort_order = excluded.sort_order,
        updated_at = now();

  PERFORM private.ensure_momo_network_floats(_company, _code);

  -- Moving the UGX mobile money float to another active account keeps the
  -- network's own column and the float table in step.
  IF _float_account_code IS NOT NULL AND _float_account_code IS DISTINCT FROM _current THEN
    UPDATE public.momo_network_floats
       SET float_account_code = _float_account_code
     WHERE company_id = _company
       AND network = _code
       AND float_type = 'mobile_money'
       AND currency = 'UGX';
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.save_momo_network(text,text,text,boolean,integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_momo_network(text,text,text,boolean,integer) TO authenticated;

-- 7. Funding a float of either type -----------------------------------------
--
-- fund_momo_float() keeps its name (the Add float dialog posts through it) and
-- gains the float type. The seven-argument form is replaced, so a caller that
-- does not send a type funds the mobile money float, as before.

DROP FUNCTION IF EXISTS public.fund_momo_float(text,text,numeric,text,uuid,text,text);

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

  -- A currency has to exist for the company before a float can hold it. CDF is
  -- seeded for existing companies and created here for new ones.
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
