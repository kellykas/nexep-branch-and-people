// Throwaway-database harness for the tenant regression suite.
//
// Each test file gets its own database: create, apply supabase/tests/bootstrap.sql
// (the Supabase shims), apply every migration in supabase/migrations in filename
// order, apply supabase/tests/fixture.sql, run the file's tests, drop the
// database. Nothing in here copies the migrations: the suite runs the SQL that
// ships, so a change to a policy, grant or security-definer function is
// exercised exactly as production would exercise it.
//
// Postgres is expected to be reachable at TEST_DATABASE_URL (default
// postgresql://postgres:postgres@127.0.0.1:5432/postgres). The connecting role
// must be able to create and drop databases.
//
// Tests never connect as the owner. Every session switches into the same role
// PostgREST would use (anon, authenticated, service_role) with `set local role`
// and sets the JWT subject with `set_config(..., true)`, so row level security
// and function grants apply precisely as they do for the API.

import { randomUUID } from "node:crypto";
import { readFile, readdir } from "node:fs/promises";
import { join } from "node:path";
import postgres from "postgres";

const TESTS_DIR = join(import.meta.dirname);
const MIGRATIONS_DIR = join(TESTS_DIR, "..", "migrations");

const ADMIN_URL =
  process.env["TEST_DATABASE_URL"] ?? "postgresql://postgres:postgres@127.0.0.1:5432/postgres";

/** The two companies the fixture creates, and the people who sign in to them. */
export const COMPANIES = {
  alpha: "11111111-1111-4111-8111-111111111111",
  beta: "22222222-2222-4222-8222-222222222222",
} as const;

export const USERS = {
  alphaAdmin: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0001",
  alphaTeller: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0002",
  betaAdmin: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0001",
  betaTeller: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0002",
  platformOwner: "ffffffff-ffff-4fff-8fff-ffffffff0001",
} as const;

/** Rows the fixture gives each company; read them by id as the owner. */
export const FIXTURE = {
  alphaBranch: "10000000-0000-4000-8000-000000000001",
  alphaBranchTwo: "10000000-0000-4000-8000-000000000003",
  betaBranch: "20000000-0000-4000-8000-000000000002",
  betaBranchTwo: "20000000-0000-4000-8000-000000000004",
  alphaFx: "f1000000-0000-4000-8000-0000000000a1",
  betaFx: "f2000000-0000-4000-8000-0000000000b1",
  alphaMomo: "d1000000-0000-4000-8000-0000000000d1",
  betaMomo: "d2000000-0000-4000-8000-0000000000d2",
  alphaPayment: "51000000-0000-4000-8000-0000000000a1",
  alphaClosedPayment: "51000000-0000-4000-8000-0000000000a2",
  betaPayment: "52000000-0000-4000-8000-0000000000b1",
  betaClosedPayment: "52000000-0000-4000-8000-0000000000b2",
  alphaCardToken: "a0000000-0000-4000-8000-00000000000b",
  betaCardToken: "b0000000-0000-4000-8000-00000000000b",
  alphaRequestToken: "alpha-token-0001",
  betaRequestToken: "beta-token-0001",
  /** Reference data that exists for Beta only. */
  betaOnlyCurrency: "GBP",
  betaOnlyNetwork: "airtel",
} as const;

type Role = "anon" | "authenticated" | "service_role";

function quoteIdentifier(name: string): string {
  if (!/^[a-z0-9_]+$/.test(name)) {
    throw new Error(`Unsafe identifier in test harness: ${name}`);
  }
  return `"${name}"`;
}

// String surgery rather than new URL(): a Unix-socket connection string such as
// postgresql://postgres:@/postgres?host=/tmp/pgdata has an empty host, which
// URL() rejects even though postgres.js understands it.
function withDatabase(url: string, database: string): string {
  const match = /^([a-z]+:\/\/[^/?]*)\/([^?]*)(\?.*)?$/i.exec(url);
  if (!match) throw new Error(`Cannot derive a database URL from TEST_DATABASE_URL: ${url}`);
  return `${match[1]}/${database}${match[3] ?? ""}`;
}

/**
 * A session that runs every statement in its own transaction as one of the API
 * roles. Stateless on purpose: no test can leak a claim or a role into the
 * next one.
 */
export interface Session {
  /** Run arbitrary SQL as this caller. */
  query<T = Record<string, unknown>>(text: string, params?: unknown[]): Promise<T[]>;
  /** First column of the first row, or null. */
  scalar<T = unknown>(text: string, params?: unknown[]): Promise<T | null>;
  /** How many rows of `table` this caller can see, optionally filtered. */
  count(table: string, where?: string, params?: unknown[]): Promise<number>;
}

/** A fresh, migrated, fixture-loaded database, plus sessions for each caller. */
export interface TestDatabase {
  /** URL of the throwaway database, if a test needs its own client. */
  url: string;
  /** Query as the database owner (bypasses row level security). */
  ownerQuery<T = Record<string, unknown>>(text: string, params?: unknown[]): Promise<T[]>;
  asUser(userId: string): Session;
  asAnon(): Session;
  asService(): Session;
  /** Drop the database and close every connection. Call from afterAll. */
  close(): Promise<void>;
}

function makeSession(
  sql: postgres.Sql,
  role: Role,
  userId: string | null,
): Session {
  const run = async <T>(text: string, params: unknown[]): Promise<T[]> => {
    const rows = await sql.begin(async (tx) => {
      await tx.unsafe(`set local role ${role}`);
      if (userId !== null) {
        await tx`select set_config('request.jwt.claim.sub', ${userId}, true)`;
      }
      return (await tx.unsafe(text, params as never[])) as unknown[];
    });
    return rows as T[];
  };

  return {
    query: run,
    async scalar<T = unknown>(text: string, params: unknown[] = []) {
      const rows = await run<Record<string, unknown>>(text, params);
      const first = rows[0];
      if (!first) return null;
      return Object.values(first)[0] as T;
    },
    async count(table: string, where = "", params: unknown[] = []) {
      const filter = where ? ` where ${where}` : "";
      const rows = await run<{ n: number }>(
        `select count(*)::int as n from public.${quoteIdentifier(table)}${filter}`,
        params,
      );
      return rows[0]?.n ?? 0;
    },
  };
}

async function sqlFiles(directory: string, filter?: (name: string) => boolean) {
  const names = (await readdir(directory))
    .filter((name) => name.endsWith(".sql"))
    .filter((name) => (filter ? filter(name) : true))
    .sort();
  return names;
}

/**
 * Create and load a throwaway database. Throws (and drops the database) if the
 * bootstrap, any migration or the fixture fails: a schema that no longer
 * applies is a build failure, not a skipped test.
 */
export async function setupTestDatabase(): Promise<TestDatabase> {
  const admin = postgres(ADMIN_URL, {
    max: 1,
    onnotice: () => {},
    prepare: false,
  });

  const database = `tenant_test_${randomUUID().replace(/-/g, "").slice(0, 20)}`;
  const url = withDatabase(ADMIN_URL, database);

  let sql: postgres.Sql | undefined;

  const drop = async () => {
    await sql?.end({ timeout: 5 }).catch(() => {});
    await admin
      .unsafe(`drop database if exists ${quoteIdentifier(database)} with (force)`)
      .catch(() => {});
    await admin.end({ timeout: 5 }).catch(() => {});
  };

  try {
    await admin.unsafe(`create database ${quoteIdentifier(database)}`);
    sql = postgres(url, {
      max: 5,
      onnotice: () => {},
      prepare: false,
    });

    await sql.unsafe(await readFile(join(TESTS_DIR, "bootstrap.sql"), "utf8")).simple();

    for (const name of await sqlFiles(MIGRATIONS_DIR)) {
      const body = await readFile(join(MIGRATIONS_DIR, name), "utf8");
      try {
        await sql.unsafe(body).simple();
      } catch (error) {
        throw new Error(`Migration ${name} failed to apply: ${(error as Error).message}`, {
          cause: error,
        });
      }
    }

    try {
      await sql.unsafe(await readFile(join(TESTS_DIR, "fixture.sql"), "utf8")).simple();
    } catch (error) {
      throw new Error(`Fixture failed to apply: ${(error as Error).message}`, { cause: error });
    }

    const client = sql;
    return {
      url,
      async ownerQuery<T = Record<string, unknown>>(text: string, params: unknown[] = []) {
        return (await client.unsafe(text, params as never[])) as unknown as T[];
      },
      asUser(userId: string) {
        return makeSession(client, "authenticated", userId);
      },
      asAnon() {
        return makeSession(client, "anon", null);
      },
      asService() {
        return makeSession(client, "service_role", null);
      },
      close: drop,
    };
  } catch (error) {
    await drop();
    throw error;
  }
}

/** Tenant tables: every public table that carries a company_id column. */
export async function tenantTables(db: TestDatabase): Promise<string[]> {
  const rows = await db.ownerQuery<{ table_name: string }>(`
    select c.relname as table_name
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
  return rows.map((row) => row.table_name);
}

/** Columns of a public table, from the catalog. */
export async function tableColumns(db: TestDatabase, table: string): Promise<string[]> {
  const rows = await db.ownerQuery<{ column_name: string }>(
    `select column_name from information_schema.columns
      where table_schema = 'public' and table_name = $1
      order by ordinal_position`,
    [table],
  );
  return rows.map((row) => row.column_name);
}
