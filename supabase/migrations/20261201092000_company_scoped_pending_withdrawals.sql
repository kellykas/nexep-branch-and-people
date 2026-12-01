-- Cancelling a held withdrawal closes the row in place, so the composite
-- foreign keys that guard the rest of the posting paths never get a chance to
-- reject a wrong-company write. The function's only access check was the branch
-- guard, and a super admin is "staff admin" for their own company while the
-- branch lookup is company-blind: an Alpha super admin could cancel a Beta
-- withdrawal. Resolve the branch's company first, which lets platform staff
-- through and refuses everyone else outside their own company.

BEGIN;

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

  PERFORM private.resolve_company(_row.branch_id);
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

COMMIT;
