// Platform control: the directory, the append-only action trail, and offboarding.
//
// These are the support tools that make deactivation and deletion defensible:
// platform staff get counts without downloading every tenant row, every platform
// action is attributable and cannot be edited, and a company can be exported and
// then removed in one transaction.

import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { COMPANIES, USERS, setupTestDatabase, type TestDatabase } from "./harness";

let db: TestDatabase;

beforeAll(async () => {
  db = await setupTestDatabase();
}, 180_000);

afterAll(async () => {
  await db?.close();
});

describe("platform company directory", () => {
  it("returns counts to platform staff", async () => {
    const platform = db.asUser(USERS.platformOwner);
    const rows = await platform.query<{
      id: string;
      staff_count: number;
      branch_count: number;
      admin_email: string | null;
    }>("select * from public.platform_company_directory()");

    const alpha = rows.find((row) => row.id === COMPANIES.alpha);
    expect(alpha).toBeDefined();
    expect(alpha!.staff_count).toBeGreaterThan(0);
    expect(alpha!.branch_count).toBeGreaterThan(0);
    expect(alpha!.admin_email).toBeTruthy();
  });

  it("refuses a company administrator", async () => {
    await expect(
      db.asUser(USERS.alphaAdmin).query("select * from public.platform_company_directory()"),
    ).rejects.toThrow(/only platform staff/i);
  });
});

describe("platform audit log", () => {
  it("accepts writes from the service role the platform functions use", async () => {
    const service = db.asService();
    await service.query(
      `insert into public.platform_audit_log(actor_id, action, detail)
       values ($1, 'test.service-write', '{}'::jsonb)`,
      [USERS.platformOwner],
    );
    expect(await service.count("platform_audit_log", "action = 'test.service-write'")).toBe(1);
  });

  it("refuses edits even to the owner", async () => {
    const [row] = await db.ownerQuery<{ id: number }>(
      `insert into public.platform_audit_log(actor_id, action, detail)
       values ($1, 'test.action', '{}'::jsonb) returning id`,
      [USERS.platformOwner],
    );

    await expect(
      db.ownerQuery("update public.platform_audit_log set action = 'changed' where id = $1", [
        row!.id,
      ]),
    ).rejects.toThrow(/append-only/i);

    await expect(
      db.ownerQuery("delete from public.platform_audit_log where id = $1", [row!.id]),
    ).rejects.toThrow(/append-only/i);
  });

  it("is readable by platform staff and invisible to a company administrator", async () => {
    const platform = db.asUser(USERS.platformOwner);
    expect(await platform.count("platform_audit_log")).toBeGreaterThan(0);

    const companyAdmin = db.asUser(USERS.alphaAdmin);
    expect(await companyAdmin.count("platform_audit_log")).toBe(0);
  });
});

describe("offboarding", () => {
  it("exports one company and refuses another company's administrator", async () => {
    const platform = db.asUser(USERS.platformOwner);
    const exported = await platform.scalar<{
      company: { slug: string };
      branches: unknown[];
      profiles: unknown[];
    }>("select public.platform_export_company($1)", [COMPANIES.alpha]);

    expect(exported!.company.slug).toBe("alpha-ltd");
    expect(exported!.branches.length).toBeGreaterThan(0);
    expect(exported!.profiles.length).toBeGreaterThan(0);

    await expect(
      db
        .asUser(USERS.alphaAdmin)
        .scalar("select public.platform_export_company($1)", [COMPANIES.alpha]),
    ).rejects.toThrow(/only platform staff/i);
  });

  it("deletes a company only after its short name is typed back", async () => {
    const platform = db.asUser(USERS.platformOwner);

    const [company] = await db.ownerQuery<{ id: string }>(
      `insert into public.companies(name, slug) values ('Offboard Test', 'offboard-test') returning id`,
    );
    await db.ownerQuery(
      `insert into public.branches(company_id, code, name, address)
       values ($1, 'OT', 'Offboard Branch', 'Kampala')`,
      [company!.id],
    );

    await expect(
      platform.scalar("select public.platform_purge_company($1, $2)", [company!.id, "wrong"]),
    ).rejects.toThrow(/type the company short name/i);

    expect(
      await db.ownerQuery("select 1 from public.companies where id = $1", [company!.id]),
    ).toHaveLength(1);

    const result = await platform.scalar<{
      deleted_rows: number;
      removed_sign_ins: number;
    }>("select public.platform_purge_company($1, $2)", [company!.id, "offboard-test"]);

    expect(result!.deleted_rows).toBeGreaterThan(0);
    expect(result!.removed_sign_ins).toBe(0);
    expect(
      await db.ownerQuery("select 1 from public.companies where id = $1", [company!.id]),
    ).toHaveLength(0);
    expect(
      await db.ownerQuery("select 1 from public.branches where company_id = $1", [company!.id]),
    ).toHaveLength(0);
  });
});
