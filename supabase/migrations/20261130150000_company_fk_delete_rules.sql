-- Keep the composite company keys' delete behaviour identical to the original
-- single-column keys they sit beside.
--
-- The composite foreign keys added in 20261130140000 default to NO ACTION. On
-- three columns the original key cascades, so a delete that used to succeed
-- would have started failing:
--
--   * branch_assignments.branch_id and .user_id cascade when a branch or staff
--     profile is deleted — deleting a staff member must still clear their
--     assignments.
--   * service_request_messages.request_id cascades with its request.
--
-- Everything else keeps NO ACTION, which is what the original keys use.

BEGIN;

ALTER TABLE public.branch_assignments
  DROP CONSTRAINT IF EXISTS branch_assignments_branch_id_company_fkey;
ALTER TABLE public.branch_assignments
  ADD CONSTRAINT branch_assignments_branch_id_company_fkey
  FOREIGN KEY (company_id, branch_id) REFERENCES public.branches (company_id, id)
  ON DELETE CASCADE;

ALTER TABLE public.branch_assignments
  DROP CONSTRAINT IF EXISTS branch_assignments_user_id_company_fkey;
ALTER TABLE public.branch_assignments
  ADD CONSTRAINT branch_assignments_user_id_company_fkey
  FOREIGN KEY (company_id, user_id) REFERENCES public.profiles (company_id, id)
  ON DELETE CASCADE;

ALTER TABLE public.service_request_messages
  DROP CONSTRAINT IF EXISTS service_request_messages_request_id_company_fkey;
ALTER TABLE public.service_request_messages
  ADD CONSTRAINT service_request_messages_request_id_company_fkey
  FOREIGN KEY (company_id, request_id) REFERENCES public.service_requests (company_id, id)
  ON DELETE CASCADE;

COMMIT;
