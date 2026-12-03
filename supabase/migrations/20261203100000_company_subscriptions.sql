-- Company subscriptions: the plan and status a platform owner sets per company.
--
-- There is no billing here. Platform staff choose a plan and a status, and every
-- change is written to platform_audit_log by the server function that makes it.
-- Companies can read their own row so they can see their plan; nobody but the
-- service role can write it, so a company cannot change its own plan.

BEGIN;

CREATE TABLE IF NOT EXISTS public.company_subscriptions (
  company_id uuid PRIMARY KEY REFERENCES public.companies(id) ON DELETE CASCADE,
  plan text NOT NULL DEFAULT 'standard',
  status text NOT NULL DEFAULT 'active',
  note text NOT NULL DEFAULT '',
  changed_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT company_subscriptions_plan_valid
    CHECK (plan IN ('trial', 'standard', 'professional', 'enterprise')),
  CONSTRAINT company_subscriptions_status_valid
    CHECK (status IN ('trialing', 'active', 'past_due', 'suspended', 'cancelled')),
  CONSTRAINT company_subscriptions_note_length CHECK (length(note) <= 500)
);

DROP TRIGGER IF EXISTS company_subscriptions_updated ON public.company_subscriptions;
CREATE TRIGGER company_subscriptions_updated BEFORE UPDATE ON public.company_subscriptions
  FOR EACH ROW EXECUTE FUNCTION public.touch_updated_at();

ALTER TABLE public.company_subscriptions ENABLE ROW LEVEL SECURITY;

-- Every existing company starts on the standard plan, active, so the screen is
-- never empty. New companies get a row from the platform server function.
INSERT INTO public.company_subscriptions (company_id)
SELECT c.id FROM public.companies c
ON CONFLICT (company_id) DO NOTHING;

REVOKE ALL ON public.company_subscriptions FROM anon, authenticated;
GRANT SELECT ON public.company_subscriptions TO authenticated;
GRANT ALL ON public.company_subscriptions TO service_role;

DROP POLICY IF EXISTS company_subscriptions_read ON public.company_subscriptions;
CREATE POLICY company_subscriptions_read ON public.company_subscriptions
  FOR SELECT TO authenticated
  USING (company_id = private.current_company_id() OR private.is_platform_staff());

COMMIT;
