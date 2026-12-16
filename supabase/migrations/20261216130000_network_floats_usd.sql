-- Six network floats, with USD as the principal currency.
--
-- The production database never received the network float migrations
-- (20261203180000 through 20261204090000), so saving a network still called
-- the old save_momo_network(), which demanded an existing float account and
-- raised "Choose an active float account". Funding and recording through the
-- float helpers also failed because private.network_float_account() and
-- public.momo_network_floats did not exist.
--
-- This migration brings every database to the six-float model in one step,
-- with USD as the base currency:
--
--   mobile_money   USD (principal), UGX, CDF   money sitting in the network
--   cash           USD (principal), UGX, CDF   money held in hand for the network
--
-- momo_networks.float_account_code stays as the network's mobile money USD
-- float, because transactions and the dashboard resolve it by that column.
-- momo_network_floats is the single source for every float of a network, and
-- momo_currency_floats is retired after its rows are carried over.
--
-- A database built earlier from the repo migrations has the same six-float
-- table but with UGX as the principal currency; the currency labels of its
-- mobile money and cash floats are swapped below so the principal account
-- (the one in each network's own column) becomes USD. The production database
-- has no momo_network_floats table yet, so it is backfilled fresh instead.

BEGIN;

-- 1. One row per network, float type and currency ---------------------------

CREATE TABLE IF NOT EXISTS public.momo_network_floats (
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  network text NOT NULL,
  float_type text NOT NULL CHECK (float_type IN ('mobile_money', 'cash')),
  -- USD is the base currency and has no fx_currencies row, so the currency is
  -- checked by shape and the functions below decide which currencies a
  -- network may actually hold.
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
REVOKE ALL ON public.momo_network_floats FROM anon;
REVOKE INSERT, UPDATE, DELETE ON public.momo_network_floats FROM authenticated;

-- 2. Carry over a UGX-principal float table ---------------------------------
--
-- On a database built from the repo migrations before the USD switch, the
-- mobile money UGX row holds the network's own account. Swap the USD and UGX
-- labels for every float type so that account becomes the mobile money USD
-- float. A fresh table (production) has no rows here.

DO $$
BEGIN
  IF EXISTS (
    SELECT 1
      FROM public.momo_network_floats f
      JOIN public.momo_networks n
        ON n.company_id = f.company_id AND n.code = f.network
     WHERE f.float_type = 'mobile_money'
       AND f.currency = 'UGX'
       AND f.float_account_code = n.float_account_code
  ) THEN
    UPDATE public.momo_network_floats SET currency = 'ZZZ' WHERE currency = 'USD';
    UPDATE public.momo_network_floats SET currency = 'USD' WHERE currency = 'UGX';
    UPDATE public.momo_network_floats SET currency = 'UGX' WHERE currency = 'ZZZ';

    -- The accounts that were labelled as the USD float now hold UGX; give
    -- them the UGX label so the chart of accounts stays truthful.
    UPDATE public.accounts a
       SET name = left(a.name, length(a.name) - 4) || ' UGX',
           updated_at = now()
      FROM public.momo_network_floats f
     WHERE f.company_id = a.company_id
       AND f.float_account_code = a.code
       AND f.currency = 'UGX'
       AND a.name LIKE '% USD';
  END IF;
END $$;

-- 3. Float accounts ---------------------------------------------------------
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

-- 4. Six floats per network -------------------------------------------------
--
-- Called after a network is saved, and on first use of a float account that a
-- network does not have yet. An account is only created when there is no float
-- of that type and currency already. The mobile money USD float takes the
-- account in momo_networks.float_account_code when no other float holds it.

CREATE OR REPLACE FUNCTION private.ensure_momo_network_floats(
  _company uuid,
  _network text
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _name text;
  _main text;
  _type text;
  _currency text;
  _prefix text;
  _code text;
BEGIN
  SELECT n.name, n.float_account_code INTO _name, _main
    FROM public.momo_networks n
   WHERE n.company_id = _company AND n.code = _network;
  IF _name IS NULL THEN
    RAISE EXCEPTION 'Unknown mobile money network';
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

      IF _type = 'mobile_money' AND _currency = 'USD'
         AND _main IS NOT NULL
         AND NOT EXISTS (
           SELECT 1 FROM public.momo_network_floats f
            WHERE f.company_id = _company AND f.float_account_code = _main
         ) THEN
        _code := _main;
      ELSE
        _prefix := CASE _type WHEN 'cash' THEN 'Cash' ELSE 'Mobile money' END;
        _code := private.create_float_account(_company,
          format('%s float — %s%s', _prefix, _name,
                 CASE WHEN _currency = 'USD' THEN '' ELSE ' ' || _currency END),
          format('%s %s float held at branches', _name,
                 CASE _type WHEN 'cash' THEN 'cash' ELSE 'mobile money' END));
      END IF;

      INSERT INTO public.momo_network_floats
        (company_id, network, float_type, currency, float_account_code)
      VALUES (_company, _network, _type, _currency, _code)
      ON CONFLICT (company_id, network, float_type, currency) DO NOTHING;

      -- Keep the network column in step with its mobile money USD float.
      IF _type = 'mobile_money' AND _currency = 'USD' THEN
        UPDATE public.momo_networks
           SET float_account_code = _code, updated_at = now()
         WHERE company_id = _company AND code = _network
           AND float_account_code IS DISTINCT FROM _code;
      END IF;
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

-- 5. Resolving a float ------------------------------------------------------
--
-- A float is addressed by its type and currency. The two-argument helper is
-- kept because record_momo_transaction() and the seven-argument
-- fund_momo_float() resolve the mobile money float through it: both only ever
-- move the network's mobile money float.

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

  -- A network that does not have its floats yet gets them here, on first use,
  -- rather than failing the posting.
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

-- 6. Backfill ---------------------------------------------------------------
--
-- The accounts already in use stay in use: the network's own account becomes
-- its mobile money USD float, and any foreign-currency float keeps the
-- account momo_currency_floats gave it. Then every network gets the floats it
-- is missing.

INSERT INTO public.momo_network_floats
  (company_id, network, float_type, currency, float_account_code)
SELECT DISTINCT ON (n.company_id, n.float_account_code)
       n.company_id, n.code, 'mobile_money', 'USD', n.float_account_code
  FROM public.momo_networks n
 WHERE n.float_account_code IS NOT NULL
   AND NOT EXISTS (
     SELECT 1 FROM public.momo_network_floats x
      WHERE x.company_id = n.company_id
        AND x.network = n.code
        AND x.float_type = 'mobile_money'
        AND x.currency = 'USD'
   )
   AND NOT EXISTS (
     SELECT 1 FROM public.momo_network_floats x
      WHERE x.company_id = n.company_id
        AND x.float_account_code = n.float_account_code
   )
ON CONFLICT (company_id, network, float_type, currency) DO NOTHING;

DO $$
BEGIN
  IF to_regclass('public.momo_currency_floats') IS NOT NULL THEN
    EXECUTE $sql$
      INSERT INTO public.momo_network_floats
        (company_id, network, float_type, currency, float_account_code)
      SELECT DISTINCT ON (f.company_id, f.float_account_code)
             f.company_id, f.network, 'mobile_money', f.currency, f.float_account_code
        FROM public.momo_currency_floats f
       WHERE f.currency <> 'USD'
         AND NOT EXISTS (
           SELECT 1 FROM public.momo_network_floats x
            WHERE x.company_id = f.company_id
              AND x.float_account_code = f.float_account_code
         )
      ON CONFLICT (company_id, network, float_type, currency) DO NOTHING
    $sql$;
  END IF;
END $$;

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

-- 7. Saving a network creates its floats ------------------------------------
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
  _base text;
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
         AND NOT (f.network = _code AND f.float_type = 'mobile_money' AND f.currency = 'USD')
    ) THEN
      RAISE EXCEPTION 'That account already holds another float';
    END IF;
    _base := _float_account_code;
  ELSE
    _base := _current;
  END IF;

  -- The network column is the mobile money USD float and stays required, so a
  -- new network gets its account before the row is written.
  IF _base IS NULL THEN
    _base := private.create_float_account(_company,
      format('Mobile money float — %s', trim(_name)),
      format('%s mobile money float held at branches', trim(_name)));
  END IF;

  INSERT INTO public.momo_networks (company_id, code, name, float_account_code, active, sort_order)
  VALUES (_company, _code, trim(_name), _base, coalesce(_active, true), coalesce(_sort_order, 100))
  ON CONFLICT (company_id, code) DO UPDATE
    SET name = excluded.name,
        float_account_code = coalesce(excluded.float_account_code, public.momo_networks.float_account_code),
        active = excluded.active,
        sort_order = excluded.sort_order,
        updated_at = now();

  PERFORM private.ensure_momo_network_floats(_company, _code);

  -- Moving the mobile money USD float to another active account keeps the
  -- network's own column and the float table in step.
  IF _float_account_code IS NOT NULL AND _float_account_code IS DISTINCT FROM _current THEN
    UPDATE public.momo_network_floats
       SET float_account_code = _float_account_code
     WHERE company_id = _company
       AND network = _code
       AND float_type = 'mobile_money'
       AND currency = 'USD';
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.save_momo_network(text,text,text,boolean,integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_momo_network(text,text,text,boolean,integer) TO authenticated;

-- 8. The Congolese franc stays active and cannot be deleted ----------------
--
-- Every network holds a CDF float, so dropping its fx_currencies row or
-- deactivating it would take CDF out of every Add float picker. The USD base
-- check from the base-currency migration stays in place.

CREATE OR REPLACE FUNCTION public.save_fx_currency(
  _code text,
  _name text,
  _active boolean DEFAULT true,
  _sort_order integer DEFAULT 100
) RETURNS void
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
  IF _normalised !~ '^[A-Z]{3}$' OR _normalised = 'USD' THEN
    RAISE EXCEPTION 'Use a three letter currency code such as AED, and not the base currency';
  END IF;
  IF length(trim(coalesce(_name,''))) < 2 THEN
    RAISE EXCEPTION 'Give the currency a name';
  END IF;
  IF _normalised = 'CDF' AND NOT coalesce(_active, true) THEN
    RAISE EXCEPTION 'The Congolese franc stays active: every network holds a CDF float';
  END IF;

  INSERT INTO public.fx_currencies (company_id, code, name, active, sort_order)
  VALUES (_company, _normalised, trim(_name), coalesce(_active, true), coalesce(_sort_order, 100))
  ON CONFLICT (company_id, code) DO UPDATE
    SET name = excluded.name,
        active = excluded.active,
        sort_order = excluded.sort_order,
        updated_at = now();
END;
$$;

REVOKE ALL ON FUNCTION public.save_fx_currency(text,text,boolean,integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_fx_currency(text,text,boolean,integer) TO authenticated;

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
