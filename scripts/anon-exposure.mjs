#!/usr/bin/env node
/**
 * Anonymous exposure check.
 *
 * Probes the deployed Supabase project with the publishable key and no session,
 * the same way an unauthenticated visitor would, and fails when something that
 * should be closed answers anyway.
 *
 * What is checked
 *   tables     every public table created in supabase/migrations answers 401
 *   views      same, for views and materialised views
 *   functions  each argument-free, non-mutating function answers 401/404, and
 *              every function the app opens to visitors still answers
 *   storage    no bucket is public unless it is listed below, and no bucket can
 *              be listed anonymously
 *
 * Functions that take arguments or whose names look like they write are not
 * invoked: an argument mismatch looks just like a missing privilege over
 * PostgREST, and running a mutating routine to find out is not worth it. Those
 * are reported from the migrations instead, by replaying every GRANT and REVOKE
 * on the function, starting from PostgreSQL's default of EXECUTE to PUBLIC.
 *
 * Signed-in mode (optional)
 *   Proves the revokes did not close the app: a real account signs in and the
 *   checks become "these must work" for company tables, the staff RPCs, and a
 *   no-op update that exercises the updated_at trigger; a write to companies
 *   must still be refused with 42501. Credentials come from the environment so
 *   the password never appears in a command line:
 *
 *     SECURITY_CHECK_EMAIL=... SECURITY_CHECK_PASSWORD=... \
 *       node scripts/anon-exposure.mjs --signed-in
 *
 * Usage
 *   node scripts/anon-exposure.mjs              # anonymous checks only
 *   node scripts/anon-exposure.mjs --verbose    # list every passing probe too
 *   node scripts/anon-exposure.mjs --signed-in  # also prove signed-in access
 *
 * Environment: VITE_SUPABASE_URL and VITE_SUPABASE_PUBLISHABLE_KEY from the
 * shell or from .env / .env.local. Only the publishable key is used; this script
 * must never be given a service-role key. Signed-in mode signs in through the
 * auth endpoint with that same publishable key.
 */
import { readFileSync, readdirSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = join(dirname(fileURLToPath(import.meta.url)), "..");
const VERBOSE = process.argv.includes("--verbose");
const SIGNED_IN = process.argv.includes("--signed-in");

/**
 * Tables an active staff member reads through the app. Each must answer 200 with
 * a session: these are the reads every screen depends on.
 *
 * Deliberately absent: platform_staff, platform_audit_log and
 * company_applications (platform-only, closed to clients), service_requests and
 * service_request_messages (reached through the staff RPCs), audit_log
 * (administrator-only).
 */
const AUTHENTICATED_READ_TABLES = [
  "accounts",
  "branch_assignments",
  "branches",
  "companies",
  "company_settings",
  "company_subscriptions",
  "currency_transfers",
  "customers",
  "expenses",
  "fx_amendments",
  "fx_currencies",
  "fx_deletions",
  "fx_rates",
  "fx_transactions",
  "incomes",
  "journal_entries",
  "journal_lines",
  "momo_network_floats",
  "momo_networks",
  "momo_pending_withdrawals",
  "momo_reversals",
  "momo_staff_floats",
  "momo_transactions",
  "profiles",
  "user_roles",
];

/**
 * Functions the product deliberately exposes to a visitor with no session. Each
 * one is a SECURITY DEFINER RPC that returns only the data its page needs.
 */
const INTENTIONAL_ANON_FUNCTIONS = new Set([
  "add_service_request_message",
  "create_service_request",
  "get_public_receipt",
  "get_public_receipt_company",
  "get_service_request",
  "get_staff_id_card",
  "public_branding",
  "submit_company_application",
]);

/** Buckets that are public on purpose: the logo loads on the sign-out screen. */
const INTENTIONAL_PUBLIC_BUCKETS = new Set(["branding"]);

/** Names that suggest a routine writes; never invoked by this check. */
const MUTATING_NAME =
  /^(claim|create|save|set|post|record|reverse|amend|delete|purge|provision|reset|submit|add|update|seed|approve|reject|assign|remove|link|generate|finali[sz]e|store|upload)_/i;

/** A 401/403/404 is a refusal; anything else means the request was served. */
const REFUSALS = new Set([401, 403, 404]);

function loadEnv() {
  const env = { ...process.env };
  for (const file of [".env.local", ".env"]) {
    let text;
    try {
      text = readFileSync(join(ROOT, file), "utf8");
    } catch {
      continue;
    }
    for (const line of text.split("\n")) {
      const match = /^\s*([A-Za-z0-9_]+)\s*=\s*(.*?)\s*$/.exec(line);
      if (!match || line.trimStart().startsWith("#")) continue;
      if (env[match[1]] !== undefined) continue;
      env[match[1]] = match[2].replace(/^(['"])(.*)\1$/, "$2");
    }
  }
  return env;
}

/**
 * Reads every migration in order and collects the objects that exist in public,
 * the functions with their argument list and SECURITY DEFINER flag, every
 * GRANT/REVOKE on a function, and the storage buckets.
 */
function parseMigrations() {
  const directory = join(ROOT, "supabase/migrations");
  const files = readdirSync(directory)
    .filter((name) => name.endsWith(".sql"))
    .sort();

  const tables = new Set();
  const views = new Set();
  const functions = new Map();
  const grants = [];
  const buckets = new Map();

  for (const file of files) {
    const sql = readFileSync(join(directory, file), "utf8");

    for (const match of sql.matchAll(
      /create\s+(?:or\s+replace\s+)?(table|view|materialized\s+view)\s+(?:if\s+not\s+exists\s+)?public\.(\w+)/gi,
    )) {
      const kind = match[1].toLowerCase();
      (kind === "table" ? tables : views).add(match[2]);
    }

    for (const match of sql.matchAll(
      /create\s+(?:or\s+replace\s+)?function\s+public\.(\w+)\s*\(([^)]*)\)([\s\S]{0,600})/gi,
    )) {
      const [, name, args, head] = match;
      const previous = functions.get(name);
      functions.set(name, {
        name,
        args: args.trim(),
        definer: /security\s+definer/i.test(head) || Boolean(previous?.definer),
      });
    }

    for (const match of sql.matchAll(
      /\b(grant|revoke)\b([^;]*?)\bon\s+function\s+public\.(\w+)\s*\([^)]*\)([^;]*);/gi,
    )) {
      const roles = /\b(?:to|from)\s+([\s\S]+)$/i.exec(match[4]);
      if (!roles) continue;
      grants.push({
        kind: match[1].toLowerCase(),
        name: match[3],
        roles: roles[1].split(",").map((role) => role.trim().toLowerCase()),
      });
    }

    for (const match of sql.matchAll(
      /insert\s+into\s+storage\.buckets[\s\S]*?values\s*\(\s*'([\w-]+)'\s*,\s*'[\w-]+'\s*,\s*(true|false)/gi,
    )) {
      buckets.set(match[1], match[2].toLowerCase() === "true");
    }
  }

  return { tables: [...tables].sort(), views: [...views].sort(), functions, grants, buckets };
}

/**
 * Replays a function's grants from the defaults that apply when it is created:
 * PostgreSQL grants EXECUTE to PUBLIC, and Supabase's schema defaults add an
 * explicit grant to anon. Either one lets an anonymous caller through, and
 * `revoke ... from public` alone does not remove the direct anon grant — which
 * is why several routines here are still callable without a session.
 */
function anonAccess(name, grants) {
  let publicExecute = true;
  let grantedToAnon = true;
  for (const grant of grants) {
    if (grant.name !== name) continue;
    const toPublic = grant.roles.includes("public");
    const toAnon = grant.roles.includes("anon");
    if (grant.kind === "grant") {
      if (toPublic) publicExecute = true;
      if (toAnon) grantedToAnon = true;
    } else {
      if (toPublic) publicExecute = false;
      if (toAnon) grantedToAnon = false;
    }
  }
  return {
    executable: publicExecute || grantedToAnon,
    viaPublic: publicExecute,
    viaAnon: grantedToAnon,
  };
}

function anonGrantReason(access) {
  const sources = [];
  if (access.viaPublic) sources.push("PUBLIC");
  if (access.viaAnon) sources.push("direct anon grant");
  return sources.join(" + ");
}

async function call(url, key, path, init = {}) {
  try {
    const response = await fetch(`${url}${path}`, {
      ...init,
      headers: { apikey: key, ...(init.headers ?? {}) },
      signal: AbortSignal.timeout(15_000),
    });
    const body = await response.text().catch(() => "");
    return { status: response.status, body };
  } catch (error) {
    return { status: 0, body: error instanceof Error ? error.message : String(error) };
  }
}

const failures = [];
const warnings = [];
const passes = [];

function fail(subject, detail) {
  failures.push({ subject, detail });
}
function warn(subject, detail) {
  warnings.push({ subject, detail });
}
function pass(subject) {
  passes.push(subject);
}

async function checkTables(url, key, tables) {
  for (const table of tables) {
    const { status, body } = await call(url, key, `/rest/v1/${table}?select=*&limit=1`);
    if (status === 200 || status === 206) {
      fail(`table ${table}`, `anonymous GET answered HTTP ${status}`);
    } else if (REFUSALS.has(status)) {
      pass(`table ${table} (${status})`);
    } else if (status === 0) {
      fail(`table ${table}`, `probe failed: ${body}`);
    } else {
      warn(`table ${table}`, `unexpected HTTP ${status}: ${body.slice(0, 120)}`);
    }
  }
}

async function checkFunctions(url, key, functions, grants) {
  for (const fn of functions.values()) {
    const intentional = INTENTIONAL_ANON_FUNCTIONS.has(fn.name);
    const probeable =
      fn.args === "" && !MUTATING_NAME.test(fn.name) && fn.name !== "create_staff_profile";

    if (!probeable) {
      const access = anonAccess(fn.name, grants);
      if (access.executable && !intentional) {
        warn(
          `function ${fn.name}`,
          `statically executable by anon (${anonGrantReason(access)} not revoked)${
            fn.definer ? ", SECURITY DEFINER" : ""
          }`,
        );
      } else {
        pass(`function ${fn.name} (not probed)`);
      }
      continue;
    }

    const { status, body } = await call(url, key, `/rest/v1/rpc/${fn.name}`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: "{}",
    });

    if (REFUSALS.has(status)) {
      if (intentional) {
        fail(
          `function ${fn.name}`,
          `public page depends on it but anonymous call was refused (HTTP ${status})`,
        );
      } else {
        pass(`function ${fn.name} (${status})`);
      }
    } else if (status === 0) {
      fail(`function ${fn.name}`, `probe failed: ${body}`);
    } else if (intentional) {
      pass(`function ${fn.name} (${status}, intentional)`);
    } else if (status >= 200 && status < 300) {
      fail(
        `function ${fn.name}`,
        `anonymous call ran and returned data (HTTP ${status}): ${body.slice(0, 120)}`,
      );
    } else {
      // It executed and refused inside the function body. The grant is still
      // there, which is what this check is about, but nothing came back.
      warn(
        `function ${fn.name}`,
        `executable by anon but refused internally (HTTP ${status}): ${body.slice(0, 100)}`,
      );
    }
  }

  for (const name of INTENTIONAL_ANON_FUNCTIONS) {
    if (!functions.has(name)) {
      warn(`function ${name}`, "listed as public-facing but not found in the migrations");
    }
  }
}

async function checkStorage(url, key, buckets) {
  for (const [bucket, isPublic] of buckets) {
    const object = await call(url, key, `/storage/v1/object/public/${bucket}/__anon_probe__.png`);
    const looksPublic = /NoSuchKey/i.test(object.body);
    const looksMissing = /NoSuchBucket/i.test(object.body);

    if (looksPublic && !isPublic) {
      fail(
        `bucket ${bucket}`,
        "object endpoint serves it publicly but the migration marks it private",
      );
    } else if (isPublic && !looksPublic && !looksMissing) {
      warn(
        `bucket ${bucket}`,
        `public probe answered HTTP ${object.status}: ${object.body.slice(0, 120)}`,
      );
    }

    // Listing is what leaks names. An unauthorised list answers 200 with [].
    const list = await call(url, key, `/storage/v1/object/list/${bucket}`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ prefix: "", limit: 3 }),
    });
    let entries = [];
    try {
      const parsed = JSON.parse(list.body);
      entries = Array.isArray(parsed) ? parsed : [];
    } catch {
      // Not JSON: refusal or error, which is fine.
    }

    if (entries.length > 0) {
      fail(`bucket ${bucket}`, `anonymous listing returned ${entries.length} object(s) by name`);
    } else if (isPublic && !INTENTIONAL_PUBLIC_BUCKETS.has(bucket)) {
      fail(`bucket ${bucket}`, "bucket is public but not on the intentional list");
    } else if (!isPublic) {
      if (looksMissing || looksPublic === false) {
        pass(`bucket ${bucket} (private, not listable)`);
      } else {
        pass(`bucket ${bucket} (private)`);
      }
    } else {
      pass(`bucket ${bucket} (public on purpose, listing empty)`);
    }
  }

  for (const bucket of INTENTIONAL_PUBLIC_BUCKETS) {
    if (!buckets.has(bucket))
      warn(`bucket ${bucket}`, "listed as public but not created in the migrations");
  }
}

/** Signs in with the publishable key; returns the access token, never printed. */
async function signIn(url, key, email, password) {
  const response = await fetch(`${url}/auth/v1/token?grant_type=password`, {
    method: "POST",
    headers: { apikey: key, "Content-Type": "application/json" },
    body: JSON.stringify({ email, password }),
    signal: AbortSignal.timeout(15_000),
  });
  const body = await response.text();
  if (!response.ok) {
    throw new Error(`sign-in failed (HTTP ${response.status}): ${body.slice(0, 160)}`);
  }
  const token = JSON.parse(body)?.access_token;
  if (!token) throw new Error("sign-in returned no access token");
  return token;
}

/**
 * Signed-in checks. Everything here is expected to succeed except the write to
 * companies, which 20261203120000_revoke_anon_table_grants.sql closed to clients.
 */
async function checkSignedIn(url, key, env) {
  const email = env.SECURITY_CHECK_EMAIL;
  const password = env.SECURITY_CHECK_PASSWORD;
  if (!email || !password) {
    console.error(
      "--signed-in needs SECURITY_CHECK_EMAIL and SECURITY_CHECK_PASSWORD in the environment.",
    );
    process.exit(2);
  }

  const token = await signIn(url, key, email, password);
  const auth = { Authorization: `Bearer ${token}` };
  console.log(`\nSigned in as ${email}`);

  for (const table of AUTHENTICATED_READ_TABLES) {
    const { status, body } = await call(url, key, `/rest/v1/${table}?select=*&limit=1`, {
      headers: auth,
    });
    if (status === 200 || status === 206) pass(`read ${table}`);
    else fail(`read ${table}`, `expected 200, got HTTP ${status}: ${body.slice(0, 120)}`);
  }

  let platformAccount = false;
  for (const rpc of ["current_company_id", "is_platform_staff", "staff_service_requests"]) {
    const { status, body } = await call(url, key, `/rest/v1/rpc/${rpc}`, {
      method: "POST",
      headers: { ...auth, "Content-Type": "application/json" },
      body: "{}",
    });
    if (status !== 200) {
      fail(`rpc ${rpc}`, `expected 200, got HTTP ${status}: ${body.slice(0, 120)}`);
      continue;
    }
    pass(`rpc ${rpc}`);
    if (rpc === "is_platform_staff") platformAccount = body.trim() === "true";
  }

  // Platform-only directory: only meaningful for a platform account.
  if (platformAccount) {
    const directory = await call(url, key, "/rest/v1/rpc/platform_company_directory", {
      method: "POST",
      headers: { ...auth, "Content-Type": "application/json" },
      body: "{}",
    });
    if (directory.status === 200) pass("rpc platform_company_directory");
    else fail("rpc platform_company_directory", `expected 200, got HTTP ${directory.status}`);
  } else {
    pass("rpc platform_company_directory (not a platform account, skipped)");
  }

  // A real update path, to prove the updated_at trigger still fires after its
  // EXECUTE was revoked from PUBLIC. Same value in, same value out: no change.
  const profile = await call(url, key, "/rest/v1/profiles?select=id,display_name&limit=1", {
    headers: auth,
  });
  if (profile.status === 200) {
    const [row] = JSON.parse(profile.body) ?? [];
    if (row?.id) {
      const write = await call(url, key, `/rest/v1/profiles?id=eq.${row.id}`, {
        method: "PATCH",
        headers: { ...auth, "Content-Type": "application/json", Prefer: "return=minimal" },
        body: JSON.stringify({ display_name: row.display_name ?? "" }),
      });
      if (write.status === 200 || write.status === 204) pass("update profiles (trigger path)");
      else
        fail(
          "update profiles (trigger path)",
          `expected 204, got HTTP ${write.status}: ${write.body.slice(0, 120)}`,
        );
    }
  } else {
    fail("read profiles", `expected 200, got HTTP ${profile.status}`);
  }

  // companies is read-only for clients. Send the current slug back so a success
  // would be a no-op; the expected answer is 42501 permission denied.
  const company = await call(url, key, "/rest/v1/companies?select=id,slug&limit=1", {
    headers: auth,
  });
  if (company.status === 200) {
    const [row] = JSON.parse(company.body) ?? [];
    if (row?.id) {
      const write = await call(url, key, `/rest/v1/companies?id=eq.${row.id}`, {
        method: "PATCH",
        headers: { ...auth, "Content-Type": "application/json", Prefer: "return=minimal" },
        body: JSON.stringify({ slug: row.slug }),
      });
      const refused = REFUSALS.has(write.status) || /42501/.test(write.body);
      if (refused) pass(`write companies refused (${write.status})`);
      else
        fail(
          `write companies`,
          `expected 42501 permission denied, got HTTP ${write.status}: ${write.body.slice(0, 120)}`,
        );
    }
  } else {
    fail("read companies", `expected 200, got HTTP ${company.status}`);
  }
}

function printGroup(title, rows, marker) {
  if (rows.length === 0) return;
  console.log(`\n${title}`);
  for (const row of rows) {
    if (typeof row === "string") console.log(`  ${marker} ${row}`);
    else console.log(`  ${marker} ${row.subject}: ${row.detail}`);
  }
}

async function main() {
  const env = loadEnv();
  const url = (env.VITE_SUPABASE_URL || env.SUPABASE_URL || "").replace(/\/+$/, "");
  const key = env.VITE_SUPABASE_PUBLISHABLE_KEY || env.SUPABASE_PUBLISHABLE_KEY || "";

  if (!url || !key) {
    console.error(
      "Missing VITE_SUPABASE_URL or VITE_SUPABASE_PUBLISHABLE_KEY. Set them in the shell or in .env.",
    );
    process.exit(2);
  }
  if (
    /service_role|sb_secret_/.test(key) ||
    (env.SUPABASE_SERVICE_ROLE_KEY && key === env.SUPABASE_SERVICE_ROLE_KEY)
  ) {
    console.error("This check must run with the publishable key, never a service-role key.");
    process.exit(2);
  }

  const { tables, views, functions, grants, buckets } = parseMigrations();
  console.log(`Anonymous exposure check against ${url}`);
  console.log(
    `${tables.length} tables, ${views.length} views, ${functions.size} functions, ${buckets.size} buckets`,
  );

  await checkTables(url, key, tables);
  await checkTables(url, key, views);
  await checkFunctions(url, key, functions, grants);
  await checkStorage(url, key, buckets);
  if (SIGNED_IN) {
    try {
      await checkSignedIn(url, key, env);
    } catch (error) {
      fail("signed-in mode", error instanceof Error ? error.message : String(error));
    }
  } else {
    pass("signed-in mode (not requested)");
  }

  if (VERBOSE) printGroup("Passed", passes, "ok");

  printGroup("Needs review", warnings, "!");
  printGroup("Exposed", failures, "x");

  const summary = `${passes.length} passed, ${warnings.length} to review, ${failures.length} exposed`;
  console.log(`\n${failures.length === 0 ? "PASS" : "FAIL"}: ${summary}`);

  process.exit(failures.length === 0 ? 0 : 1);
}

await main();
