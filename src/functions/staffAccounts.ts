/**
 * Employee account administration.
 *
 * Runs on the server because creating, renaming or deleting a sign-in requires
 * the Supabase service role, which must never reach the browser. Every handler
 * first proves the caller is a staff admin, and only then uses the service
 * client — so a normal employee cannot call these by hand.
 *
 * The caller's access token travels in the payload rather than an Authorization
 * header: the browser keeps its Supabase session in local storage and framework
 * server-function calls do not carry that header, which made every call fail as
 * "Unauthorized". The token is verified with Supabase before anything happens,
 * so this is no weaker than the header check it replaces.
 */
import { createServerFn } from "@tanstack/react-start";
import { ROLES, type Role } from "@/domain/roles";
import {
  assertCanGrantRoles,
  assertSameCompany,
  assertStaffAdmin,
  callerCompanyId,
  requireCaller,
} from "./staffAdmin";

const ROLE_SET = new Set<string>(ROLES);
const MIN_PASSWORD = 8;

function readText(value: unknown, max: number): string {
  return String(value ?? "")
    .trim()
    .slice(0, max);
}

function readToken(value: unknown): string {
  return typeof value === "string" ? value.trim() : "";
}

function readRoles(value: unknown): Role[] {
  if (!Array.isArray(value)) return [];
  const roles = [...new Set(value.filter((role): role is string => typeof role === "string"))];
  if (roles.length === 0 || roles.some((role) => !ROLE_SET.has(role))) {
    throw new Error("Select at least one valid role.");
  }
  return roles as Role[];
}

function readPassword(value: unknown, required: boolean): string | null {
  const password = typeof value === "string" ? value : "";
  if (!password) {
    if (required) throw new Error(`Set a password of at least ${MIN_PASSWORD} characters.`);
    return null;
  }
  if (password.length < MIN_PASSWORD) {
    throw new Error(`Password must be at least ${MIN_PASSWORD} characters.`);
  }
  return password;
}

function readEmail(value: unknown): string {
  const email = readText(value, 160).toLowerCase();
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
    throw new Error("Enter a valid email address.");
  }
  return email;
}

/** Postgres refuses to delete a user who is referenced by ledger history. */
function friendlyAuthError(message: string): string {
  const text = message.toLowerCase();
  if (text.includes("already been registered") || text.includes("already exists")) {
    return "An employee with that email already exists.";
  }
  if (text.includes("foreign key") || text.includes("violates")) {
    return "This employee is referenced by ledger history. Deactivate the account instead of deleting it.";
  }
  return message;
}

/** One branch per company: everyone is scoped to it automatically. */
async function assignSingleBranch(userId: string, companyId: string): Promise<void> {
  const { supabaseAdmin } = await import("@/services/backend-client.server");

  const { data: branch } = await supabaseAdmin
    .from("branches")
    .select("id")
    .eq("company_id", companyId)
    .eq("active", true)
    .order("code")
    .limit(1)
    .maybeSingle();

  await supabaseAdmin
    .from("branch_assignments")
    .delete()
    .eq("user_id", userId)
    .eq("company_id", companyId);
  if (branch) {
    await supabaseAdmin
      .from("branch_assignments")
      .insert({ company_id: companyId, user_id: userId, branch_id: branch.id });
  }
}

async function staffAdminCount(companyId: string): Promise<number> {
  const { supabaseAdmin } = await import("@/services/backend-client.server");
  const { count, error } = await supabaseAdmin
    .from("user_roles")
    .select("user_id", { count: "exact", head: true })
    .eq("company_id", companyId)
    .in("role", ["super_admin", "company_owner"]);
  if (error) throw new Error(error.message);
  return count ?? 0;
}

export const createStaffAccountFn = createServerFn({ method: "POST" })
  .validator((input: unknown) => {
    const record = (input ?? {}) as Record<string, unknown>;
    return {
      accessToken: readToken(record["accessToken"]),
      displayName: readText(record["displayName"], 80),
      email: readEmail(record["email"]),
      password: readPassword(record["password"], true) as string,
      roles: readRoles(record["roles"]),
    };
  })
  .handler(async ({ data }): Promise<{ userId: string }> => {
    const caller = await requireCaller(data.accessToken);
    await assertStaffAdmin(caller);
    await assertCanGrantRoles(caller, data.roles);
    const companyId = await callerCompanyId(caller);
    const { supabaseAdmin } = await import("@/services/backend-client.server");

    if (data.displayName.length < 2) throw new Error("Enter the employee's full name.");

    // The company travels in the metadata so the profile trigger lands the new
    // employee in the administrator's company, not a default one.
    const created = await supabaseAdmin.auth.admin.createUser({
      email: data.email,
      password: data.password,
      email_confirm: true,
      user_metadata: { display_name: data.displayName, company_id: companyId },
    });
    if (created.error || !created.data.user) {
      throw new Error(friendlyAuthError(created.error?.message ?? "Could not create the account."));
    }

    const userId = created.data.user.id;

    await supabaseAdmin.from("profiles").upsert(
      {
        id: userId,
        display_name: data.displayName,
        email: data.email,
        active: true,
        company_id: companyId,
      },
      { onConflict: "id" },
    );

    await supabaseAdmin.from("user_roles").delete().eq("user_id", userId);
    await supabaseAdmin
      .from("user_roles")
      .insert(data.roles.map((role) => ({ company_id: companyId, user_id: userId, role })));

    await assignSingleBranch(userId, companyId);

    return { userId };
  });

export const updateStaffAccountFn = createServerFn({ method: "POST" })
  .validator((input: unknown) => {
    const record = (input ?? {}) as Record<string, unknown>;
    return {
      accessToken: readToken(record["accessToken"]),
      userId: String(record["userId"] ?? ""),
      displayName: readText(record["displayName"], 80),
      active: Boolean(record["active"]),
      roles: readRoles(record["roles"]),
      password: readPassword(record["password"], false),
    };
  })
  .handler(async ({ data }): Promise<void> => {
    const caller = await requireCaller(data.accessToken);
    await assertStaffAdmin(caller);
    await assertCanGrantRoles(caller, data.roles);
    if (!data.userId) throw new Error("Choose an employee.");
    if (data.displayName.length < 2) throw new Error("Enter the employee's full name.");

    const isSelf = data.userId === caller.userId;
    const companyId = await assertSameCompany(caller, data.userId);
    const { supabaseAdmin } = await import("@/services/backend-client.server");

    const { data: currentRoles, error: roleError } = await supabaseAdmin
      .from("user_roles")
      .select("role")
      .eq("user_id", data.userId)
      .eq("company_id", companyId);
    if (roleError) throw new Error(roleError.message);

    const wasAdmin = (currentRoles ?? []).some(
      (row) => row.role === "super_admin" || row.role === "company_owner",
    );
    const staysAdmin = data.roles.some(
      (role) => role === "super_admin" || role === "company_owner",
    );

    if (isSelf && (!data.active || !staysAdmin)) {
      throw new Error("You cannot deactivate yourself or remove your own administrator role.");
    }
    if (wasAdmin && !staysAdmin && (await staffAdminCount(companyId)) <= 1) {
      throw new Error("The company needs at least one administrator. Appoint another first.");
    }

    if (data.password) {
      const updated = await supabaseAdmin.auth.admin.updateUserById(data.userId, {
        password: data.password,
      });
      if (updated.error) throw new Error(friendlyAuthError(updated.error.message));
    }

    const { error: profileError } = await supabaseAdmin
      .from("profiles")
      .update({ display_name: data.displayName, active: data.active })
      .eq("id", data.userId);
    if (profileError) throw new Error(profileError.message);

    await supabaseAdmin.from("user_roles").delete().eq("user_id", data.userId);
    await supabaseAdmin
      .from("user_roles")
      .insert(data.roles.map((role) => ({ company_id: companyId, user_id: data.userId, role })));

    await assignSingleBranch(data.userId, companyId);
  });

export const deleteStaffAccountFn = createServerFn({ method: "POST" })
  .validator((input: unknown) => {
    const record = (input ?? {}) as Record<string, unknown>;
    return {
      accessToken: readToken(record["accessToken"]),
      userId: String(record["userId"] ?? ""),
    };
  })
  .handler(async ({ data }): Promise<void> => {
    const caller = await requireCaller(data.accessToken);
    await assertStaffAdmin(caller);
    if (!data.userId) throw new Error("Choose an employee.");
    if (data.userId === caller.userId) throw new Error("You cannot delete your own account.");

    const companyId = await assertSameCompany(caller, data.userId);
    const { supabaseAdmin } = await import("@/services/backend-client.server");

    const { data: currentRoles, error: roleError } = await supabaseAdmin
      .from("user_roles")
      .select("role")
      .eq("user_id", data.userId)
      .eq("company_id", companyId);
    if (roleError) throw new Error(roleError.message);

    const wasAdmin = (currentRoles ?? []).some(
      (row) => row.role === "super_admin" || row.role === "company_owner",
    );
    if (wasAdmin && (await staffAdminCount(companyId)) <= 1) {
      throw new Error("The company needs at least one administrator. Appoint another first.");
    }

    // Remove the access rows first: a sign-in with no profile is worse than none.
    await supabaseAdmin
      .from("branch_assignments")
      .delete()
      .eq("user_id", data.userId)
      .eq("company_id", companyId);
    await supabaseAdmin
      .from("user_roles")
      .delete()
      .eq("user_id", data.userId)
      .eq("company_id", companyId);
    await supabaseAdmin.from("profiles").delete().eq("id", data.userId);

    const removed = await supabaseAdmin.auth.admin.deleteUser(data.userId);
    if (removed.error) throw new Error(friendlyAuthError(removed.error.message));
  });
