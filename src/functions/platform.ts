/**
 * Platform-level company administration.
 *
 * Platform staff run FinDesk itself; a company administrator runs one company.
 * The platform check happens here, on the server, before the service-role
 * client is loaded — a company admin cannot reach this by calling it by hand.
 *
 * Creating a company needs two backends at once: Supabase Auth (the first
 * administrator's sign-in) and PostgreSQL (the company, its seeded books and
 * that administrator's access). The sign-in is created first, then
 * `provision_company()` does the rest in one transaction, so a failure can
 * never leave a company whose books are half-built.
 */
import { createServerFn } from "@tanstack/react-start";
import { requireCaller } from "./staffAdmin";

const PLATFORM_ROLES = new Set(["platform_owner", "platform_admin"]);
const MIN_PASSWORD = 8;
const SLUG_PATTERN = /^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$/;
const EMAIL_PATTERN = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

export interface CreatedCompany {
  companyId: string;
  adminEmail: string;
}

export interface CompanyActiveResult {
  companyId: string;
  active: boolean;
}

function readText(value: unknown, max: number): string {
  return String(value ?? "")
    .trim()
    .slice(0, max);
}

/** Loads the caller and proves, on the server, that they manage the platform. */
async function requirePlatformManager(accessToken: string) {
  const caller = await requireCaller(accessToken);
  const { supabaseAdmin } = await import("@/services/backend-client.server");

  const { data: membership, error } = await supabaseAdmin
    .from("platform_staff")
    .select("role")
    .eq("user_id", caller.userId)
    .maybeSingle();
  if (error) throw new Error("Could not verify platform access.");

  const platformRole = (membership as { role?: string } | null)?.role;
  if (!platformRole || !PLATFORM_ROLES.has(platformRole)) {
    throw new Error("Only platform staff can manage companies.");
  }

  return { caller, supabaseAdmin };
}

function friendlyError(message: string): string {
  const text = message.toLowerCase();
  if (text.includes("already taken")) return "That short name is already used by another company.";
  if (text.includes("already been registered") || text.includes("already exists")) {
    return "Someone already signs in with that email address.";
  }
  return message;
}

export const createCompanyFn = createServerFn({ method: "POST" })
  .validator((input: unknown) => {
    const data = (input ?? {}) as Record<string, unknown>;
    const name = readText(data["name"], 120);
    const slug = readText(data["slug"], 40).toLowerCase();
    const adminName = readText(data["adminName"], 120);
    const adminEmail = readText(data["adminEmail"], 200).toLowerCase();
    const password = typeof data["password"] === "string" ? data["password"] : "";
    const accessToken = readText(data["accessToken"], 4096);

    if (accessToken.length < 20) {
      throw new Error("Unauthorized: your session expired. Sign in again.");
    }
    if (name.length < 2) throw new Error("Enter the company name.");
    if (!SLUG_PATTERN.test(slug)) {
      throw new Error("The short name must be 3 to 40 lowercase letters, digits or dashes.");
    }
    if (adminName.length < 2) throw new Error("Enter the administrator's full name.");
    if (!EMAIL_PATTERN.test(adminEmail)) {
      throw new Error("Enter a valid email address for the administrator.");
    }
    if (password.length < MIN_PASSWORD) {
      throw new Error(`Use a password with at least ${MIN_PASSWORD} characters.`);
    }

    return { name, slug, adminName, adminEmail, password, accessToken };
  })
  .handler(async ({ data }): Promise<CreatedCompany> => {
    const { supabaseAdmin } = await requirePlatformManager(data.accessToken);

    const created = await supabaseAdmin.auth.admin.createUser({
      email: data.adminEmail,
      password: data.password,
      email_confirm: true,
      user_metadata: { display_name: data.adminName },
    });
    if (created.error || !created.data.user) {
      throw new Error(
        friendlyError(created.error?.message ?? "Could not create the administrator sign-in."),
      );
    }

    const userId = created.data.user.id;
    const { data: companyId, error } = await supabaseAdmin.rpc("provision_company", {
      _name: data.name,
      _slug: data.slug,
      _admin_user_id: userId,
      _admin_display_name: data.adminName,
    });

    if (error) {
      // A sign-in with no company belongs to no tenant and would be invisible in
      // every staff list, so remove it and report why the company was refused.
      const { error: cleanupError } = await supabaseAdmin.auth.admin.deleteUser(userId);
      if (cleanupError) {
        throw new Error(
          `${friendlyError(error.message)} The unused sign-in ${data.adminEmail} could not be removed; delete it manually.`,
        );
      }
      throw new Error(friendlyError(error.message));
    }

    return { companyId: String(companyId), adminEmail: data.adminEmail };
  });

const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/**
 * Activates or deactivates one company. The server proves platform membership
 * before the service-role update; deactivation then takes effect for that
 * company's people on their next query, through current_company_id().
 */
export const setCompanyActiveFn = createServerFn({ method: "POST" })
  .validator((input: unknown) => {
    const data = (input ?? {}) as Record<string, unknown>;
    const companyId = readText(data["companyId"], 36);
    const active = data["active"];
    const accessToken = readText(data["accessToken"], 4096);

    if (accessToken.length < 20) {
      throw new Error("Unauthorized: your session expired. Sign in again.");
    }
    if (!UUID_PATTERN.test(companyId)) throw new Error("Unknown company.");
    if (typeof active !== "boolean") throw new Error("Choose whether the company is active.");

    return { companyId, active, accessToken };
  })
  .handler(async ({ data }): Promise<CompanyActiveResult> => {
    const { supabaseAdmin } = await requirePlatformManager(data.accessToken);

    const { data: updated, error } = await supabaseAdmin
      .from("companies")
      .update({ active: data.active })
      .eq("id", data.companyId)
      .select("id")
      .maybeSingle();

    if (error) throw new Error(error.message);
    if (!updated) throw new Error("That company no longer exists.");

    return { companyId: data.companyId, active: data.active };
  });
