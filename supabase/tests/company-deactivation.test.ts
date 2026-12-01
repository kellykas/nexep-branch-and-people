// A deactivated company must actually close, not just show an Inactive badge.
//
// current_company_id() feeds every tenant RLS policy and the company_id default
// on every tenant insert. These tests deactivate one company and assert that
// its own staff lose the rows and the ability to post, that another company is
// untouched, and that platform staff keep seeing it so they can reactivate it.

import { afterEach, beforeEach, describe, expect, it } from "vitest";
import {
  COMPANIES,
  FIXTURE,
  USERS,
  setupTestDatabase,
  type Session,
  type TestDatabase,
} from "./harness";

let db: TestDatabase;

const ALPHA = COMPANIES.alpha;
const BETA = COMPANIES.beta;

beforeEach(async () => {
  db ??= await setupTestDatabase();
  await setActive(ALPHA, true);
  await setActive(BETA, true);
}, 180_000);

afterEach(async () => {
  if (!db) return;
  await setActive(ALPHA, true);
  await setActive(BETA, true);
});

async function setActive(companyId: string, active: boolean) {
  await db.ownerQuery("update public.companies set active = $2 where id = $1", [
    companyId,
    active,
  ]);
}

function rpc<T = string | null>(session: Session, call: string, params: unknown[] = []) {
  return session.scalar<T>(`select ${call}`, params);
}

describe("deactivating a company", () => {
  it("removes its people's company reads but keeps their own profile visible", async () => {
    const alpha = db.asUser(USERS.alphaAdmin);
    const beta = db.asUser(USERS.betaAdmin);

    expect(await alpha.scalar("select public.current_company_id()")).toBe(ALPHA);
    const betaBranches = await beta.count("branches", "company_id = $1", [BETA]);
    expect(betaBranches).toBeGreaterThan(0);

    await setActive(ALPHA, false);

    expect(await alpha.scalar("select public.current_company_id()")).toBeNull();
    expect(await alpha.count("branches", "company_id = $1", [ALPHA])).toBe(0);
    expect(await alpha.count("journal_entries", "company_id = $1", [ALPHA])).toBe(0);
    expect(await alpha.count("accounts", "company_id = $1", [ALPHA])).toBe(0);
    // The locked-out person can still load their own profile, so the interface
    // can explain what happened instead of looking broken.
    expect(await alpha.count("profiles", "id = $1", [USERS.alphaAdmin])).toBe(1);

    // Another company is untouched by its neighbour's deactivation.
    expect(await beta.count("branches", "company_id = $1", [BETA])).toBe(betaBranches);
  });

  it("refuses posting into the deactivated company's books", async () => {
    await setActive(ALPHA, false);

    const before = await db.ownerQuery<{ n: number }>(
      "select count(*)::int as n from public.fx_transactions where company_id = $1",
      [ALPHA],
    );

    await expect(
      rpc(
        db.asUser(USERS.alphaAdmin),
        "public.record_fx_transaction($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12)",
        [
          "sell",
          "USD",
          10,
          3800,
          3700,
          "cash",
          FIXTURE.alphaBranch,
          "",
          "",
          "",
          null,
          "fx-deactivated-company",
        ],
      ),
    ).rejects.toThrow();

    const after = await db.ownerQuery<{ n: number }>(
      "select count(*)::int as n from public.fx_transactions where company_id = $1",
      [ALPHA],
    );
    expect(after[0]!.n).toBe(before[0]!.n);
  });

  it("keeps the company visible to platform staff", async () => {
    await setActive(ALPHA, false);

    const platform = db.asUser(USERS.platformOwner);
    expect(await platform.scalar<boolean>("select private.is_platform_staff()")).toBe(true);
    expect(await platform.count("companies", "id = $1", [ALPHA])).toBe(1);
    expect(await platform.count("branches", "company_id = $1", [ALPHA])).toBeGreaterThan(0);
  });

  it("restores its people's access when reactivated", async () => {
    await setActive(ALPHA, false);
    await setActive(ALPHA, true);

    const alpha = db.asUser(USERS.alphaAdmin);
    expect(await alpha.scalar("select public.current_company_id()")).toBe(ALPHA);
    expect(await alpha.count("branches", "company_id = $1", [ALPHA])).toBeGreaterThan(0);
    expect(await alpha.count("journal_entries", "company_id = $1", [ALPHA])).toBeGreaterThan(0);
  });
});
