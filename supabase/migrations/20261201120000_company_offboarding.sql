-- Offboarding a company: take a copy, then remove it.
--
-- Rules enforced here, not in the UI:
--   * Only platform staff may export or purge a company.
--   * Export is one JSON document containing the company row and every row of
--     every table that carries its company_id. It is the customer's copy before
--     anything is deleted.
--   * Purge requires the company's slug typed back. It discovers the tenant
--     tables from the catalog rather than a hard-coded list, deletes children
--     before parents by retrying after foreign-key refusals, and refuses if rows
--     remain after no progress is possible. The whole purge is one transaction.
--   * Posted ledger rows are immutable. Their triggers are lifted for this
--     transaction only, as reset_company_data() does.
--   * The platform audit trail survives the company. Its company_id is allowed
--     to become null when the company row goes, but no other edit is.

BEGIN;

-- 1. Let a deleted company detach its platform audit rows ---------------------
-- The FK is ON DELETE SET NULL, which is an UPDATE. The append-only trigger
-- must permit exactly that one transition, or deleting any company would fail.

CREATE OR REPLACE FUNCTION private.platform_audit_immutable()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF TG_OP = 'UPDATE'
     AND OLD.company_id IS NOT NULL
     AND NEW.company_id IS NULL
     AND NEW.id = OLD.id
     AND NEW.actor_id IS NOT DISTINCT FROM OLD.actor_id
     AND NEW.actor_email IS NOT DISTINCT FROM OLD.actor_email
     AND NEW.action = OLD.action
     AND NEW.detail IS NOT DISTINCT FROM OLD.detail
     AND NEW.occurred_at = OLD.occurred_at THEN
    RETURN NEW;
  END IF;

  RAISE EXCEPTION 'The platform audit log is append-only.' USING ERRCODE = '42501';
END $$;

-- 2. Export ------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.platform_export_company(_company_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_company public.companies;
  v_out jsonb;
  v_rows jsonb;
  r record;
BEGIN
  IF auth.uid() IS NULL OR NOT private.is_platform_staff() THEN
    RAISE EXCEPTION 'Only platform staff can export a company.' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_company FROM public.companies WHERE id = _company_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'That company no longer exists.' USING ERRCODE = 'P0002';
  END IF;

  v_out := jsonb_build_object(
    'exported_at', now(),
    'company', to_jsonb(v_company)
  );

  FOR r IN
    SELECT c.relname AS tbl
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    JOIN pg_attribute a ON a.attrelid = c.oid AND a.attname = 'company_id' AND NOT a.attisdropped
    WHERE n.nspname = 'public'
      AND c.relkind = 'r'
      AND c.relname <> 'platform_audit_log'
    ORDER BY c.relname
  LOOP
    EXECUTE format(
      'SELECT coalesce(jsonb_agg(to_jsonb(t)), ''[]''::jsonb) FROM public.%I t WHERE t.company_id = $1',
      r.tbl
    ) INTO v_rows USING _company_id;
    v_out := v_out || jsonb_build_object(r.tbl, v_rows);
  END LOOP;

  RETURN v_out;
END $$;

REVOKE ALL ON FUNCTION public.platform_export_company(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.platform_export_company(uuid) TO authenticated, service_role;

-- 3. Purge -------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.platform_purge_company(
  _company_id uuid,
  _confirmation text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_company public.companies;
  v_users uuid[];
  v_progress boolean;
  v_rounds integer := 0;
  v_remaining integer := 0;
  v_deleted jsonb := '{}'::jsonb;
  v_n integer;
  v_total integer := 0;
  r record;
BEGIN
  IF auth.uid() IS NULL OR NOT private.is_platform_staff() THEN
    RAISE EXCEPTION 'Only platform staff can delete a company.' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_company FROM public.companies WHERE id = _company_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'That company no longer exists.' USING ERRCODE = 'P0002';
  END IF;

  IF lower(btrim(coalesce(_confirmation, ''))) <> lower(v_company.slug) THEN
    RAISE EXCEPTION 'Type the company short name to confirm deleting it.' USING ERRCODE = '22023';
  END IF;

  SELECT coalesce(array_agg(id), '{}'::uuid[]) INTO v_users
  FROM public.profiles WHERE company_id = _company_id;

  -- The only legitimate exception to ledger immutability: the company is
  -- leaving and its exported copy is the record that remains.
  FOR r IN
    SELECT * FROM unnest(
      ARRAY['momo_reversals', 'journal_lines', 'journal_entries', 'momo_transactions',
            'fx_transactions', 'expenses', 'incomes', 'currency_transfers'],
      ARRAY['momo_reversals_immutable', 'journal_lines_immutable', 'journal_entries_immutable',
            'momo_transactions_immutable', 'fx_transactions_immutable', 'expenses_immutable',
            'incomes_immutable', 'currency_transfers_immutable']
    ) AS t(tbl, trg)
  LOOP
    BEGIN
      EXECUTE format('ALTER TABLE public.%I DISABLE TRIGGER %I', r.tbl, r.trg);
    EXCEPTION WHEN undefined_table OR undefined_object THEN
      NULL;
    END;
  END LOOP;

  -- No hard-coded dependency order: retry every tenant table until a full pass
  -- deletes nothing. A foreign-key refusal only rolls back that one statement,
  -- so its parent can be deleted on a later pass.
  LOOP
    v_progress := false;

    FOR r IN
      SELECT c.relname AS tbl
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
      JOIN pg_attribute a ON a.attrelid = c.oid AND a.attname = 'company_id' AND NOT a.attisdropped
      WHERE n.nspname = 'public'
        AND c.relkind = 'r'
        AND c.relname <> 'platform_audit_log'
      ORDER BY c.relname
    LOOP
      BEGIN
        EXECUTE format('DELETE FROM public.%I WHERE company_id = $1', r.tbl)
          USING _company_id;
        GET DIAGNOSTICS v_n = ROW_COUNT;
        IF v_n > 0 THEN
          v_progress := true;
          v_total := v_total + v_n;
          v_deleted := v_deleted || jsonb_build_object(
            r.tbl,
            coalesce((v_deleted ->> r.tbl)::int, 0) + v_n
          );
        END IF;
      EXCEPTION WHEN foreign_key_violation THEN
        NULL;
      END;
    END LOOP;

    EXIT WHEN NOT v_progress;

    v_rounds := v_rounds + 1;
    IF v_rounds > 30 THEN
      EXIT;
    END IF;
  END LOOP;

  -- Refuse rather than leave a half-deleted tenant behind. The transaction
  -- rolls back, including the ledger triggers.
  FOR r IN
    SELECT c.relname AS tbl
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    JOIN pg_attribute a ON a.attrelid = c.oid AND a.attname = 'company_id' AND NOT a.attisdropped
    WHERE n.nspname = 'public'
      AND c.relkind = 'r'
      AND c.relname <> 'platform_audit_log'
  LOOP
    BEGIN
      EXECUTE format('SELECT count(*) FROM public.%I WHERE company_id = $1', r.tbl)
        INTO v_n USING _company_id;
      v_remaining := v_remaining + v_n;
    EXCEPTION WHEN undefined_table THEN
      NULL;
    END;
  END LOOP;

  IF v_remaining > 0 THEN
    RAISE EXCEPTION
      'Could not delete every row for this company; % row(s) remain. Nothing was deleted.',
      v_remaining
      USING ERRCODE = '23503';
  END IF;

  DELETE FROM public.companies WHERE id = _company_id;

  -- Sign-ins belong to the company too. Profiles are already gone, so this
  -- removes only the auth records.
  IF cardinality(v_users) > 0 THEN
    DELETE FROM auth.users WHERE id = ANY(v_users);
  END IF;

  RETURN jsonb_build_object(
    'company_id', _company_id,
    'slug', v_company.slug,
    'name', v_company.name,
    'deleted_rows', v_total,
    'deleted_by_table', v_deleted,
    'removed_sign_ins', cardinality(v_users)
  );
END $$;

REVOKE ALL ON FUNCTION public.platform_purge_company(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.platform_purge_company(uuid, text) TO authenticated, service_role;

COMMIT;
