-- Forex is no longer offered on the public request form. New requests may only
-- use the services still offered. Existing rows that already carry 'forex' keep
-- their stored value: the new constraint is NOT VALID, so PostgreSQL checks only
-- rows inserted or updated after this migration and does not re-scan old ones.
ALTER TABLE public.service_requests
  DROP CONSTRAINT IF EXISTS service_requests_service_valid;

ALTER TABLE public.service_requests
  ADD CONSTRAINT service_requests_service_valid CHECK (
    service IN ('mobile_money', 'cash_transfer', 'account', 'other')
  ) NOT VALID;
