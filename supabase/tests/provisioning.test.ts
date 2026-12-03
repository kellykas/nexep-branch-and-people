// Platform provisioning creates a new tenant from nothing. It runs as the
// service role after the platform screen has checked the caller, so the suite
// checks both halves: only platform staff are recognised, only the service role
// can call the function, and a provisioned company starts with its own data
// rather than a copy of anyone else's.

import { randomUUID } from "node:crypto";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import {
  COMPANIES,
  FIXTURE,
  USERS,
  setupTestDatabase,
  type TestDatabase,
} from "./harness";

let db: TestDatabase;

beforeAll(async () => {
  db = await setupTestDatabase();
}, 180_000);

afterAll(async () => {
  await db?.close();
});

/** A brand-new auth user, as the platform screen creates before provisioning. */
async function newSignIn(email: string): Promise<string> {
  const id = randomUUID();
  await db.ownerQuery(
    `insert into auth.users (id, email, raw_user_meta_data) values ($1, $2, '{}'::jsonb)`,
    [id, email],
  );
  return id;
}

describe("is_platform_staff", () => {
  it("is true for the platform owner", async () => {
    expect(await db.asUser(USERS.platformOwner).scalar("select public.is_platform_staff()")).toBe(
      true,
    );
  });

  it("is false for a company admin", async () => {
    expect(await db.asUser(USERS.alphaAdmin).scalar("select public.is_platform_staff()")).toBe(
      false,
    );
  });

  it("is refused to anonymous callers", async () => {
    await expect(
      db.asAnon().scalar("select public.is_platform_staff()"),
    ).rejects.toThrow(/permission denied/);
  });
});

describe("provision_company", () => {
  it("creates a company that is ready to trade, with its own admin", async () => {
    const adminId = await newSignIn("gamma.admin@example.test");
    const companyId = await db
      .asService()
      .scalar<string>("select public.provision_company($1, $2, $3, $4)", [
        "Gamma Ltd",
        "gamma-ltd",
        adminId,
        "Gamma Admin",
      ]);
    expect(companyId).toMatch(/^[0-9a-f-]{36}$/);

    const company = await db.ownerQuery<{ name: string; slug: string; active: boolean }>(
      "select name, slug, active from public.companies where id = $1",
      [companyId],
    );
    expect(company).toEqual([{ name: "Gamma Ltd", slug: "gamma-ltd", active: true }]);

    const settings = await db.ownerQuery<{ company_name: string; base_currency: string }>(
      "select company_name, base_currency from public.company_settings where company_id = $1",
      [companyId],
    );
    expect(settings).toEqual([{ company_name: "Gamma Ltd", base_currency: "UGX" }]);

    const counts = await db.ownerQuery<{
      accounts: number;
      currencies: number;
      networks: number;
      branches: number;
    }>(
      `select
         (select count(*)::int from public.accounts where company_id = $1) as accounts,
         (select count(*)::int from public.fx_currencies where company_id = $1) as currencies,
         (select count(*)::int from public.momo_networks where company_id = $1) as networks,
         (select count(*)::int from public.branches where company_id = $1) as branches`,
      [companyId],
    );
    expect(counts[0]!.accounts).toBeGreaterThan(0);
    expect(counts[0]!.currencies).toBeGreaterThanOrEqual(4);
    expect(counts[0]!.networks).toBe(2);
    expect(counts[0]!.branches).toBe(1);

    const admin = await db.ownerQuery<{
      company_id: string;
      active: boolean;
      role: string | null;
      branch: string | null;
    }>(
      `select p.company_id, p.active,
              (select r.role from public.user_roles r
                where r.user_id = p.id and r.company_id = $1) as role,
              (select ba.branch_id from public.branch_assignments ba
                where ba.user_id = p.id and ba.company_id = $1) as branch
       from public.profiles p where p.id = $2`,
      [companyId, adminId],
    );
    expect(admin[0]?.company_id).toBe(companyId);
    expect(admin[0]?.active).toBe(true);
    expect(admin[0]?.role).toBe("super_admin");
    expect(admin[0]?.branch).not.toBeNull();

    // The new admin can sign in and see their own (empty) request desk, but
    // nothing from Alpha or Beta.
    const session = db.asUser(adminId);
    expect(
      await session.scalar<unknown[]>("select public.staff_service_requests()"),
    ).toEqual([]);
    expect(
      await session.scalar("select public.staff_service_request($1)", [FIXTURE.alphaPayment]),
    ).toBeNull();
    const branding = await db.ownerQuery<{ app_name: string }>(
      "select app_name from public.company_settings where company_id = $1",
      [companyId],
    );
    expect(await session.scalar("select app_name from public.public_branding()")).toBe(
      branding[0]?.app_name,
    );
    expect(await session.count("customers")).toBe(0);
    const requests = await db.ownerQuery<{ n: number }>(
      "select count(*)::int as n from public.service_requests where company_id = $1",
      [companyId],
    );
    expect(requests[0]?.n).toBe(0);
  });

  it("gives a new company the Congolese franc its CDF floats need", async () => {
    const adminId = await newSignIn("kappa.admin@example.test");
    const companyId = await db
      .asService()
      .scalar<string>("select public.provision_company($1, $2, $3, $4)", [
        "Kappa Ltd",
        "kappa-ltd",
        adminId,
        "Kappa Admin",
      ]);

    // CDF floats are created per network, but the Add float picker only offers
    // currencies from fx_currencies, so the row has to exist without anyone
    // funding a CDF float first.
    const cdf = await db.ownerQuery<{ name: string; active: boolean }>(
      "select name, active from public.fx_currencies where company_id = $1 and code = 'CDF'",
      [companyId],
    );
    expect(cdf).toEqual([{ name: "Congolese Franc", active: true }]);

    const settings = await db.ownerQuery<{ currency_codes: string[] }>(
      "select currency_codes from public.company_settings where company_id = $1",
      [companyId],
    );
    expect(settings[0]!.currency_codes).toContain("CDF");
  });

  it("never copies another company's rows into the new tenant", async () => {
    const rows = await db.ownerQuery<{ company_id: string }>(
      `select distinct company_id from public.customers
        union select distinct company_id from public.service_requests`,
    );
    expect(rows.map((row) => row.company_id).sort()).toEqual([COMPANIES.alpha, COMPANIES.beta]);
  });

  it("refuses a short name", async () => {
    const adminId = await newSignIn("delta.admin@example.test");
    await expect(
      db.asService().scalar("select public.provision_company($1, $2, $3, $4)", [
        "D",
        "delta-ltd",
        adminId,
        "Delta Admin",
      ]),
    ).rejects.toThrow(/Enter the company name/);
  });

  it("refuses an invalid short name", async () => {
    const adminId = await newSignIn("delta.admin@example.test");
    await expect(
      db.asService().scalar("select public.provision_company($1, $2, $3, $4)", [
        "Delta Ltd",
        "Delta Ltd!",
        adminId,
        "Delta Admin",
      ]),
    ).rejects.toThrow(/lowercase letters/);
  });

  it("refuses a slug another company already holds", async () => {
    const adminId = await newSignIn("delta.admin@example.test");
    await expect(
      db.asService().scalar("select public.provision_company($1, $2, $3, $4)", [
        "Alpha Copy",
        "alpha-ltd",
        adminId,
        "Alpha Copy Admin",
      ]),
    ).rejects.toThrow(/already taken/);
  });

  it("refuses to move an existing company's employee, and leaves no half-made company behind", async () => {
    await expect(
      db.asService().scalar("select public.provision_company($1, $2, $3, $4)", [
        "Epsilon Ltd",
        "epsilon-ltd",
        USERS.alphaTeller,
        "Alpha Teller",
      ]),
    ).rejects.toThrow(/already works for another company/);

    const leftovers = await db.ownerQuery<{ n: number }>(
      "select count(*)::int as n from public.companies where slug = 'epsilon-ltd'",
    );
    expect(leftovers[0]?.n).toBe(0);
  });

  it("is callable only with the service role", async () => {
    const adminId = await newSignIn("zeta.admin@example.test");
    await expect(
      db.asUser(USERS.alphaAdmin).scalar("select public.provision_company($1, $2, $3, $4)", [
        "Zeta Ltd",
        "zeta-ltd",
        adminId,
        "Zeta Admin",
      ]),
    ).rejects.toThrow(/permission denied/);

    await expect(
      db.asAnon().scalar("select public.provision_company($1, $2, $3, $4)", [
        "Zeta Ltd",
        "zeta-ltd",
        adminId,
        "Zeta Admin",
      ]),
    ).rejects.toThrow(/permission denied/);
  });
});
