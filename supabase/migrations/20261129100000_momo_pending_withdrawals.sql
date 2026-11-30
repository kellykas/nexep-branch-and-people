-- Pending mobile money withdrawals.
--
-- A customer can leave a withdrawal to be collected later (same day, next day,
-- or much later). Creating one posts NOTHING: no journal entry, no float or cash
-- movement. The money moves only when staff confirm the collection, which posts
-- a normal withdrawal through record_momo_transaction() on the collection date.
--
-- Rules enforced here, not in the UI:
--   * Pending rows are written only by the functions below. Clients can read them
--     within their branch scope and cannot insert, update or delete.
--   * A pending row moves once: pending -> collected (linked to the posted
--     transaction) or pending -> cancelled (reason kept). Nothing else changes.
--   * Collection reuses record_momo_transaction(), so the same validation, float
--     and commission rules apply. The posting is idempotent per pending row.
--   * UGX only. The cash obligation is in shillings; the amount is fixed at
--     creation and never revalued.

CREATE TABLE IF NOT EXISTS public.momo_pending_withdrawals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  network text NOT NULL REFERENCES public.momo_networks(code),
  amount numeric(20,2) NOT NULL CHECK (amount > 0),
  commission numeric(20,2) NOT NULL DEFAULT 0 CHECK (commission >= 0),
  branch_id uuid NOT NULL REFERENCES public.branches(id),
  customer_id uuid REFERENCES public.customers(id) ON DELETE SET NULL,
  customer_ref text NOT NULL DEFAULT '',
  network_ref text NOT NULL DEFAULT '',
  notes text NOT NULL DEFAULT '',
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','collected','cancelled')),
  momo_transaction_id uuid UNIQUE REFERENCES public.momo_transactions(id),
  collected_at timestamptz,
  collected_by uuid REFERENCES auth.users(id),
  cancelled_at timestamptz,
  cancelled_by uuid REFERENCES auth.users(id),
  cancel_reason text NOT NULL DEFAULT '',
  created_by uuid DEFAULT auth.uid() REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT momo_pending_commission_below_amount CHECK (commission < amount),
  CONSTRAINT momo_pending_text_lengths_valid CHECK (
    length(customer_ref) <= 80
    AND length(network_ref) <= 40
    AND length(notes) <= 300
    AND length(cancel_reason) <= 300
  ),
  CONSTRAINT momo_pending_status_consistent CHECK (
    (status = 'pending' AND momo_transaction_id IS NULL AND collected_at IS NULL AND cancelled_at IS NULL)
    OR (status = 'collected' AND momo_transaction_id IS NOT NULL AND collected_at IS NOT NULL AND cancelled_at IS NULL)
    OR (status = 'cancelled' AND momo_transaction_id IS NULL AND collected_at IS NULL AND cancelled_at IS NOT NULL)
  )
);

CREATE INDEX IF NOT EXISTS momo_pending_withdrawals_status_idx
  ON public.momo_pending_withdrawals (status, created_at DESC);
CREATE INDEX IF NOT EXISTS momo_pending_withdrawals_branch_idx
  ON public.momo_pending_withdrawals (branch_id);

ALTER TABLE public.momo_pending_withdrawals ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS momo_pending_read ON public.momo_pending_withdrawals;
CREATE POLICY momo_pending_read ON public.momo_pending_withdrawals FOR SELECT TO authenticated USING (
  (private.can_view_all_branches()
   OR EXISTS (
     SELECT 1 FROM public.branch_assignments a
     WHERE a.branch_id = momo_pending_withdrawals.branch_id AND a.user_id = auth.uid()
   ))
  AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.active)
);

GRANT SELECT ON public.momo_pending_withdrawals TO authenticated;
GRANT ALL ON public.momo_pending_withdrawals TO service_role;
REVOKE INSERT, UPDATE, DELETE ON public.momo_pending_withdrawals FROM authenticated, anon;

-- Shared access check: the same branch scope as record_momo_transaction().
CREATE OR REPLACE FUNCTION private.assert_momo_pending_access(_branch_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _uid uuid := auth.uid();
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
  IF NOT (private.is_staff_admin() OR private.has_role(_uid,'general_manager')
          OR EXISTS (SELECT 1 FROM public.branch_assignments a WHERE a.branch_id = _branch_id AND a.user_id = _uid)) THEN
    RAISE EXCEPTION 'Not assigned to this branch';
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION private.assert_momo_pending_access(uuid) FROM PUBLIC, anon, authenticated;

-- Hold a withdrawal for later collection. Posts nothing to the ledger.
CREATE OR REPLACE FUNCTION public.create_pending_momo_withdrawal(
  _network text,
  _amount numeric(20,2),
  _commission numeric(20,2),
  _branch_id uuid,
  _customer_id uuid DEFAULT NULL,
  _customer_ref text DEFAULT '',
  _network_ref text DEFAULT '',
  _notes text DEFAULT ''
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _uid uuid := auth.uid();
  _id uuid;
BEGIN
  PERFORM private.assert_momo_pending_access(_branch_id);

  IF _amount IS NULL OR _amount <= 0 THEN
    RAISE EXCEPTION 'Amount must be greater than zero';
  END IF;
  IF _commission IS NULL OR _commission < 0 THEN
    RAISE EXCEPTION 'Commission cannot be negative';
  END IF;
  IF _commission >= _amount THEN
    RAISE EXCEPTION 'Commission must be less than the withdrawal amount';
  END IF;
  IF length(coalesce(_customer_ref,'')) > 80
     OR length(coalesce(_network_ref,'')) > 40
     OR length(coalesce(_notes,'')) > 300 THEN
    RAISE EXCEPTION 'One of the text fields is too long';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.branches b WHERE b.id = _branch_id AND b.active) THEN
    RAISE EXCEPTION 'Invalid or inactive branch';
  END IF;
  IF _customer_id IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public.customers c WHERE c.id = _customer_id) THEN
    RAISE EXCEPTION 'Unknown customer';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.momo_networks n WHERE n.code = _network AND n.active) THEN
    RAISE EXCEPTION 'Unknown or inactive mobile money network';
  END IF;

  INSERT INTO public.momo_pending_withdrawals
    (network, amount, commission, branch_id, customer_id, customer_ref, network_ref, notes, created_by)
  VALUES
    (_network, _amount, _commission, _branch_id, _customer_id, trim(coalesce(_customer_ref,'')),
     trim(coalesce(_network_ref,'')), trim(coalesce(_notes,'')), _uid)
  RETURNING id INTO _id;

  RETURN _id;
END;
$$;

REVOKE ALL ON FUNCTION public.create_pending_momo_withdrawal(text,numeric,numeric,uuid,uuid,text,text,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_pending_momo_withdrawal(text,numeric,numeric,uuid,uuid,text,text,text) TO authenticated;

-- Confirm that the customer collected the cash. Posts the withdrawal on the day
-- of collection, through the same posting rules as an immediate withdrawal.
CREATE OR REPLACE FUNCTION public.collect_pending_momo_withdrawal(_pending_id uuid)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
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
    NULL, 'momo_pending:' || _row.id::text, 'UGX', NULL);

  UPDATE public.momo_pending_withdrawals
     SET status = 'collected',
         momo_transaction_id = _momo_id,
         collected_at = now(),
         collected_by = _uid
   WHERE id = _row.id;

  RETURN _momo_id;
END;
$$;

REVOKE ALL ON FUNCTION public.collect_pending_momo_withdrawal(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.collect_pending_momo_withdrawal(uuid) TO authenticated;

-- Drop a held withdrawal that will never be collected. Posts nothing; the
-- reason is kept so the record stays explainable.
CREATE OR REPLACE FUNCTION public.cancel_pending_momo_withdrawal(_pending_id uuid, _reason text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _uid uuid := auth.uid();
  _row public.momo_pending_withdrawals%ROWTYPE;
  _text text := trim(coalesce(_reason, ''));
BEGIN
  IF length(_text) < 3 OR length(_text) > 300 THEN
    RAISE EXCEPTION 'Give a reason between 3 and 300 characters';
  END IF;

  SELECT * INTO _row FROM public.momo_pending_withdrawals WHERE id = _pending_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pending withdrawal not found';
  END IF;

  PERFORM private.assert_momo_pending_access(_row.branch_id);

  IF _row.status <> 'pending' THEN
    RAISE EXCEPTION 'This withdrawal is already %', _row.status;
  END IF;

  UPDATE public.momo_pending_withdrawals
     SET status = 'cancelled',
         cancelled_at = now(),
         cancelled_by = _uid,
         cancel_reason = _text
   WHERE id = _row.id;
END;
$$;

REVOKE ALL ON FUNCTION public.cancel_pending_momo_withdrawal(uuid,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_pending_momo_withdrawal(uuid,text) TO authenticated;
