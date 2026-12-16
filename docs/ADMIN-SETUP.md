# Initial administrator setup

The app cannot promote accounts by itself: role changes go through `save_staff_access()`, which
refuses self-edits, and `claim_initial_admin()` only works while the company has **no** roles at all.
Making the first (or any) administrator is therefore a two-step operation in the Supabase dashboard.

Never send account passwords through chat, tickets or commits — set them in the dashboard and change
any password that has been shared elsewhere.

## 1. Create the sign-in account

Supabase dashboard → **Authentication → Users → Add user**:

- Email: the staff member's email address.
- Password: chosen by the administrator (the user should change it after first sign-in).
- Enable **Auto Confirm User** so the account can sign in immediately.

The `create_staff_profile()` trigger creates the matching row in `public.profiles`.

## 2. Grant the role

Supabase dashboard → **SQL Editor** → run the block below with the email replaced. It is safe to
re-run: it creates the profile if the trigger has not fired, updates the email/display name, and
inserts the role only once.

```sql
do $$
declare
  _email        text := 'administrator@example.com'; -- << replace
  _display_name text := 'Administrator';             -- << replace (shown in the app)
  _uid          uuid;
begin
  select id into _uid from auth.users where lower(email) = lower(_email);

  if _uid is null then
    raise exception 'No auth user for % — create the account first (Authentication → Users)', _email;
  end if;

  insert into public.profiles (id, display_name, email, active)
  values (_uid, _display_name, lower(_email), true)
  on conflict (id) do update
    set email = excluded.email,
        active = true,
        display_name = case
          when public.profiles.display_name = '' then excluded.display_name
          else public.profiles.display_name
        end;

  insert into public.user_roles (user_id, role)
  values (_uid, 'super_admin')
  on conflict (user_id, role) do nothing;
end $$;
```

`super_admin` unlocks every module and is the only role (with `company_owner`) allowed to manage
staff and branches. Additional staff can now be given roles and branches from **Employees** in the
app.

## 3. Verify

```sql
select u.email, p.display_name, p.active, r.role
from auth.users u
join public.profiles p on p.id = u.id
left join public.user_roles r on r.user_id = u.id
where lower(u.email) = lower('administrator@example.com'); -- << replace
```

Then sign out and back in (or reload) — the sidebar shows every module and the header shows the role.

## Server environment variables (deployed builds)

Employee account writes run on the server, so the deployment needs its own copies of these. Secrets
belong in the host's dashboard, never in the repository.

`.env.example` at the repository root is the committed list of every variable name the app reads.
Copy it to `.env` (git-ignored) for local work, and use it as the checklist when filling in the
host's dashboard. The names must match exactly: a build with an empty environment still succeeds
and only fails later, in the browser, with "Missing Supabase environment variable(s)".

| Variable                        | Where to find it                                                                                                                                                                      |
| ------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `VITE_SUPABASE_URL`             | Supabase → Settings → API → Project URL (`https://<ref>.supabase.co`). Baked into the browser bundle at build time.                                                                   |
| `VITE_SUPABASE_PUBLISHABLE_KEY` | Supabase → Settings → API Keys → **Publishable key** (or the legacy `anon` key). Also baked in at build time.                                                                         |
| `SUPABASE_URL`                  | The same project URL. The **unprefixed** name is what server functions read.                                                                                                          |
| `SUPABASE_PUBLISHABLE_KEY`      | The same publishable key, without the `VITE_` prefix. Server-side rendering reads it, and server requests are routed through the runtime URL only when it matches the bundle's key.   |
| `SUPABASE_SERVICE_ROLE_KEY`     | Supabase → Settings → **API Keys → Secret keys → `service_role`** (`sb_secret_…`), or on older dashboards **Settings → API → Project API keys → `service_role`** (a long `eyJ…` JWT). |

In Vercel: project → **Settings → Environment Variables**, add each key for Production (and Preview if
used), then **Deployments → Redeploy**. A variable only reaches a _new_ deployment, so an existing
build keeps failing until it is rebuilt.

Confirm the values reached the build rather than trusting the dashboard. Deploy, then read the
browser bundle: the project reference must appear inside it.

```bash
url=https://<deployment-host>
asset=$(curl -sS --compressed "$url/" | grep -oaE 'assets/backend-client-[A-Za-z0-9_-]+\.js' | head -1)
echo "$asset"                                                # assets/backend-client-<hash>.js
curl -sS --compressed "$url/$asset" | grep -ac '<project-ref>.supabase.co'   # 0 = no URL baked in
```

The `-a` flag matters: the page stream carries non-text bytes, and without it `grep` reports
`binary file matches` instead of printing the asset name.

If that count is `0`, the deployment was built without `VITE_SUPABASE_URL` — check the variable is set
for the environment that was deployed (Production and Preview are separate) and that the deploy was not
served from build cache.

Never give the service-role key a `VITE_` prefix: that would compile it into the browser bundle. It
bypasses row-level security entirely, so treat it like a password — roll it in Supabase if it is ever
exposed, then update the host.

If a required variable is missing, the Employees screen keeps a message on screen naming the missing
variable instead of failing silently. `SUPABASE_SERVICE_ROLE_KEY` is what makes **Add employee**
possible at all.

### The project URL must be bare — no `/rest/v1`

`VITE_SUPABASE_URL` takes the project URL and nothing else: `https://<ref>.supabase.co`, with no
path and no trailing slash. A pasted dashboard endpoint such as
`https://<ref>.supabase.co/rest/v1/` is the most common mistake, and it fails in a confusing way:
supabase-js appends its own `/rest/v1` to the value, so every REST call goes to
`/rest/v1/rest/v1/...` and comes back `404`. That silently breaks branding (`public_branding`), every
table read and every RPC, while **sign-in still works**, because the auth client resolves `/auth/v1`
against the origin instead of concatenating. The app therefore looks half-alive: the login form
behaves normally and the screens behind it fail.

Check the deployed value directly — count the doubled path inside the bundle:

```bash
url=https://<deployment-host>
asset=$(curl -sS --compressed "$url/" | grep -oaE 'assets/backend-client-[A-Za-z0-9_-]+\.js' | head -1)
curl -sS --compressed "$url/$asset" | grep -oa 'rest/v1/rest/v1' | wc -l   # must be 0
```

Anything above `0` means the URL has a path on it. Fix `VITE_SUPABASE_URL` for Production **and**
Preview, then redeploy with the build cache off — the value is compiled in, so an old build keeps
serving the bad URL.

Conveniently, the browser network tab is the fastest confirmation: a `POST` to
`/rest/v1/rest/v1/rpc/...` is this bug, nothing else.

### Sign-in rejected: "Incorrect email or password"

That message is the app's rendering of Supabase's `invalid_credentials` response
(`src/services/auth.service.ts`), so it means GoTrue answered and refused — not a network or build
failure. Work through these in order, and stop at the first one that applies:

1. **Check the request, not the form.** In the browser's network tab the sign-in call must be
   `POST https://<ref>.supabase.co/auth/v1/token?grant_type=password` returning `400` with
   `"error_code":"invalid_credentials"`. A `404` means the environment is wrong, not the password —
   see the section above.
2. **Confirm the account exists in the right project.** Supabase dashboard → **Authentication →
   Users**, search the email. A staff account created in a different Supabase project (an older
   Lovable Cloud project, for example) cannot sign in here, however correct the password is.
3. **Confirm the account is confirmed.** A user whose email was never confirmed shows no
   `last_sign_in_at` and cannot sign in. Open the row's menu → **Confirm email**, or resend the
   confirmation.
4. **Reset the password from the dashboard.** Row menu → **Reset password** and set a new one. Use
   this rather than "Forgot your password?" until SMTP is configured in Supabase, or the mail never
   arrives. Typing the password again rarely helps: GoTrue gives the same answer for a wrong
   password and a nonexistent account, so "it says incorrect" is not evidence that the password is
   the problem.
5. **Not a formatting issue.** The email is matched case-insensitively and trimmed; leading or
   trailing spaces in the password field are the one thing worth retyping by hand.

Never send account passwords through chat, tickets or commits. If a password has been shared
anywhere, reset it in the dashboard and use the new one.

## Enable reversals (one-time database step)

Reversals are posted by a database function, so the project needs it once. Until this is done,
pressing **Reverse** on a mobile money transaction reports that reversals need setup. Recording,
receipts, reports and everything else keep working, so this is safe to do at any time.

1. Open `supabase/migrations/20261104120000_momo_reversals.sql` in the repository (on GitHub: the
   file → **Copy raw file**).
2. Supabase dashboard → **SQL Editor** → **New query** → paste → **Run**.
3. Confirm it exists — this should return one row:

```sql
select proname from pg_proc where proname = 'reverse_momo_transaction';
```

4. Reload the app. The **Reverse** button then asks for a reason and posts the cancelling entry.

Only a super admin, company owner or general manager can reverse, and a transaction can be reversed
once. Nothing is deleted: the original entry stays in the ledger next to its reversal.

## Manage networks and currencies (one-time database step)

Mobile money networks and traded currencies are now rows the company manages from the app, so the
database needs that structure once. Until this is done, the **Mobile money networks** and
**Currencies & rates** panels report that a one-time setup is needed; recording, receipts and
reports keep working throughout, so this is safe to do at any time.

1. Open `supabase/migrations/20261104150000_reference_data.sql` in the repository (on GitHub: the
   file → **Copy raw file**).
2. Supabase dashboard → **SQL Editor** → **New query** → paste → **Run**.
3. Confirm both tables and the four write functions exist — this should return four rows:

```sql
select proname from pg_proc
where proname in ('save_momo_network','delete_momo_network','save_fx_currency','delete_fx_currency');
```

4. Run `supabase/migrations/20261105160000_momo_network_float.sql` the same way. It makes adding
   a network create the float account that holds that wallet's money; without it, a new network
   still has to be pointed at an existing account.
5. Reload the app. **Mobile Money → Mobile money networks** can then add a network (it gets its own
   float account, and the account can be changed afterwards), and **Forex Bureau → Currencies &
   rates** can add a currency and publish its rate.

What the rules are, so nobody is surprised:

- Mobile money networks are a manager decision: only a super admin, company owner or general manager
  can add, change or switch one off, in the app and in the database. Everyone else can read them.
- Currencies and exchange rates are counter work: any active staff member can add a currency, change
  its name, switch it off, or publish a new rate, so the bureau keeps working when no manager is
  around. Only the auditor cannot, because that role is read-only by design.
- MTN and Airtel, and USD, EUR, GBP and KES, are created by the migration, so nothing existing is lost.
- A network or currency that already has transactions (or published rates) cannot be deleted — switch
  it off instead. Recorded history must keep resolving.
- A network's code never changes after it is created, because every recorded transaction stores it.
  The float account can change: earlier entries stay on the account they posted to. A new network
  gets its own asset account (`1130` upwards, named "Mobile money float — <network>"), so two
  wallets never share a balance.
- Exchange rates stay append-only. "Changing" a rate means publishing a new one from today; the old
  rate stays in history, which is what an auditor expects.

If a migration is skipped, the app keeps working with MTN, Airtel and the four original currencies,
so order of deployment does not matter.

## Employee ID cards (one-time database step)

Cards need somewhere to keep the photo, the employee number and the QR link. Until this migration is
applied, the **ID card** button reports that setup is needed; employee accounts, roles and the rest
of the app keep working.

1. Open `supabase/migrations/20261105170000_staff_id_cards.sql` in the repository (on GitHub: the
   file → **Copy raw file**).
2. Supabase dashboard → **SQL Editor** → **New query** → paste → **Run**. This also creates the
   private `staff-photos` storage bucket.
3. Confirm both exist — one row each:

```sql
select proname from pg_proc where proname = 'get_staff_id_card';
select id, public from storage.buckets where id = 'staff-photos'; -- public must be false
```

4. Reload the app → **Employees** → **ID card** on a row. Upload the photo, confirm the employee
   number (generated as `FD-0001`, editable) and press **Save card**.
5. **Download PDF** opens the print dialog at card size (85.6 × 54 mm). Choose **Save as PDF** and
   send that file to the printing company. The QR code on the printed card opens `/id/<token>` for
   anyone who scans it.

What the rules are, so nobody is surprised:

- Only a super admin or the company owner can upload a photo or change an employee number. The
  storage bucket and the server function both enforce it, so a hidden button is not the guard.
- Photos are private. The verification page receives a link that expires in ten minutes, so a photo
  URL copied out of the page stops working; faces are personal data.
- The verification page shows the name, employee number, role, branch, status and photo — never the
  email, the phone number or any transaction.
- An employee number is unique and is never reused. A card belonging to a deactivated employee still
  scans, and the page says the card is no longer active.
- The QR token is random per employee, so cards cannot be enumerated from the public link.

## Platform owner and company subscriptions (one-time database step)

Platform staff run FinDesk itself. That is a different job from a company `super_admin`: the platform
role opens `/admin` (companies, subscription requests, subscriptions, recovery links, exports, deletion
and the activity log). `/platform` now redirects there, while every company's books stay behind that company's own row-level security. Platform
staff never read a tenant's ledger through the app.

### 1. Create the applications table

Supabase dashboard → **SQL Editor** → run the whole of
`supabase/migrations/20261202100000_company_applications.sql`. It creates
`public.company_applications`, closes it to every client role, and adds two functions:
`submit_company_application()` for the public form and `platform_company_applications()` for the
review queue. Run it **before** deploying the build that contains `/start`; otherwise the form and
the queue report a missing function.

### 2. Appoint yourself platform owner

The sign-in must already exist (step 1 of this document). Then run:

```sql
insert into public.platform_staff (user_id, role)
select id, 'platform_owner'
from auth.users
where lower(email) = lower('you@example.com')  -- << replace
on conflict (user_id) do update set role = 'platform_owner';
```

Sign out and in again so the viewer reloads; **Super admin** then appears in the navigation and
`/admin` opens. `platform_admin` can review applications too; `platform_support` is read-only in
the app today.

### 3. How a company gets its portal

1. A business opens `/start` (linked from the sign-in page as *Apply here*) and sends its company
   name, contact, work email, phone, team size and a short message.
2. You open `/admin` → **Requests**, where pending requests sort first.
3. **Approve** fills the **New company** form with their name, contact and email and suggests a short
   name; adjust the short name if it is taken, then submit.
4. Submitting creates the company, seeds its books and settings, creates the administrator's sign-in,
   and marks the request approved against the new company in one action. Share the one-time setup
   link shown afterwards; the administrator sets their own password and lands in their own portal.
   To sign in without a link, click **Set password** on the company row, choose a password (8 to 72
   characters) and give it to the administrator through a safe channel; they sign in at `/portal`
   with their email and that password.
5. **Decline** keeps the application for the record with an optional note and gives no portal.

### 4. Subscriptions (plan and status)

Run the whole of `supabase/migrations/20261203100000_company_subscriptions.sql` in the SQL Editor. It
creates `public.company_subscriptions` (one row per company, backfilled for existing companies), with a
read-only policy for that company's own members. Only the server functions write it, so a company cannot
change its own plan. In **Subscriptions** you set each company's plan and status; every change is
written to the activity log. No payments are taken.

Once inside, that administrator brands the company, adds employees and runs its finance. Access is
own-company only: `current_company_id()` scopes every read and write, so neither its staff nor another
company can reach each other's data. Platform actions on tenants are recorded in
`platform_audit_log` (`application.approve`, `application.reject`, `company.create`,
`company.set_password`, …).

## Why not in the app?

Creating auth accounts requires the Supabase **service role** key, which must never reach the
browser. An in-app invite flow needs a server-side function holding that key; until then, account
creation stays in the dashboard with this document as the procedure.
