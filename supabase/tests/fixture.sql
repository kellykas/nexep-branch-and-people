-- Two companies, each with its own people, branch, settings and books.
--
-- This is the fixture the tenant regression suite reasons about. It is applied
-- as the database owner (so row level security does not hide anything) after
-- every migration in supabase/migrations. Tests then sign in as the users
-- below and assert that Alpha can never see, change or delete Beta's rows.
--
-- Alpha and Beta are deliberately identical in shape: same branch code, same
-- account codes, same network code, same receipt layout. Anything that leaks
-- therefore leaks because the boundary is broken, not because the data was
-- distinguishable.
--
-- If you add a tenant table, add a row for both companies here: the suite
-- asserts that every table carrying company_id is covered by this fixture, so
-- a new table without a fixture row fails the build instead of going untested.

BEGIN;

-- 1. Companies ------------------------------------------------------------
INSERT INTO public.companies (id, name, legal_name, slug) VALUES
  ('11111111-1111-4111-8111-111111111111', 'Alpha Ltd', 'Alpha Ltd', 'alpha-ltd'),
  ('22222222-2222-4222-8222-222222222222', 'Beta Ltd', 'Beta Ltd', 'beta-ltd');

-- The foundation migration seeds a default "nexep" company. Retire it so the
-- fixture holds exactly the two companies under test; otherwise the number of
-- active companies (and the single-company fallbacks keyed on it) depends on
-- migration history.
UPDATE public.companies SET active = false WHERE slug = 'nexep';

-- The platform rows every real company ends up with: a plan, and the approved
-- application it was created from. Both carry company_id, so the tenant sweep
-- expects both companies here too.
INSERT INTO public.company_subscriptions (company_id, plan, status) VALUES
  ('11111111-1111-4111-8111-111111111111', 'standard', 'active'),
  ('22222222-2222-4222-8222-222222222222', 'standard', 'active');

INSERT INTO public.company_applications (company_name, contact_name, email, status, company_id) VALUES
  ('Alpha Ltd', 'Alpha Founder', 'founder@alpha.test', 'approved', '11111111-1111-4111-8111-111111111111'),
  ('Beta Ltd', 'Beta Founder', 'founder@beta.test', 'approved', '22222222-2222-4222-8222-222222222222');

-- 2. Sign-ins -------------------------------------------------------------
-- Inserting an auth user fires public.create_staff_profile, which reads the
-- company from the invite metadata. That is the real sign-up path, so the
-- fixture goes through it instead of inserting profiles directly.

INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0001', 'alpha.admin@example.test',
   '{"display_name": "Alpha Admin", "company_id": "11111111-1111-4111-8111-111111111111"}'),
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0002', 'alpha.teller@example.test',
   '{"display_name": "Alpha Teller", "company_id": "11111111-1111-4111-8111-111111111111"}'),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0001', 'beta.admin@example.test',
   '{"display_name": "Beta Admin", "company_id": "22222222-2222-4222-8222-222222222222"}'),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0002', 'beta.teller@example.test',
   '{"display_name": "Beta Teller", "company_id": "22222222-2222-4222-8222-222222222222"}'),
  -- Platform staff belong to no company at all.
  ('ffffffff-ffff-4fff-8fff-ffffffff0001', 'platform.owner@example.test', '{}');

UPDATE public.profiles SET
  active = true,
  email = u.email,
  staff_code = u.code,
  phone = '+256700000000',
  id_card_token = u.card
FROM (VALUES
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0001'::uuid, 'alpha.admin@example.test', 'A-001', 'a0000000-0000-4000-8000-00000000000a'::uuid),
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0002'::uuid, 'alpha.teller@example.test', 'A-002', 'a0000000-0000-4000-8000-00000000000b'::uuid),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0001'::uuid, 'beta.admin@example.test', 'B-001', 'b0000000-0000-4000-8000-00000000000a'::uuid),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0002'::uuid, 'beta.teller@example.test', 'B-002', 'b0000000-0000-4000-8000-00000000000b'::uuid),
  ('ffffffff-ffff-4fff-8fff-ffffffff0001'::uuid, 'platform.owner@example.test', 'P-001', 'f0000000-0000-4000-8000-00000000000f'::uuid)
) AS u(id, email, code, card)
WHERE public.profiles.id = u.id;

INSERT INTO public.platform_staff (user_id, role) VALUES
  ('ffffffff-ffff-4fff-8fff-ffffffff0001', 'platform_owner');

-- 3. Roles and branches ---------------------------------------------------

INSERT INTO public.user_roles (company_id, user_id, role) VALUES
  ('11111111-1111-4111-8111-111111111111', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0001', 'super_admin'),
  ('11111111-1111-4111-8111-111111111111', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0002', 'mobile_money_teller'),
  ('22222222-2222-4222-8222-222222222222', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0001', 'super_admin'),
  ('22222222-2222-4222-8222-222222222222', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0002', 'mobile_money_teller');

INSERT INTO public.branches (id, company_id, code, name, address) VALUES
  ('10000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'MAIN', 'Alpha Main', 'Alpha Road'),
  ('10000000-0000-4000-8000-000000000003', '11111111-1111-4111-8111-111111111111', 'UP', 'Alpha Upcountry', 'Alpha Upcountry Road'),
  ('20000000-0000-4000-8000-000000000002', '22222222-2222-4222-8222-222222222222', 'MAIN', 'Beta Main', 'Beta Road'),
  ('20000000-0000-4000-8000-000000000004', '22222222-2222-4222-8222-222222222222', 'UP', 'Beta Upcountry', 'Beta Upcountry Road');

INSERT INTO public.branch_assignments (company_id, user_id, branch_id) VALUES
  ('11111111-1111-4111-8111-111111111111', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0001', '10000000-0000-4000-8000-000000000001'),
  ('11111111-1111-4111-8111-111111111111', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0002', '10000000-0000-4000-8000-000000000001'),
  ('22222222-2222-4222-8222-222222222222', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0001', '20000000-0000-4000-8000-000000000002'),
  ('22222222-2222-4222-8222-222222222222', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0002', '20000000-0000-4000-8000-000000000002');

-- 4. Settings -------------------------------------------------------------

INSERT INTO public.company_settings (company_id, app_name, company_name, address, phone, email, tax_number, receipt_footer) VALUES
  ('11111111-1111-4111-8111-111111111111', 'Alpha Portal', 'Alpha Ltd', 'Alpha Road', '+256700000001', 'hello@alpha.test', 'TIN-ALPHA', 'Alpha footer'),
  ('22222222-2222-4222-8222-222222222222', 'Beta Portal', 'Beta Ltd', 'Beta Road', '+256700000002', 'hello@beta.test', 'TIN-BETA', 'Beta footer');

-- 5. Chart of accounts and currencies -------------------------------------

-- The same standard chart of accounts a real company starts from, so the write
-- paths can post a balanced entry instead of failing on a missing account.
INSERT INTO public.accounts (company_id, code, name, type, normal_balance)
SELECT c.id, v.code, v.name, v.type, v.normal_balance
FROM public.companies c
CROSS JOIN (VALUES
  ('1000', 'Cash', 'asset', 'debit'),
  ('1010', 'Foreign currency holdings', 'asset', 'debit'),
  ('1100', 'Bank', 'asset', 'debit'),
  ('1110', 'Mobile money float — MTN', 'asset', 'debit'),
  ('1120', 'Mobile money float — Airtel', 'asset', 'debit'),
  ('1200', 'Teller advances and imprest', 'asset', 'debit'),
  ('1300', 'Customer receivables', 'asset', 'debit'),
  ('2000', 'Customer payables', 'liability', 'credit'),
  ('2100', 'Accrued expenses', 'liability', 'credit'),
  ('2200', 'Tax payable', 'liability', 'credit'),
  ('3000', 'Owner''s capital', 'equity', 'credit'),
  ('3100', 'Retained earnings', 'equity', 'credit'),
  ('3200', 'Opening balance equity', 'equity', 'credit'),
  ('4000', 'Forex trading income', 'income', 'credit'),
  ('4100', 'Mobile money commission', 'income', 'credit'),
  ('4200', 'Service charges', 'income', 'credit'),
  ('4900', 'Other income', 'income', 'credit'),
  ('5000', 'Salaries and wages', 'expense', 'debit'),
  ('5100', 'Rent', 'expense', 'debit'),
  ('5200', 'Utilities', 'expense', 'debit'),
  ('5300', 'Transport and fuel', 'expense', 'debit'),
  ('5400', 'Licences and regulatory fees', 'expense', 'debit'),
  ('5500', 'Bank charges', 'expense', 'debit'),
  ('5600', 'Cash shortages', 'expense', 'debit'),
  ('5900', 'Miscellaneous expenses', 'expense', 'debit')
) AS v(code, name, type, normal_balance)
WHERE c.id IN ('11111111-1111-4111-8111-111111111111', '22222222-2222-4222-8222-222222222222')
ON CONFLICT (company_id, code) DO NOTHING;

-- Every company keeps its own list. GBP and airtel exist for Beta only, so the
-- reference-data functions can be shown to leave another company's rows alone.

INSERT INTO public.fx_currencies (company_id, code, name) VALUES
  ('11111111-1111-4111-8111-111111111111', 'USD', 'US Dollar'),
  ('11111111-1111-4111-8111-111111111111', 'EUR', 'Euro'),
  ('22222222-2222-4222-8222-222222222222', 'USD', 'US Dollar'),
  ('22222222-2222-4222-8222-222222222222', 'EUR', 'Euro'),
  ('22222222-2222-4222-8222-222222222222', 'GBP', 'Pound Sterling');

INSERT INTO public.fx_rates (company_id, currency, buy_rate, sell_rate) VALUES
  ('11111111-1111-4111-8111-111111111111', 'USD', 3700, 3800),
  ('22222222-2222-4222-8222-222222222222', 'USD', 3700, 3800);

INSERT INTO public.momo_networks (company_id, code, name, float_account_code) VALUES
  ('11111111-1111-4111-8111-111111111111', 'mtn', 'MTN Mobile Money', '1110'),
  ('22222222-2222-4222-8222-222222222222', 'mtn', 'MTN Mobile Money', '1110'),
  ('22222222-2222-4222-8222-222222222222', 'airtel', 'Airtel Money', '1120');

-- Every network holds two floats (mobile money and cash), each in USD, UGX
-- and CDF. The two existing accounts are reused for mobile money UGX; the
-- function creates the other five per network, exactly as the migration does.
SELECT private.ensure_momo_network_floats(n.company_id, n.code)
  FROM public.momo_networks n;

-- 6. Trading rows ---------------------------------------------------------

INSERT INTO public.fx_transactions
  (id, company_id, branch_id, type, currency, foreign_amount, rate, cost_rate,
   ugx_amount, cost_amount, margin, receipt_no, customer_ref, notes, created_by)
VALUES
  ('f1000000-0000-4000-8000-0000000000a1', '11111111-1111-4111-8111-111111111111',
   '10000000-0000-4000-8000-000000000001', 'buy', 'USD', 100, 3800, 3700,
   380000, 370000, 10000, 'A-FX-1', 'alpha-customer', 'Alpha trade',
   'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0002'),
  ('f1000000-0000-4000-8000-0000000000a2', '11111111-1111-4111-8111-111111111111',
   '10000000-0000-4000-8000-000000000001', 'sell', 'USD', 50, 3900, 3800,
   195000, 190000, 5000, 'A-FX-2', 'alpha-customer-2', 'Alpha second trade',
   'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0002'),
  ('f2000000-0000-4000-8000-0000000000b1', '22222222-2222-4222-8222-222222222222',
   '20000000-0000-4000-8000-000000000002', 'buy', 'USD', 200, 3800, 3700,
   760000, 740000, 20000, 'B-FX-1', 'beta-customer', 'Beta trade',
   'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0002'),
  ('f2000000-0000-4000-8000-0000000000b2', '22222222-2222-4222-8222-222222222222',
   '20000000-0000-4000-8000-000000000002', 'sell', 'USD', 70, 3900, 3800,
   273000, 266000, 7000, 'B-FX-2', 'beta-customer-2', 'Beta second trade',
   'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0002');

INSERT INTO public.journal_entries (id, company_id, branch_id, reference, entry_date, description, created_by) VALUES
  ('e1000000-0000-4000-8000-0000000000a1', '11111111-1111-4111-8111-111111111111',
   '10000000-0000-4000-8000-000000000001', 'A-JE-1', CURRENT_DATE, 'Alpha cash in',
   'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0002'),
  ('e2000000-0000-4000-8000-0000000000b1', '22222222-2222-4222-8222-222222222222',
   '20000000-0000-4000-8000-000000000002', 'B-JE-1', CURRENT_DATE, 'Beta cash in',
   'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0002');

-- Accounts are generated above, so each line looks its own company's account up
-- by code rather than hard-coding an id from the chart.
INSERT INTO public.journal_lines (company_id, entry_id, account_id, side, amount)
SELECT v.company_id, v.entry_id, a.id, v.side, v.amount
FROM (VALUES
  ('11111111-1111-4111-8111-111111111111'::uuid, 'e1000000-0000-4000-8000-0000000000a1'::uuid, '1000', 'debit', 380000::numeric),
  ('11111111-1111-4111-8111-111111111111'::uuid, 'e1000000-0000-4000-8000-0000000000a1'::uuid, '4000', 'credit', 380000::numeric),
  ('22222222-2222-4222-8222-222222222222'::uuid, 'e2000000-0000-4000-8000-0000000000b1'::uuid, '1000', 'debit', 760000::numeric),
  ('22222222-2222-4222-8222-222222222222'::uuid, 'e2000000-0000-4000-8000-0000000000b1'::uuid, '4000', 'credit', 760000::numeric)
) AS v(company_id, entry_id, code, side, amount)
JOIN public.accounts a ON a.company_id = v.company_id AND a.code = v.code;

INSERT INTO public.customers (id, company_id, name, phone) VALUES
  ('c1000000-0000-4000-8000-0000000000c1', '11111111-1111-4111-8111-111111111111', 'Alpha Customer', '+256710000001'),
  ('c2000000-0000-4000-8000-0000000000c2', '22222222-2222-4222-8222-222222222222', 'Beta Customer', '+256710000002');

INSERT INTO public.momo_transactions
  (id, company_id, branch_id, network, type, amount, commission, currency,
   customer_id, customer_ref, network_ref, notes, entry_date, created_by)
VALUES
  ('d1000000-0000-4000-8000-0000000000d1', '11111111-1111-4111-8111-111111111111',
   '10000000-0000-4000-8000-000000000001', 'mtn', 'withdrawal', 50000, 1000, 'UGX',
   'c1000000-0000-4000-8000-0000000000c1', 'alpha-customer', 'A-MOMO-1', 'Alpha payout',
   CURRENT_DATE, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0002'),
  ('d2000000-0000-4000-8000-0000000000d2', '22222222-2222-4222-8222-222222222222',
   '20000000-0000-4000-8000-000000000002', 'mtn', 'withdrawal', 90000, 1800, 'UGX',
   'c2000000-0000-4000-8000-0000000000c2', 'beta-customer', 'B-MOMO-1', 'Beta payout',
   CURRENT_DATE, 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0002');

INSERT INTO public.expenses (company_id, branch_id, category, description, amount, created_by) VALUES
  ('11111111-1111-4111-8111-111111111111', '10000000-0000-4000-8000-000000000001', 'rent', 'Alpha rent', 100000, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0001'),
  ('22222222-2222-4222-8222-222222222222', '20000000-0000-4000-8000-000000000002', 'rent', 'Beta rent', 200000, 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0001');

INSERT INTO public.incomes (company_id, branch_id, category, description, amount, created_by) VALUES
  ('11111111-1111-4111-8111-111111111111', '10000000-0000-4000-8000-000000000001', 'other_income', 'Alpha income', 30000, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0001'),
  ('22222222-2222-4222-8222-222222222222', '20000000-0000-4000-8000-000000000002', 'other_income', 'Beta income', 40000, 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0001');

INSERT INTO public.currency_transfers
  (company_id, currency, amount, from_branch_id, to_branch_id, created_by) VALUES
  ('11111111-1111-4111-8111-111111111111', 'USD', 25, '10000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000003', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0001'),
  ('22222222-2222-4222-8222-222222222222', 'USD', 35, '20000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000004', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0001');

-- 7. Mobile money floats and reversals ------------------------------------

INSERT INTO public.momo_staff_floats (company_id, user_id, network, currency, amount, created_by) VALUES
  ('11111111-1111-4111-8111-111111111111', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0002', 'mtn', 'UGX', 100000, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0001'),
  ('22222222-2222-4222-8222-222222222222', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0002', 'mtn', 'UGX', 200000, 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0001');

INSERT INTO public.momo_pending_withdrawals (company_id, branch_id, network, amount, created_by) VALUES
  ('11111111-1111-4111-8111-111111111111', '10000000-0000-4000-8000-000000000001', 'mtn', 20000, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0002'),
  ('22222222-2222-4222-8222-222222222222', '20000000-0000-4000-8000-000000000002', 'mtn', 40000, 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0002');

INSERT INTO public.momo_reversals (company_id, momo_id, reason, journal_entry_id, reversed_by) VALUES
  ('11111111-1111-4111-8111-111111111111', 'd1000000-0000-4000-8000-0000000000d1', 'Alpha reversal', 'e1000000-0000-4000-8000-0000000000a1', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0001'),
  ('22222222-2222-4222-8222-222222222222', 'd2000000-0000-4000-8000-0000000000d2', 'Beta reversal', 'e2000000-0000-4000-8000-0000000000b1', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0001');

INSERT INTO public.fx_amendments (company_id, fx_id, replacement_id, reason, reversal_entry_id, amended_by) VALUES
  ('11111111-1111-4111-8111-111111111111', 'f1000000-0000-4000-8000-0000000000a1', 'f1000000-0000-4000-8000-0000000000a2', 'Alpha correction', 'e1000000-0000-4000-8000-0000000000a1', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0001'),
  ('22222222-2222-4222-8222-222222222222', 'f2000000-0000-4000-8000-0000000000b1', 'f2000000-0000-4000-8000-0000000000b2', 'Beta correction', 'e2000000-0000-4000-8000-0000000000b1', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0001');

INSERT INTO public.fx_deletions (company_id, fx_id, reason, reversal_entry_id, deleted_by) VALUES
  ('11111111-1111-4111-8111-111111111111', 'f1000000-0000-4000-8000-0000000000a2', 'Alpha void', 'e1000000-0000-4000-8000-0000000000a1', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0001'),
  ('22222222-2222-4222-8222-222222222222', 'f2000000-0000-4000-8000-0000000000b2', 'Beta void', 'e2000000-0000-4000-8000-0000000000b1', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0001');

-- 8. Service requests -----------------------------------------------------

INSERT INTO public.service_requests
  (id, company_id, customer_name, phone, email, service, status, token) VALUES
  ('51000000-0000-4000-8000-0000000000a1', '11111111-1111-4111-8111-111111111111',
   'Alpha Requester', '+256720000001', 'alpha@request.test', 'cash_transfer', 'waiting', 'alpha-token-0001'),
  ('51000000-0000-4000-8000-0000000000a2', '11111111-1111-4111-8111-111111111111',
   'Alpha Closed', '+256720000002', 'alpha2@request.test', 'mobile_money', 'closed', 'alpha-token-0002'),
  ('52000000-0000-4000-8000-0000000000b1', '22222222-2222-4222-8222-222222222222',
   'Beta Requester', '+256720000003', 'beta@request.test', 'cash_transfer', 'waiting', 'beta-token-0001'),
  ('52000000-0000-4000-8000-0000000000b2', '22222222-2222-4222-8222-222222222222',
   'Beta Closed', '+256720000004', 'beta2@request.test', 'mobile_money', 'closed', 'beta-token-0002');

INSERT INTO public.service_request_messages
  (company_id, request_id, author_kind, author_name, body) VALUES
  ('11111111-1111-4111-8111-111111111111', '51000000-0000-4000-8000-0000000000a1', 'customer', 'Alpha Requester', 'Alpha question'),
  ('11111111-1111-4111-8111-111111111111', '51000000-0000-4000-8000-0000000000a2', 'customer', 'Alpha Closed', 'Alpha closed question'),
  ('22222222-2222-4222-8222-222222222222', '52000000-0000-4000-8000-0000000000b1', 'customer', 'Beta Requester', 'Beta question'),
  ('22222222-2222-4222-8222-222222222222', '52000000-0000-4000-8000-0000000000b2', 'customer', 'Beta Closed', 'Beta closed question');

COMMIT;
