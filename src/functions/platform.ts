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
import type { Json } from "@/services/backend-schema";
import { requireCaller } from "./staffAdmin";

const PLATFORM_ROLES = new Set(["platform_owner", "platform_admin"]);
const SLUG_PATTERN = /^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$/;
const EMAIL_PATTERN = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

export interface CreatedCompany {
  companyId: string;
  adminEmail: string;
  /** One-time Supabase recovery link. No SMTP is configured, so support shares it. */
  setupLink: string;
}

export interface CompanySetupLink {
  companyId: string;
  adminEmail: string;
  setupLink: string;
}

export interface CompanyActiveResult {
  companyId: string;
  active: boolean;
}

export interface CompanyExport {
  fileName: string;
  json: string;
}

export interface PurgedCompany {
  companyId: string;
  slug: string;
  name: string;
  deletedRows: number;
  removedSignIns: number;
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

/**
 * Creates a one-time Supabase recovery link without sending email. The link is
 * generated with the service role and expires; the platform owner passes it to
 * the customer out of band, and the customer chooses their own password.
 */
async function generateSetupLink(
  supabaseAdmin: Awaited<ReturnType<typeof requirePlatformManager>>["supabaseAdmin"],
  email: string,
): Promise<string> {
  const { data, error } = await supabaseAdmin.auth.admin.generateLink({
    type: "recovery",
    email,
  });
  const actionLink = data.properties?.action_link;
  if (error || !actionLink) {
    throw new Error(
      `Could not create a setup link for ${email}${error ? `: ${error.message}` : "."} Generate a new one from the company row after checking the address.`,
    );
  }
  return actionLink;
}

/**
 * Every platform action that changes a tenant is recorded. The table refuses
 * UPDATE and DELETE, so this is a trail rather than a cache that can be edited.
 */
async function writePlatformAudit(
  supabaseAdmin: Awaited<ReturnType<typeof requirePlatformManager>>["supabaseAdmin"],
  actorId: string,
  action: string,
  companyId: string | null,
  detail: Record<string, Json> = {},
): Promise<void> {
  const { data: actor } = await supabaseAdmin
    .from("profiles")
    .select("email")
    .eq("id", actorId)
    .maybeSingle();

  const { error } = await supabaseAdmin.from("platform_audit_log").insert({
    actor_id: actorId,
    actor_email: (actor as { email?: string } | null)?.email ?? null,
    action,
    company_id: companyId,
    detail,
  });
  if (error) {
    throw new Error(
      `The change was saved, but the platform audit record could not be written: ${error.message}`,
    );
  }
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

    return { name, slug, adminName, adminEmail, accessToken };
  })
  .handler(async ({ data }): Promise<CreatedCompany> => {
    const { caller, supabaseAdmin } = await requirePlatformManager(data.accessToken);

    // No password crosses this boundary: the administrator receives a recovery
    // link and sets their own. A sign-in with no password cannot be used yet.
    const created = await supabaseAdmin.auth.admin.createUser({
      email: data.adminEmail,
      email_confirm: true,
      user_metadata: { display_name: data.adminName },
    });
    if (created.error || !created.data.user) {
      throw new Error(
        friendlyError(created.error?.message ?? "Could not create the administrator sign-in."),
      );
    }

    const userId = created.data.user.id;

    let setupLink: string;
    try {
      setupLink = await generateSetupLink(supabaseAdmin, data.adminEmail);
    } catch (error) {
      await supabaseAdmin.auth.admin.deleteUser(userId);
      throw error;
    }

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

    await writePlatformAudit(supabaseAdmin, caller.userId, "company.create", String(companyId), {
      name: data.name,
      slug: data.slug,
      admin_email: data.adminEmail,
    });

    return { companyId: String(companyId), adminEmail: data.adminEmail, setupLink };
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
    const { caller, supabaseAdmin } = await requirePlatformManager(data.accessToken);

    const { data: updated, error } = await supabaseAdmin
      .from("companies")
      .update({ active: data.active })
      .eq("id", data.companyId)
      .select("id")
      .maybeSingle();

    if (error) throw new Error(error.message);
    if (!updated) throw new Error("That company no longer exists.");

    await writePlatformAudit(
      supabaseAdmin,
      caller.userId,
      data.active ? "company.activate" : "company.deactivate",
      data.companyId,
    );

    return { companyId: data.companyId, active: data.active };
  });

/**
 * Issues a fresh setup link for a company's administrator. The email comes from
 * the database, never from the browser, so a platform user cannot aim the link
 * at an arbitrary address.
 */
export const createCompanySetupLinkFn = createServerFn({ method: "POST" })
  .validator((input: unknown) => {
    const data = (input ?? {}) as Record<string, unknown>;
    const companyId = readText(data["companyId"], 36);
    const accessToken = readText(data["accessToken"], 4096);

    if (accessToken.length < 20) {
      throw new Error("Unauthorized: your session expired. Sign in again.");
    }
    if (!UUID_PATTERN.test(companyId)) throw new Error("Unknown company.");

    return { companyId, accessToken };
  })
  .handler(async ({ data }): Promise<CompanySetupLink> => {
    const { caller, supabaseAdmin } = await requirePlatformManager(data.accessToken);

    const { data: directory, error } = await supabaseAdmin.rpc("platform_company_directory");
    if (error) throw new Error(error.message);

    const company = (
      directory as { id: string; name: string; admin_email: string | null }[] | null
    )?.find((row) => row.id === data.companyId);
    if (!company) throw new Error("That company no longer exists.");
    if (!company.admin_email) {
      throw new Error(
        "This company has no active administrator. Create one in the company's staff screen before issuing a link.",
      );
    }

    const setupLink = await generateSetupLink(supabaseAdmin, company.admin_email);

    await writePlatformAudit(supabaseAdmin, caller.userId, "company.setup_link", data.companyId, {
      admin_email: company.admin_email,
    });

    return { companyId: data.companyId, adminEmail: company.admin_email, setupLink };
  });

/** Returns the customer's complete copy as a JSON download. */
export const exportCompanyFn = createServerFn({ method: "POST" })
  .validator((input: unknown) => {
    const data = (input ?? {}) as Record<string, unknown>;
    const companyId = readText(data["companyId"], 36);
    const accessToken = readText(data["accessToken"], 4096);

    if (accessToken.length < 20) {
      throw new Error("Unauthorized: your session expired. Sign in again.");
    }
    if (!UUID_PATTERN.test(companyId)) throw new Error("Unknown company.");

    return { companyId, accessToken };
  })
  .handler(async ({ data }): Promise<CompanyExport> => {
    const { caller, supabaseAdmin } = await requirePlatformManager(data.accessToken);

    const { data: exported, error } = await supabaseAdmin.rpc("platform_export_company", {
      _company_id: data.companyId,
    });
    if (error) throw new Error(error.message);

    const bundle = exported as { company?: { name?: string; slug?: string } } | null;
    if (!bundle?.company?.slug) throw new Error("That company no longer exists.");

    await writePlatformAudit(supabaseAdmin, caller.userId, "company.export", data.companyId, {
      slug: bundle.company.slug,
    });

    const day = new Date().toISOString().slice(0, 10);
    return {
      fileName: `${bundle.company.slug}-export-${day}.json`,
      json: JSON.stringify(bundle, null, 2),
    };
  });

/**
 * Deletes a company and its rows after the operator types its short name back.
 * The database function does the deletion in one transaction; this handler only
 * proves platform access and records that it happened.
 */
export const purgeCompanyFn = createServerFn({ method: "POST" })
  .validator((input: unknown) => {
    const data = (input ?? {}) as Record<string, unknown>;
    const companyId = readText(data["companyId"], 36);
    const confirmation = readText(data["confirmation"], 80);
    const accessToken = readText(data["accessToken"], 4096);

    if (accessToken.length < 20) {
      throw new Error("Unauthorized: your session expired. Sign in again.");
    }
    if (!UUID_PATTERN.test(companyId)) throw new Error("Unknown company.");
    if (!confirmation) throw new Error("Type the company short name to confirm deletion.");

    return { companyId, confirmation, accessToken };
  })
  .handler(async ({ data }): Promise<PurgedCompany> => {
    const { caller, supabaseAdmin } = await requirePlatformManager(data.accessToken);

    const { data: purged, error } = await supabaseAdmin.rpc("platform_purge_company", {
      _company_id: data.companyId,
      _confirmation: data.confirmation,
    });
    if (error) throw new Error(error.message);

    const result = purged as {
      slug: string;
      name: string;
      deleted_rows: number;
      removed_sign_ins: number;
    };

    await writePlatformAudit(supabaseAdmin, caller.userId, "company.purge", null, {
      company_id: data.companyId,
      name: result.name,
      slug: result.slug,
      deleted_rows: result.deleted_rows,
      removed_sign_ins: result.removed_sign_ins,
    });

    return {
      companyId: data.companyId,
      slug: result.slug,
      name: result.name,
      deletedRows: result.deleted_rows,
      removedSignIns: result.removed_sign_ins,
    };
  });
