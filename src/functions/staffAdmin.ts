/**
 * Shared server-side checks for staff administration.
 *
 * These run only inside server functions. The caller's access token travels in
 * the payload because the browser keeps its Supabase session in local storage
 * and framework server-function calls carry no Authorization header; the token
 * is verified with Supabase, and the roles are then read with the service role,
 * so a normal employee cannot call an admin action by hand.
 */
export interface Caller {
  userId: string;
}

/** Verifies the token with Supabase; throws when it is missing or invalid. */
export async function requireCaller(accessToken: string): Promise<Caller> {
  if (!accessToken) throw new Error("Unauthorized: sign in again.");

  const { supabaseAdmin } = await import("@/services/backend-client.server");
  const { data, error } = await supabaseAdmin.auth.getUser(accessToken);

  if (error || !data.user) {
    throw new Error("Unauthorized: your session expired. Sign in again.");
  }
  return { userId: data.user.id };
}

/** The calling administrator's company. */
export async function callerCompanyId(caller: Caller): Promise<string> {
  const { supabaseAdmin } = await import("@/services/backend-client.server");
  const { data, error } = await supabaseAdmin
    .from("profiles")
    .select("company_id")
    .eq("id", caller.userId)
    .maybeSingle();

  if (error) throw new Error(error.message);

  const companyId = (data as { company_id: string | null } | null)?.company_id;
  if (!companyId) throw new Error("Your account is not attached to a company.");
  return companyId;
}

/**
 * Refuses to touch an employee outside the caller's company. Without this a
 * company administrator could pass another company's user id and reset its
 * password or delete the account.
 */
export async function assertSameCompany(caller: Caller, userId: string): Promise<string> {
  const companyId = await callerCompanyId(caller);
  const { supabaseAdmin } = await import("@/services/backend-client.server");
  const { data, error } = await supabaseAdmin
    .from("profiles")
    .select("company_id")
    .eq("id", userId)
    .maybeSingle();

  if (error) throw new Error(error.message);

  const target = (data as { company_id: string | null } | null)?.company_id;
  if (target !== companyId) throw new Error("That employee belongs to another company.");
  return companyId;
}

/**
 * A company owner may appoint managers and tellers, but not create another
 * company-level super admin: that role can delete company history. Only an
 * existing super admin can hand it on. Platform roles are not in the company
 * role vocabulary at all, so `readRoles` already refuses them.
 */
export async function assertCanGrantRoles(caller: Caller, roles: readonly string[]): Promise<void> {
  if (!roles.includes("super_admin")) return;

  const { supabaseAdmin } = await import("@/services/backend-client.server");
  const { data, error } = await supabaseAdmin
    .from("user_roles")
    .select("role")
    .eq("user_id", caller.userId);

  if (error) throw new Error(error.message);

  const callerRoles = ((data ?? []) as { role: string }[]).map((row) => row.role);
  if (!callerRoles.includes("super_admin")) {
    throw new Error("Only a super admin can grant the super admin role.");
  }
}

export async function assertStaffAdmin(caller: Caller): Promise<void> {
  const { supabaseAdmin } = await import("@/services/backend-client.server");
  const { data, error } = await supabaseAdmin
    .from("user_roles")
    .select("role")
    .eq("user_id", caller.userId);

  if (error) throw new Error(error.message);

  const roles = ((data ?? []) as { role: string }[]).map((row) => row.role);
  if (!roles.includes("super_admin") && !roles.includes("company_owner")) {
    throw new Error("Only a super admin or the company owner can manage employee accounts.");
  }
}
