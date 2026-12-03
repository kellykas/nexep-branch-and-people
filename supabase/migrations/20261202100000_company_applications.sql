-- Company subscription requests.
--
-- A business that wants a FinDesk portal applies from a public page. The
-- applicant has no account, so the table itself is closed to every client role:
-- submitting goes through one validated security-definer function, and reading
-- the queue is reserved for platform staff. The approve/reject decision runs in
-- the platform server functions, because approving must create the owner's
-- sign-in (auth.users) before company_provisioning can attach a tenant to it.
--
-- Approving never bypasses tenant isolation: it calls the same
-- provision_company() the platform screen already uses, so the new company gets
-- its own books, settings, staff and RLS boundary from the start.

BEGIN;

CREATE TABLE IF NOT EXISTS public.company_applications (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_name text NOT NULL,
  contact_name text NOT NULL,
  email text NOT NULL,
  phone text NOT NULL DEFAULT '',
  staff_count text NOT NULL DEFAULT '',
  message text NOT NULL DEFAULT '',
  status text NOT NULL DEFAULT 'pending',
  company_id uuid REFERENCES public.companies(id) ON DELETE SET NULL,
  decision_note text NOT NULL DEFAULT '',
  reviewed_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  reviewed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT company_applications_status_valid
    CHECK (status IN ('pending', 'approved', 'rejected')),
  CONSTRAINT company_applications_name_valid
    CHECK (length(btrim(company_name)) BETWEEN 2 AND 80),
  CONSTRAINT company_applications_contact_valid
    CHECK (length(btrim(contact_name)) BETWEEN 2 AND 80),
  CONSTRAINT company_applications_email_valid
    CHECK (email = lower(btrim(email)) AND email ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$')
);

DROP TRIGGER IF EXISTS company_applications_updated ON public.company_applications;
CREATE TRIGGER company_applications_updated BEFORE UPDATE ON public.company_applications
  FOR EACH ROW EXECUTE FUNCTION public.touch_updated_at();

-- One open request per address: a duplicate is an applicant refreshing the form,
-- not a second company. Reviewed rows stay so the trail is readable.
CREATE UNIQUE INDEX IF NOT EXISTS company_applications_one_open_email
  ON public.company_applications (lower(email))
  WHERE status = 'pending';

CREATE INDEX IF NOT EXISTS company_applications_queue_idx
  ON public.company_applications (status, created_at DESC);

ALTER TABLE public.company_applications ENABLE ROW LEVEL SECURITY;

-- Deny by default: the public function and the platform functions are the only
-- ways in, and neither exposes another applicant's phone number or note.
REVOKE ALL ON public.company_applications FROM anon, authenticated;
GRANT ALL ON public.company_applications TO service_role;

-- Public: submit one application --------------------------------------------

CREATE OR REPLACE FUNCTION public.submit_company_application(
  _company_name text,
  _contact_name text,
  _email text,
  _phone text,
  _staff_count text,
  _message text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _clean_company text := btrim(COALESCE(_company_name, ''));
  _clean_contact text := btrim(COALESCE(_contact_name, ''));
  _clean_email text := lower(btrim(COALESCE(_email, '')));
  _clean_phone text := btrim(COALESCE(_phone, ''));
  _clean_staff text := btrim(COALESCE(_staff_count, ''));
  _clean_message text := btrim(COALESCE(_message, ''));
  _row public.company_applications;
BEGIN
  IF length(_clean_company) < 2 OR length(_clean_company) > 80 THEN
    RAISE EXCEPTION 'Enter the name of your company.';
  END IF;
  IF length(_clean_contact) < 2 OR length(_clean_contact) > 80 THEN
    RAISE EXCEPTION 'Enter the name of the person we should reply to.';
  END IF;
  IF length(_clean_email) > 160 OR _clean_email !~* '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' THEN
    RAISE EXCEPTION 'Enter a work email address we can reach you on.';
  END IF;
  IF _clean_phone <> '' AND _clean_phone !~ '^[0-9+ ()-]{7,20}$' THEN
    RAISE EXCEPTION 'That phone number does not look right.';
  END IF;
  IF length(_clean_staff) > 40 THEN
    RAISE EXCEPTION 'Keep the team size short.';
  END IF;
  IF length(_clean_message) > 1500 THEN
    RAISE EXCEPTION 'Keep the message under 1500 characters.';
  END IF;

  -- Two applications an hour from one address is enough for a real business and
  -- useless for a form-filling script.
  IF (
    SELECT count(*) FROM public.company_applications a
    WHERE a.email = _clean_email AND a.created_at > now() - interval '1 hour'
  ) >= 2 THEN
    RAISE EXCEPTION 'We already have your details. Wait a little before applying again.';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.company_applications a
    WHERE a.email = _clean_email AND a.status = 'pending'
  ) THEN
    RAISE EXCEPTION 'This email already has a request waiting for review.';
  END IF;

  INSERT INTO public.company_applications
    (company_name, contact_name, email, phone, staff_count, message)
  VALUES
    (_clean_company, _clean_contact, _clean_email, _clean_phone, _clean_staff, _clean_message)
  RETURNING * INTO _row;

  RETURN jsonb_build_object('id', _row.id, 'createdAt', _row.created_at);
END;
$$;

-- Platform: read the queue ---------------------------------------------------

-- Returns one JSON array so the browser makes a single call and never selects
-- from the table. A company administrator who calls this gets an error, not an
-- empty list, so a missing grant cannot look like a quiet screen.
CREATE OR REPLACE FUNCTION public.platform_company_applications()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT private.is_platform_staff() THEN
    RAISE EXCEPTION 'Only platform staff can read company applications.' USING ERRCODE = '42501';
  END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(
      jsonb_build_object(
        'id', a.id,
        'companyName', a.company_name,
        'contactName', a.contact_name,
        'email', a.email,
        'phone', a.phone,
        'staffCount', a.staff_count,
        'message', a.message,
        'status', a.status,
        'companyId', a.company_id,
        'decisionNote', a.decision_note,
        'reviewedAt', a.reviewed_at,
        'createdAt', a.created_at
      )
      ORDER BY (a.status = 'pending') DESC, a.created_at DESC
    )
    FROM public.company_applications a
  ), '[]'::jsonb);
END;
$$;

REVOKE ALL ON FUNCTION public.submit_company_application(text, text, text, text, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.platform_company_applications() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.submit_company_application(text, text, text, text, text, text)
  TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.platform_company_applications() TO authenticated;

COMMIT;
