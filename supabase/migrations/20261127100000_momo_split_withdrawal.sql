-- A withdrawal paid partly in UGX and partly in a foreign currency (for example
-- USD), recorded in one transaction. Each currency leg posts through
-- record_momo_transaction, so each float is debited for what it paid out and
-- every check (branch, float, staff float, rate) still applies. The commission
-- is charged once, on the total UGX value, and taken from the UGX leg.
CREATE OR REPLACE FUNCTION public.record_momo_withdrawal_split(
  _network text,
  _branch_id uuid,
  _ugx_amount numeric(20,2),
  _commission numeric(20,2),
  _foreign_currency text,
  _foreign_amount numeric(20,2),
  _customer_id uuid DEFAULT NULL,
  _customer_ref text DEFAULT '',
  _network_ref text DEFAULT '',
  _notes text DEFAULT '',
  _entry_date date DEFAULT NULL,
  _idempotency_key text DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _foreign_ugx numeric(20,2);
  _rate numeric(18,6);
  _ugx_id uuid;
  _foreign_id uuid;
BEGIN
  IF _foreign_currency IS NULL OR _foreign_currency !~ '^[A-Z]{3}$' OR _foreign_currency = 'UGX' THEN
    RAISE EXCEPTION 'Choose a foreign currency for the split';
  END IF;
  IF _foreign_amount IS NULL OR _foreign_amount <= 0 THEN
    RAISE EXCEPTION 'Foreign amount must be greater than zero';
  END IF;
  IF _ugx_amount IS NULL OR _ugx_amount <= 0 THEN
    RAISE EXCEPTION 'UGX amount must be greater than zero';
  END IF;

  -- Value the foreign leg at the same published buy rate record_momo_transaction
  -- uses, so the commission base is the true total in UGX.
  SELECT r.buy_rate INTO _rate
    FROM public.fx_rates r
   WHERE r.currency = _foreign_currency
     AND r.effective_from <= coalesce(_entry_date, current_date)
   ORDER BY r.effective_from DESC, r.created_at DESC
   LIMIT 1;
  IF _rate IS NULL THEN
    RAISE EXCEPTION 'No published rate for %', _foreign_currency;
  END IF;
  _foreign_ugx := round(_foreign_amount * _rate, 0);

  IF _commission IS NULL OR _commission < 0 THEN
    RAISE EXCEPTION 'Commission cannot be negative';
  END IF;

  -- The UGX leg carries the single commission and must stay above it.
  _ugx_id := public.record_momo_transaction(
    _network, 'withdrawal', _ugx_amount, _commission, _branch_id, _customer_id,
    _customer_ref, _network_ref, _notes, _entry_date,
    CASE WHEN _idempotency_key IS NULL THEN NULL ELSE _idempotency_key || ':ugx' END,
    'UGX', NULL);

  _foreign_id := public.record_momo_transaction(
    _network, 'withdrawal', _foreign_ugx, 0, _branch_id, _customer_id,
    _customer_ref, _network_ref, _notes, _entry_date,
    CASE WHEN _idempotency_key IS NULL THEN NULL ELSE _idempotency_key || ':foreign' END,
    _foreign_currency, _foreign_amount);

  RETURN jsonb_build_object('ugx', _ugx_id, 'foreign', _foreign_id);
END;
$$;

REVOKE ALL ON FUNCTION public.record_momo_withdrawal_split(text,uuid,numeric,numeric,text,numeric,uuid,text,text,text,date,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_momo_withdrawal_split(text,uuid,numeric,numeric,text,numeric,uuid,text,text,text,date,text) TO authenticated;
