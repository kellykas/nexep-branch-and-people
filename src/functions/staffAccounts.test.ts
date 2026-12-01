/**
 * Company guards on employee account administration.
 *
 * A company administrator reaches update and delete through server functions
 * that use the service role, which bypasses RLS. The only thing stopping one
 * company from editing another company's employee is `assertSameCompany`, so
 * these tests drive the real handlers with two companies in the database and
 * check that the cross-company calls fail before anything is written.
 */
import { beforeEach, describe, expect, it, vi } from "vitest";

const mock = vi.hoisted(() => {
  const ALPHA = "11111111-1111-1111-1111-111111111111";
  const BETA = "22222222-2222-2222-2222-222222222222";
  const ADMIN = "aaaaaaaa-0000-0000-0000-000000000001";
  const ALPHA_TELLER = "aaaaaaaa-0000-0000-0000-000000000002";
  const BETA_TELLER = "bbbbbbbb-0000-0000-0000-000000000002";
  const NO_COMPANY = "dddddddd-0000-0000-0000-000000000004";
  const OWNER = "aaaaaaaa-0000-0000-0000-000000000003";

  type Row = Record<string, unknown>;

  const initial: Record<string, Row[]> = {
    profiles: [
      {
        id: ADMIN,
        company_id: ALPHA,
        display_name: "Alice Admin",
        email: "alice@alpha.test",
        active: true,
      },
      {
        id: ALPHA_TELLER,
        company_id: ALPHA,
        display_name: "Tom Teller",
        email: "tom@alpha.test",
        active: true,
      },
      {
        id: BETA_TELLER,
        company_id: BETA,
        display_name: "Bea Teller",
        email: "bea@beta.test",
        active: true,
      },
      {
        id: NO_COMPANY,
        company_id: null,
        display_name: "Una Attached",
        email: "una@none.test",
        active: true,
      },
      {
        id: OWNER,
        company_id: ALPHA,
        display_name: "Olivia Owner",
        email: "olivia@alpha.test",
        active: true,
      },
    ],
    user_roles: [
      { user_id: ADMIN, company_id: ALPHA, role: "super_admin" },
      { user_id: OWNER, company_id: ALPHA, role: "company_owner" },
      { user_id: ALPHA_TELLER, company_id: ALPHA, role: "forex_teller" },
      { user_id: BETA_TELLER, company_id: BETA, role: "forex_teller" },
    ],
    branches: [
      { id: "b-alpha", company_id: ALPHA, code: "A", active: true },
      { id: "b-beta", company_id: BETA, code: "B", active: true },
    ],
    branch_assignments: [] as Row[],
  };

  const db: Record<string, Row[]> = structuredClone(initial);
  const writes: string[] = [];

  class Query {
    private op: "select" | "insert" | "upsert" | "update" | "delete" = "select";
    private filters: { column: string; value: unknown }[] = [];
    private payload: unknown = null;
    private countMode = false;

    constructor(private table: string) {}

    select(_columns?: string, options?: { count?: string; head?: boolean }) {
      if (options?.count === "exact") this.countMode = true;
      return this;
    }
    insert(payload: unknown) {
      this.op = "insert";
      this.payload = payload;
      return this;
    }
    upsert(payload: unknown) {
      this.op = "upsert";
      this.payload = payload;
      return this;
    }
    update(payload: unknown) {
      this.op = "update";
      this.payload = payload;
      return this;
    }
    delete() {
      this.op = "delete";
      return this;
    }
    eq(column: string, value: unknown) {
      this.filters.push({ column, value });
      return this;
    }
    in(column: string, values: unknown[]) {
      this.filters.push({ column, value: { in: values } });
      return this;
    }
    order() {
      return this;
    }
    limit() {
      return this;
    }

    private rows(): Row[] {
      return (db[this.table] ?? []).filter((row) =>
        this.filters.every(({ column, value }) => {
          const expected = value as { in?: unknown[] };
          if (expected && typeof expected === "object" && Array.isArray(expected.in)) {
            return expected.in.includes(row[column]);
          }
          return row[column] === value;
        }),
      );
    }

    private run() {
      if (this.op === "select") {
        const rows = this.rows();
        return this.countMode
          ? { data: null, count: rows.length, error: null }
          : { data: rows, error: null };
      }

      writes.push(`${this.table}.${this.op}`);
      if (this.op === "insert" || this.op === "upsert") {
        const items = (Array.isArray(this.payload) ? this.payload : [this.payload]) as Row[];
        db[this.table] = [...(db[this.table] ?? []), ...items];
      }
      if (this.op === "update") {
        const patch = this.payload as Row;
        db[this.table] = (db[this.table] ?? []).map((row) =>
          this.rows().includes(row) ? { ...row, ...patch } : row,
        );
      }
      if (this.op === "delete") {
        const doomed = this.rows();
        db[this.table] = (db[this.table] ?? []).filter((row) => !doomed.includes(row));
      }
      return { data: null, error: null };
    }

    maybeSingle() {
      const rows = this.rows();
      return Promise.resolve({ data: rows[0] ?? null, error: null });
    }

    then(resolve: (value: unknown) => unknown, reject?: (reason: unknown) => unknown) {
      return Promise.resolve(this.run()).then(resolve, reject);
    }
  }

  const supabaseAdmin = {
    auth: {
      getUser: async (token: string) => {
        if (token === "token-admin") return { data: { user: { id: ADMIN } }, error: null };
        if (token === "token-teller") return { data: { user: { id: ALPHA_TELLER } }, error: null };
        if (token === "token-owner") return { data: { user: { id: OWNER } }, error: null };
        return { data: { user: null }, error: { message: "invalid token" } };
      },
      admin: {
        createUser: async () => {
          writes.push("auth.createUser");
          return { data: { user: { id: "new-user" } }, error: null };
        },
        updateUserById: async () => {
          writes.push("auth.updateUserById");
          return { data: { user: { id: "x" } }, error: null };
        },
        deleteUser: async () => {
          writes.push("auth.deleteUser");
          return { data: {}, error: null };
        },
      },
    },
    from: (table: string) => new Query(table),
  };

  /** Mirrors createServerFn(...).validator(...).handler(...) so handlers can be called directly. */
  function chain() {
    const built: {
      validate?: (input: unknown) => unknown;
      run?: (context: { data: never }) => Promise<unknown>;
    } = {};
    const api = {
      validator(fn: (input: unknown) => unknown) {
        built.validate = fn;
        return api;
      },
      handler(fn: (context: { data: never }) => Promise<unknown>) {
        built.run = fn;
        return built;
      },
    };
    return api;
  }

  return {
    ids: { ALPHA, BETA, ADMIN, OWNER, ALPHA_TELLER, BETA_TELLER, NO_COMPANY },
    profiles: () => db["profiles"] ?? [],
    writes,
    supabaseAdmin,
    chain,
    reset() {
      for (const table of Object.keys(initial))
        db[table] = structuredClone(initial[table] as Row[]);
      writes.length = 0;
    },
  };
});

vi.mock("@/services/backend-client.server", () => ({ supabaseAdmin: mock.supabaseAdmin }));
vi.mock("@tanstack/react-start", () => ({ createServerFn: () => mock.chain() }));

const { assertSameCompany, assertStaffAdmin, callerCompanyId } = await import("./staffAdmin");
const { updateStaffAccountFn, deleteStaffAccountFn } = await import("./staffAccounts");

const { ALPHA, BETA_TELLER, ADMIN, ALPHA_TELLER, NO_COMPANY } = mock.ids;

interface ServerFn {
  validate: (input: unknown) => unknown;
  run: (context: { data: never }) => Promise<unknown>;
}

/** Runs a server function the way the framework does: validate, then handle. */
async function invoke(fn: unknown, input: unknown): Promise<unknown> {
  const serverFn = fn as ServerFn;
  return serverFn.run({ data: serverFn.validate(input) as never });
}

function updateInput(userId: string, overrides: Record<string, unknown> = {}) {
  return {
    accessToken: "token-admin",
    userId,
    displayName: "Renamed Employee",
    active: true,
    roles: ["forex_teller"],
    password: null,
    ...overrides,
  };
}

function deleteInput(userId: string, accessToken = "token-admin") {
  return { accessToken, userId };
}

beforeEach(() => mock.reset());

describe("company guards", () => {
  it("resolves the caller's company", async () => {
    await expect(callerCompanyId({ userId: ADMIN })).resolves.toBe(ALPHA);
  });

  it("refuses a caller that is not attached to a company", async () => {
    await expect(callerCompanyId({ userId: NO_COMPANY })).rejects.toThrow(
      /not attached to a company/i,
    );
  });

  it("accepts an employee of the caller's company", async () => {
    await expect(assertSameCompany({ userId: ADMIN }, ALPHA_TELLER)).resolves.toBe(ALPHA);
  });

  it("rejects an employee of another company", async () => {
    await expect(assertSameCompany({ userId: ADMIN }, BETA_TELLER)).rejects.toThrow(
      /belongs to another company/i,
    );
  });

  it("rejects a user with no company and an unknown user", async () => {
    await expect(assertSameCompany({ userId: ADMIN }, NO_COMPANY)).rejects.toThrow(
      /belongs to another company/i,
    );
    await expect(
      assertSameCompany({ userId: ADMIN }, "00000000-0000-0000-0000-000000000000"),
    ).rejects.toThrow(/belongs to another company/i);
  });

  it("only accepts administrators", async () => {
    await expect(assertStaffAdmin({ userId: ADMIN })).resolves.toBeUndefined();
    await expect(assertStaffAdmin({ userId: ALPHA_TELLER })).rejects.toThrow(/only a super admin/i);
  });
});

describe("updateStaffAccountFn", () => {
  it("refuses another company's employee and writes nothing", async () => {
    await expect(invoke(updateStaffAccountFn, updateInput(BETA_TELLER))).rejects.toThrow(
      /belongs to another company/i,
    );

    // The guard must run before the service-role writes, not after them.
    expect(mock.writes).toEqual([]);
  });

  it("refuses another company's employee even when the password is being reset", async () => {
    await expect(
      invoke(updateStaffAccountFn, updateInput(BETA_TELLER, { password: "another-password" })),
    ).rejects.toThrow(/belongs to another company/i);

    expect(mock.writes).toEqual([]);
  });

  it("refuses a caller who is only an employee", async () => {
    await expect(
      invoke(updateStaffAccountFn, updateInput(ALPHA_TELLER, { accessToken: "token-teller" })),
    ).rejects.toThrow(/only a super admin/i);

    expect(mock.writes).toEqual([]);
  });

  it("refuses an unknown or unattached employee", async () => {
    await expect(invoke(updateStaffAccountFn, updateInput(NO_COMPANY))).rejects.toThrow(
      /belongs to another company/i,
    );

    expect(mock.writes).toEqual([]);
  });

  it("stops a company owner granting the super admin role", async () => {
    await expect(
      invoke(
        updateStaffAccountFn,
        updateInput(ALPHA_TELLER, { accessToken: "token-owner", roles: ["super_admin"] }),
      ),
    ).rejects.toThrow(/only a super admin can grant/i);

    expect(mock.writes).toEqual([]);
  });

  it("lets a company owner grant ordinary roles", async () => {
    await expect(
      invoke(
        updateStaffAccountFn,
        updateInput(ALPHA_TELLER, { accessToken: "token-owner", roles: ["branch_manager"] }),
      ),
    ).resolves.toBeUndefined();

    expect(mock.writes).toContain("user_roles.insert");
  });

  it("still updates an employee of the caller's own company", async () => {
    await expect(invoke(updateStaffAccountFn, updateInput(ALPHA_TELLER))).resolves.toBeUndefined();

    expect(mock.writes).toContain("profiles.update");
    expect(mock.writes).toContain("user_roles.insert");
    expect(mock.profiles().find((row) => row["id"] === ALPHA_TELLER)).toMatchObject({
      display_name: "Renamed Employee",
      company_id: ALPHA,
    });
    // The other company's employee is untouched.
    expect(mock.profiles().find((row) => row["id"] === BETA_TELLER)).toMatchObject({
      display_name: "Bea Teller",
    });
  });
});

describe("deleteStaffAccountFn", () => {
  it("refuses another company's employee and deletes nothing", async () => {
    await expect(invoke(deleteStaffAccountFn, deleteInput(BETA_TELLER))).rejects.toThrow(
      /belongs to another company/i,
    );

    expect(mock.writes).toEqual([]);
    expect(mock.profiles().some((row) => row["id"] === BETA_TELLER)).toBe(true);
  });

  it("refuses a caller who is only an employee", async () => {
    await expect(
      invoke(deleteStaffAccountFn, deleteInput(ALPHA_TELLER, "token-teller")),
    ).rejects.toThrow(/only a super admin/i);

    expect(mock.writes).toEqual([]);
  });

  it("still deletes an employee of the caller's own company", async () => {
    await expect(invoke(deleteStaffAccountFn, deleteInput(ALPHA_TELLER))).resolves.toBeUndefined();

    expect(mock.profiles().some((row) => row["id"] === ALPHA_TELLER)).toBe(false);
    expect(mock.profiles().some((row) => row["id"] === BETA_TELLER)).toBe(true);
  });

  it("does not let an administrator delete their own account", async () => {
    await expect(invoke(deleteStaffAccountFn, deleteInput(ADMIN))).rejects.toThrow(
      /cannot delete your own account/i,
    );

    expect(mock.writes).toEqual([]);
  });
});
