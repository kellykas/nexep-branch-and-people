// Cross-company reads and writes.
//
// The fixture seeds two complete companies. Alpha must never see, change,
// delete or write into Beta's rows, and anonymous callers must see no tenant
// rows at all. The table sweeps read the catalog instead of hard-coding a list,
// so a table added later without a company_isolation policy fails this file.

import { afterAll, beforeAll, describe, expect, it } from "vitest";
import {
  COMPANIES,
  FIXTURE,
  USERS,
  setupTestDatabase,
  type Session,
  type TestDatabase,
} from "./harness";

let db: TestDatabase;
let alpha: Session;
let beta: Session;
let anon: Session;

beforeAll(async () => {
  db = await setupTestDatabase();
  alpha = db.asUser(USERS.alphaAdmin);
  beta = db.asUser(USERS.betaAdmin);
  anon = db.asAnon();
}, 180_000);

afterAll(async () => {
  await db?.close();
});

interface TenantTable {
  table: string;
  readable: boolean;
  updatable: boolean;
  deletable: boolean;
  alphaRows: number;
  betaRows: number;
}

/**
 * Tables that carry a company_id without being tenant data. The platform audit
 * trail records actions about a company, including after it is deleted; it is
 * not readable by companies and must not be held to tenant isolation rules.
 */
const NOT_TENANT_TABLES = new Set(["platform_audit_log"]);

/** Every tenant table, with the API privileges and fixture row counts. */
async function tenantTableStatus(): Promise<TenantTable[]> {
  const tables = await db.ownerQuery<{ table: string }>(`
    select c.relname as table
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public'
      and c.relkind = 'r'
      and exists (
        select 1 from information_schema.columns col
        where col.table_schema = 'public'
          and col.table_name = c.relname
          and col.column_name = 'company_id'
      )
    order by 1
  `);

  return Promise.all(
    tables
      .filter(({ table }) => !NOT_TENANT_TABLES.has(table))
      .map(async ({ table }) => {
        const privileges = await db.ownerQuery<{
          readable: boolean;
          updatable: boolean;
          deletable: boolean;
          alpha_rows: number;
          beta_rows: number;
        }>(
          `select
           has_table_privilege('authenticated', $1, 'SELECT') as readable,
           has_table_privilege('authenticated', $1, 'UPDATE') as updatable,
           has_table_privilege('authenticated', $1, 'DELETE') as deletable,
           (select count(*)::int from public.${table} where company_id = $2) as alpha_rows,
           (select count(*)::int from public.${table} where company_id = $3) as beta_rows`,
          [`public.${table}`, COMPANIES.alpha, COMPANIES.beta],
        );
        const row = privileges[0]!;
        return {
          table,
          readable: row.readable,
          updatable: row.updatable,
          deletable: row.deletable,
          alphaRows: row.alpha_rows,
          betaRows: row.beta_rows,
        };
      }),
  );
}

describe("fixture", () => {
  it("seeds both companies in every tenant table, so the sweeps cannot pass vacuously", async () => {
    const statuses = await tenantTableStatus();
    expect(statuses.length).toBeGreaterThanOrEqual(25);

    const unseeded = statuses
      .filter((status) => status.alphaRows === 0 || status.betaRows === 0)
      .map((status) => status.table);
    expect(unseeded, "add rows for both companies to supabase/tests/fixture.sql").toEqual([]);
  });
});

describe("reads", () => {
  it("shows every readable tenant table its own rows and none of the other company's", async () => {
    const statuses = (await tenantTableStatus()).filter((status) => status.readable);
    expect(statuses.length).toBeGreaterThan(0);

    const problems: string[] = [];
    for (const status of statuses) {
      const own = await alpha.count(status.table, "company_id = $1", [COMPANIES.alpha]);
      const foreign = await alpha.count(status.table, "company_id = $1", [COMPANIES.beta]);
      if (own !== status.alphaRows) {
        problems.push(`${status.table}: Alpha sees ${own} of its own ${status.alphaRows} rows`);
      }
      if (foreign !== 0) {
        problems.push(`${status.table}: Alpha sees ${foreign} Beta rows`);
      }
    }
    expect(problems).toEqual([]);
  });

  it("shows Beta the same, from the other side", async () => {
    const statuses = (await tenantTableStatus()).filter((status) => status.readable);
    const problems: string[] = [];
    for (const status of statuses) {
      const own = await beta.count(status.table, "company_id = $1", [COMPANIES.beta]);
      const foreign = await beta.count(status.table, "company_id = $1", [COMPANIES.alpha]);
      if (own !== status.betaRows)
        problems.push(`${status.table}: Beta sees ${own}/${status.betaRows}`);
      if (foreign !== 0) problems.push(`${status.table}: Beta sees ${foreign} Alpha rows`);
    }
    expect(problems).toEqual([]);
  });

  it("gives anonymous callers no rows in any tenant table", async () => {
    const statuses = await tenantTableStatus();
    const problems: string[] = [];
    for (const status of statuses) {
      let visible: number;
      try {
        visible = await anon.count(status.table);
      } catch (error) {
        // Most tenant tables grant anon nothing at all, so Postgres refuses the
        // read before row level security even runs. That is the strictest answer.
        if ((error as { code?: string }).code === "42501") continue;
        throw error;
      }
      if (visible !== 0) problems.push(`${status.table}: anon sees ${visible} rows`);
    }
    expect(problems).toEqual([]);
  });

  it("keeps staff profiles and their roles inside the company", async () => {
    const alphaStaff = await alpha.query<{ id: string; company_id: string }>(
      "select id, company_id from public.profiles",
    );
    expect(alphaStaff.map((row) => row.id).sort()).toEqual(
      [USERS.alphaAdmin, USERS.alphaTeller].sort(),
    );
    expect(new Set(alphaStaff.map((row) => row.company_id))).toEqual(new Set([COMPANIES.alpha]));

    const betaRoles = await alpha.count("user_roles", "user_id = $1", [USERS.betaAdmin]);
    expect(betaRoles).toBe(0);
    const betaAssignments = await alpha.count("branch_assignments", "user_id = $1", [
      USERS.betaTeller,
    ]);
    expect(betaAssignments).toBe(0);
  });

  it("does not hand a company another company's settings or branches", async () => {
    const settings = await alpha.query<{ company_name: string; tax_number: string }>(
      "select company_name, tax_number from public.company_settings",
    );
    expect(settings).toHaveLength(1);
    expect(settings[0]?.tax_number).toBe("TIN-ALPHA");

    const branches = await alpha.query<{ code: string }>(
      "select code from public.branches order by code",
    );
    expect(branches.map((row) => row.code)).toEqual(["MAIN", "UP"]);

    const betaBranch = await alpha.count("branches", "id = $1", [FIXTURE.betaBranch]);
    expect(betaBranch).toBe(0);
  });

  it("gives platform staff every company's rows, which is what control-everything means", async () => {
    const platform = db.asUser(USERS.platformOwner);
    const alphaBranches = await db.ownerQuery<{ n: number }>(
      "select count(*)::int as n from public.branches where company_id = $1",
      [COMPANIES.alpha],
    );
    const totalBranches = await db.ownerQuery<{ n: number }>(
      "select count(*)::int as n from public.branches",
    );
    expect(await platform.count("branches")).toBe(totalBranches[0]!.n);
    expect(await platform.count("branches", "company_id = $1", [COMPANIES.alpha])).toBe(
      alphaBranches[0]!.n,
    );
    expect(await platform.count("profiles", "id = $1", [USERS.alphaAdmin])).toBe(1);
  });

  it("stops showing rows the moment a profile is deactivated", async () => {
    await db.ownerQuery("update public.profiles set active = false where id = $1", [
      USERS.alphaTeller,
    ]);
    try {
      const teller: Session = db.asUser(USERS.alphaTeller);
      expect(await teller.count("branches")).toBe(0);
      expect(await teller.count("fx_transactions")).toBe(0);
    } finally {
      await db.ownerQuery("update public.profiles set active = true where id = $1", [
        USERS.alphaTeller,
      ]);
    }
    const back = await db
      .asUser(USERS.alphaTeller)
      .query<{ code: string }>("select code from public.branches");
    expect(back.map((row) => row.code)).toEqual(["MAIN"]);
  });
});

describe("writes", () => {
  it("refuses to update or delete another company's rows in every tenant table", async () => {
    const statuses = await tenantTableStatus();
    const problems: string[] = [];
    for (const status of statuses) {
      if (status.updatable) {
        const updated = await alpha.query(
          `update public.${status.table} set company_id = company_id
            where company_id = $1 returning 1 as touched`,
          [COMPANIES.beta],
        );
        if (updated.length !== 0)
          problems.push(`${status.table}: Alpha updated ${updated.length} Beta rows`);
        const betaStill = await db.ownerQuery<{ n: number }>(
          `select count(*)::int as n from public.${status.table} where company_id = $1`,
          [COMPANIES.beta],
        );
        if (betaStill[0]?.n !== status.betaRows) {
          problems.push(`${status.table}: Beta row count changed to ${betaStill[0]?.n}`);
        }
      }
      if (status.deletable) {
        const deleted = await alpha.query(
          `delete from public.${status.table} where company_id = $1 returning 1 as touched`,
          [COMPANIES.beta],
        );
        if (deleted.length !== 0)
          problems.push(`${status.table}: Alpha deleted ${deleted.length} Beta rows`);
        const betaStill = await db.ownerQuery<{ n: number }>(
          `select count(*)::int as n from public.${status.table} where company_id = $1`,
          [COMPANIES.beta],
        );
        if (betaStill[0]?.n !== status.betaRows) {
          problems.push(`${status.table}: Beta row count changed to ${betaStill[0]?.n}`);
        }
      }
    }
    expect(problems).toEqual([]);
  });

  it("binds an insert with no company to the caller's company", async () => {
    const rows = await alpha.query<{ company_id: string }>(
      "insert into public.branches (code, name) values ('NEW1', 'New Branch') returning company_id",
    );
    expect(rows[0]?.company_id).toBe(COMPANIES.alpha);
    expect(await alpha.count("branches", "code = 'NEW1'")).toBe(1);
    expect(await beta.count("branches", "code = 'NEW1'")).toBe(0);
  });

  it("refuses an insert that names another company", async () => {
    await expect(
      alpha.query(
        "insert into public.branches (company_id, code, name) values ($1, 'BAD1', 'Smuggled') returning id",
        [COMPANIES.beta],
      ),
    ).rejects.toThrow(/row-level security/);
    expect(await db.ownerQuery("select 1 from public.branches where code = 'BAD1'")).toHaveLength(
      0,
    );
  });

  it("refuses to move a row into another company", async () => {
    const customer = await db.ownerQuery<{ id: string; name: string }>(
      "select id, name from public.customers where company_id = $1 limit 1",
      [COMPANIES.alpha],
    );
    const id = customer[0]!.id;
    await expect(
      alpha.query("update public.customers set company_id = $1 where id = $2 returning id", [
        COMPANIES.beta,
        id,
      ]),
    ).rejects.toThrow(/row-level security/);
  });

  it("rejects an expense paid through another company's branch", async () => {
    await expect(
      alpha.query(
        `insert into public.expenses (category, description, amount, branch_id)
         values ('rent', 'Cross company rent', 1000, $1) returning id`,
        [FIXTURE.betaBranch],
      ),
    ).rejects.toThrow(/row-level security|foreign key/);
  });

  it("rejects a customer pinned to another company's branch", async () => {
    await expect(
      alpha.query(
        `insert into public.customers (name, phone, branch_id)
         values ('Cross Customer', '0700000000', $1) returning id`,
        [FIXTURE.betaBranch],
      ),
    ).rejects.toThrow(/foreign key/);
  });

  it("does not let a company edit another company's settings", async () => {
    const changed = await alpha.query(
      "update public.company_settings set company_name = 'Hijacked' where company_id = $1 returning company_id",
      [COMPANIES.beta],
    );
    expect(changed).toHaveLength(0);
    const betaSettings = await db.ownerQuery<{ company_name: string }>(
      "select company_name from public.company_settings where company_id = $1",
      [COMPANIES.beta],
    );
    expect(betaSettings[0]?.company_name).not.toBe("Hijacked");
  });
});
