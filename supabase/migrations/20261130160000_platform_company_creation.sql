-- Platform provisioning: create a company that is ready to trade.
--
-- A new company must not start blank: postings, mobile money records and reports
-- all assume a chart of accounts, the two mobile money networks, the currencies
-- the company trades and at least one branch. Creating those by hand from the
-- client would leave a tenant half-built if any later step failed, so the whole
-- thing runs in one transaction inside one function.
--
-- The function is executable only with the service role. The platform screen
-- verifies the caller is platform staff, then calls this with the service key
-- after the admin's sign-in has been created.

begin;

-- The browser needs to know whether to show the platform screen at all.
-- platform_staff has no table privilege for authenticated users, so the answer
-- has to come from a function.
create or replace function public.is_platform_staff()
returns boolean
language sql
stable
security invoker
set search_path = public
as $$
  select private.is_platform_staff();
$$;

revoke all on function public.is_platform_staff() from public, anon;
grant execute on function public.is_platform_staff() to authenticated, service_role;

create or replace function private.seed_company_defaults(_company uuid, _name text)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if _company is null then
    raise exception 'A company is required';
  end if;

  insert into public.company_settings (company_id, company_name, base_currency, currency_codes)
  values (_company, _name, 'UGX', array['UGX', 'USD', 'EUR', 'GBP', 'KES'])
  on conflict (company_id) do nothing;

  -- The standard chart of accounts every company starts from. Companies may
  -- rename or add accounts afterwards; these are product defaults, not tenant
  -- data copied from another company.
  insert into public.accounts (company_id, code, name, type, normal_balance, description, is_system)
  select _company, v.code, v.name, v.type, v.normal_balance, v.description, true
  from (values
    ('1000', 'Cash on hand — UGX', 'asset', 'debit', 'Physical cash held at branches'),
    ('1010', 'Foreign currency holdings (at cost)', 'asset', 'debit', 'Foreign notes valued in UGX at acquisition cost'),
    ('1100', 'Bank — operating account', 'asset', 'debit', 'Company bank account'),
    ('1110', 'Mobile money float — MTN', 'asset', 'debit', 'MTN float held at branches'),
    ('1120', 'Mobile money float — Airtel', 'asset', 'debit', 'Airtel float held at branches'),
    ('1200', 'Teller advances and imprest', 'asset', 'debit', 'Cash issued to tellers and staff'),
    ('1300', 'Customer receivables', 'asset', 'debit', 'Amounts owed to the company by customers'),
    ('2000', 'Customer payables', 'liability', 'credit', 'Amounts owed to customers'),
    ('2100', 'Accrued expenses', 'liability', 'credit', 'Expenses incurred but not yet paid'),
    ('2200', 'Tax payable', 'liability', 'credit', 'Taxes collected or owed'),
    ('3000', 'Owner''s capital', 'equity', 'credit', 'Capital contributed by the owner'),
    ('3100', 'Retained earnings', 'equity', 'credit', 'Accumulated results of the business'),
    ('3200', 'Opening balance equity', 'equity', 'credit', 'Used when opening balances are entered'),
    ('4000', 'Forex trading income', 'income', 'credit', 'Margin earned on currency trades'),
    ('4100', 'Mobile money commission', 'income', 'credit', 'Agent commission from MTN and Airtel'),
    ('4200', 'Service charges', 'income', 'credit', 'Fees charged to customers'),
    ('4900', 'Other income', 'income', 'credit', 'Income that does not fit another category'),
    ('5000', 'Salaries and wages', 'expense', 'debit', 'Staff salaries and wages'),
    ('5100', 'Rent', 'expense', 'debit', 'Premises rent'),
    ('5200', 'Utilities', 'expense', 'debit', 'Electricity, water, internet'),
    ('5300', 'Transport and fuel', 'expense', 'debit', 'Transport, fuel and courier costs'),
    ('5400', 'Licences and regulatory fees', 'expense', 'debit', 'Licences, permits and regulatory fees'),
    ('5500', 'Bank charges', 'expense', 'debit', 'Bank and mobile money charges'),
    ('5600', 'Cash shortages', 'expense', 'debit', 'Reconciled cash shortages'),
    ('5900', 'Miscellaneous expenses', 'expense', 'debit', 'Small or one-off expenses')
  ) as v(code, name, type, normal_balance, description)
  on conflict (company_id, code) do nothing;

  insert into public.fx_currencies (company_id, code, name)
  values
    (_company, 'USD', 'US Dollar'),
    (_company, 'EUR', 'Euro'),
    (_company, 'GBP', 'Pound Sterling'),
    (_company, 'KES', 'Kenyan Shilling')
  on conflict (company_id, code) do nothing;

  -- Float accounts 1110 and 1120 were created above, so the composite
  -- (company_id, code) foreign key is satisfied.
  insert into public.momo_networks (company_id, code, name, float_account_code, sort_order)
  values
    (_company, 'mtn', 'MTN Mobile Money', '1110', 10),
    (_company, 'airtel', 'Airtel Money', '1120', 20)
  on conflict (company_id, code) do nothing;

  -- Employees are assigned to a branch, and postings resolve one, so a company
  -- without a branch could not operate at all.
  insert into public.branches (company_id, code, name, active)
  values (_company, 'MAIN', 'Main Branch', true)
  on conflict (company_id, code) do nothing;
end;
$$;

create or replace function public.provision_company(
  _name text,
  _slug text,
  _admin_user_id uuid,
  _admin_display_name text
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  _company uuid;
  _name_clean text := trim(coalesce(_name, ''));
  _slug_clean text := lower(trim(coalesce(_slug, '')));
  _display_clean text := trim(coalesce(_admin_display_name, ''));
  _branch uuid;
begin
  -- No caller check here: execute is granted to service_role alone, and the
  -- platform screen has already confirmed platform staff before it makes the
  -- service-role call.

  if length(_name_clean) < 2 then
    raise exception 'Enter the company name';
  end if;
  if _slug_clean !~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$' then
    raise exception 'The short name must be 3 to 40 lowercase letters, digits or dashes';
  end if;
  if exists (select 1 from public.companies c where c.slug = _slug_clean) then
    raise exception 'The short name "%" is already taken', _slug_clean;
  end if;
  if _admin_user_id is null then
    raise exception 'The company admin sign-in is required';
  end if;

  insert into public.companies (name, slug)
  values (_name_clean, _slug_clean)
  returning id into _company;

  perform private.seed_company_defaults(_company, _name_clean);

  -- The sign-in is created moments before this call, so its profile already
  -- exists with either no company or the only company that was active at the
  -- time. Re-point it at the new company and switch it on: profiles.active
  -- defaults to false so a half-made account can never sign in.
  --
  -- A person who already holds roles or a branch in another company is a
  -- mistake, not a move: their history belongs to that company, and the
  -- composite foreign keys would reject the re-point anyway.
  if exists (
    select 1 from public.profiles p
    where p.id = _admin_user_id
      and p.company_id is not null
      and p.company_id <> _company
      and (
        exists (select 1 from public.user_roles r where r.user_id = p.id)
        or exists (select 1 from public.branch_assignments ba where ba.user_id = p.id)
      )
  ) then
    raise exception 'That sign-in already works for another company';
  end if;

  insert into public.profiles (id, display_name, company_id, active)
  values (_admin_user_id, _display_clean, _company, true)
  on conflict (id) do update
    set company_id = excluded.company_id,
        display_name = coalesce(nullif(excluded.display_name, ''), public.profiles.display_name),
        active = true;

  insert into public.user_roles (company_id, user_id, role)
  values (_company, _admin_user_id, 'super_admin')
  on conflict (company_id, user_id, role) do nothing;

  select b.id into _branch
  from public.branches b
  where b.company_id = _company and b.active
  order by b.code
  limit 1;

  if _branch is not null then
    insert into public.branch_assignments (company_id, user_id, branch_id)
    values (_company, _admin_user_id, _branch)
    on conflict (user_id, branch_id) do nothing;
  end if;

  return _company;
end;
$$;

revoke all on function public.provision_company(text, text, uuid, text) from public, anon, authenticated;
grant execute on function public.provision_company(text, text, uuid, text) to service_role;

commit;
