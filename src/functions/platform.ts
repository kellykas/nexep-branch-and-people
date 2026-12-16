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
import {
  SUBSCRIPTION_PLANS,
  SUBSCRIPTION_STATUSES,
  type SubscriptionPlan,
  type SubscriptionStatus,
} from "@/domain/subscriptions";
import { recoverySetupUrl } from "@/domain/auth";
import { requireCaller } from "./staffAdmin";

const PLATFORM_ROLES = new Set(["platform_owner", "platform_admin"]);
const SLUG_PATTERN = /^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$/;
const EMAIL_PATTERN = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export interface CreatedCompany {
  companyId: string;
  adminEmail: string;
  /** One-time setup link on this app's own origin. No SMTP is configured, so support shares it. */
  setupLink: string;
}

export interface CompanySetupLink {
  companyId: string;
  adminEmail: string;
  setupLink: string;
}

export interface CompanyPasswordResult {
  companyId: string;
  adminEmail: string;
}

export interface CompanyActiveResult {
  companyId: string;
  active: boolean;
}

export interface ReviewedApplication {
  applicationId: string;
  status: "rejected";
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

/**
 * The browser's origin, sent when a setup link is minted, so the link points at
 * the set-password page on the same site the platform manager is using.
 */
function readOrigin(value: unknown): string {
  const origin = readText(value, 200).replace(/\/+$/, "");
  if (!/^https?:\/\/[^\s/]+$/.test(origin)) {
    throw new Error(
      "Could not work out where the setup link should return to. Reload the page and try again.",
    );
  }
  return origin;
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

type AdminClient = Awaited<ReturnType<typeof requirePlatformManager>>["supabaseAdmin"];

/**
 * A Supabase client that carries the platform manager's own sign-in token.
 * Database functions such as platform_company_directory() check auth.uid() and
 * private.is_platform_staff(), and the service-role key alone has no user id,
 * so those calls must run as the signed-in caller, not as the service role.
 */
async function platformRpcClient(accessToken: string) {
  const { createClient } = await import("@supabase/supabase-js");
  const url = process.env["SUPABASE_URL"] || import.meta.env["VITE_SUPABASE_URL"];
  const key =
    process.env["SUPABASE_PUBLISHABLE_KEY"] ||
    import.meta.env["VITE_SUPABASE_PUBLISHABLE_KEY"] ||
    process.env["SUPABASE_ANON_KEY"];
  if (!url || !key) {
    throw new Error("The platform back end is not configured. Contact support.");
  }
  return createClient(url, key, {
    accessToken: async () => accessToken,
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
  });
}

/** Narrow shape of the query builder this file uses on company_applications. */
interface ApplicationsQuery {
  select: (columns: string) => ApplicationsQuery;
  update: (values: Record<string, unknown>) => ApplicationsQuery;
  eq: (column: string, value: string) => ApplicationsQuery;
  maybeSingle: () => Promise<{
    data: Record<string, unknown> | null;
    error: { message: string } | null;
  }>;
}

/**
 * company_applications is newer than the generated Database types. The cast is
 * kept in this one helper so it never spreads and generated code is not edited.
 */
function applicationsTable(supabaseAdmin: AdminClient): ApplicationsQuery {
  return supabaseAdmin.from("company_applications" as never) as unknown as ApplicationsQuery;
}

/** Narrow shape of the query builder used on company_subscriptions. */
interface SubscriptionsQuery {
  select: (columns: string) => SubscriptionsQuery;
  eq: (column: string, value: string) => SubscriptionsQuery;
  maybeSingle: () => Promise<{
    data: Record<string, unknown> | null;
    error: { message: string } | null;
  }>;
  single: () => Promise<{
    data: Record<string, unknown> | null;
    error: { message: string } | null;
  }>;
  upsert: (values: Record<string, unknown>, options: { onConflict: string }) => SubscriptionsQuery;
  delete: () => SubscriptionsQuery;
  then: PromiseLike<{ error: { message: string } | null }>["then"];
}

/**
 * company_subscriptions is newer than the generated Database types. The cast is
 * kept in this one helper, as applicationsTable does, so generated code is not edited.
 */
function subscriptionsTable(supabaseAdmin: AdminClient): SubscriptionsQuery {
  return supabaseAdmin.from("company_subscriptions" as never) as unknown as SubscriptionsQuery;
}

/**
 * Creates a one-time Supabase recovery link without sending email. The link is
 * generated with the service role and expires; the platform owner passes it to
 * the customer out of band, and the customer chooses their own password.
 */
async function generateSetupLink(
  supabaseAdmin: Awaited<ReturnType<typeof requirePlatformManager>>["supabaseAdmin"],
  email: string,
  origin: string,
): Promise<string> {
  const { data, error } = await supabaseAdmin.auth.admin.generateLink({
    type: "recovery",
    email,
  });
  const hashedToken = data?.properties?.hashed_token;
  if (error || !hashedToken) {
    throw new Error(
      `Could not create a setup link for ${email}${error ? `: ${error.message}` : "."} Generate a new one from the company row after checking the address.`,
    );
  }
  // Point the link straight at this app's set-password page. Supabase's own
  // action_link goes through /auth/v1/verify and a redirect that Supabase drops
  // for any URL missing from its redirect list, leaving the new administrator
  // signed in with no password — Login then says "incorrect".
  return recoverySetupUrl(origin, hashedToken);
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
  if (text.includes("should be different") || text.includes("same password")) {
    return "Choose a password the administrator has not used before.";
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
    const applicationId = readText(data["applicationId"], 36);
    const accessToken = readText(data["accessToken"], 4096);

    if (accessToken.length < 20) {
      throw new Error("Unauthorized: your session expired. Sign in again.");
    }
    const origin = readOrigin(data["appOrigin"]);
    if (name.length < 2) throw new Error("Enter the company name.");
    if (!SLUG_PATTERN.test(slug)) {
      throw new Error("The short name must be 3 to 40 lowercase letters, digits or dashes.");
    }
    if (adminName.length < 2) throw new Error("Enter the administrator's full name.");
    if (!EMAIL_PATTERN.test(adminEmail)) {
      throw new Error("Enter a valid email address for the administrator.");
    }
    if (applicationId !== "" && !UUID_PATTERN.test(applicationId)) {
      throw new Error("That subscription request could not be identified.");
    }

    return { name, slug, adminName, adminEmail, applicationId, accessToken, origin };
  })
  .handler(async ({ data }): Promise<CreatedCompany> => {
    const { caller, supabaseAdmin } = await requirePlatformManager(data.accessToken);

    // When the form was opened from a subscription request, refuse to create a
    // second company if someone already reviewed it. Checked before the sign-in
    // exists, so a repeated click leaves nothing behind to clean up.
    if (data.applicationId) {
      const { data: application, error: applicationError } = await applicationsTable(supabaseAdmin)
        .select("id, status")
        .eq("id", data.applicationId)
        .maybeSingle();
      if (applicationError) throw new Error("Could not read that subscription request.");
      if (!application) throw new Error("That subscription request no longer exists.");
      if (application["status"] !== "pending") {
        throw new Error("That subscription request has already been reviewed.");
      }
    }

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
      setupLink = await generateSetupLink(supabaseAdmin, data.adminEmail, data.origin);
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

    // A new company gets its subscription row straight away, on the table's own
    // defaults (standard, active), so the Subscriptions tab and the company's own
    // plan view are never empty. The platform owner can change it afterwards.
    const { error: subscriptionError } = await subscriptionsTable(supabaseAdmin).upsert(
      { company_id: String(companyId) },
      { onConflict: "company_id" },
    );
    if (subscriptionError) {
      throw new Error(
        `${data.name} was created, but its subscription row could not be created (${subscriptionError.message}). Set its plan in the Subscriptions tab.`,
      );
    }

    await writePlatformAudit(supabaseAdmin, caller.userId, "company.create", String(companyId), {
      name: data.name,
      slug: data.slug,
      admin_email: data.adminEmail,
      ...(data.applicationId ? { application_id: data.applicationId } : {}),
    });

    if (data.applicationId) {
      const { data: approved, error: approveError } = await applicationsTable(supabaseAdmin)
        .update({
          status: "approved",
          company_id: String(companyId),
          reviewed_by: caller.userId,
          reviewed_at: new Date().toISOString(),
        })
        .eq("id", data.applicationId)
        .eq("status", "pending")
        .select("id")
        .maybeSingle();
      if (approveError) {
        throw new Error(
          `${data.name} was created, but its subscription request could not be marked approved (${approveError.message}). Mark it approved from the platform screen.`,
        );
      }
      if (!approved) {
        throw new Error(
          `${data.name} was created, but its subscription request was reviewed elsewhere in the meantime. It stays in the queue; refresh to see it.`,
        );
      }
      await writePlatformAudit(
        supabaseAdmin,
        caller.userId,
        "application.approve",
        String(companyId),
        { application_id: data.applicationId, admin_email: data.adminEmail },
      );
    }

    return { companyId: String(companyId), adminEmail: data.adminEmail, setupLink };
  });

/**
 * Declines one subscription request. Only a pending request can move, so two
 * platform administrators clicking at once cannot overwrite a decision; the
 * applicant's details stay readable for the record.
 */
export const rejectCompanyApplicationFn = createServerFn({ method: "POST" })
  .validator((input: unknown) => {
    const data = (input ?? {}) as Record<string, unknown>;
    const applicationId = readText(data["applicationId"], 36);
    const note = readText(data["note"], 300);
    const accessToken = readText(data["accessToken"], 4096);

    if (accessToken.length < 20) {
      throw new Error("Unauthorized: your session expired. Sign in again.");
    }
    if (!UUID_PATTERN.test(applicationId)) {
      throw new Error("That subscription request could not be identified.");
    }

    return { applicationId, note, accessToken };
  })
  .handler(async ({ data }): Promise<ReviewedApplication> => {
    const { caller, supabaseAdmin } = await requirePlatformManager(data.accessToken);

    const { data: updated, error } = await applicationsTable(supabaseAdmin)
      .update({
        status: "rejected",
        decision_note: data.note,
        reviewed_by: caller.userId,
        reviewed_at: new Date().toISOString(),
      })
      .eq("id", data.applicationId)
      .eq("status", "pending")
      .select("id")
      .maybeSingle();

    if (error) throw new Error(error.message);
    if (!updated) throw new Error("That request has already been reviewed or removed.");

    await writePlatformAudit(supabaseAdmin, caller.userId, "application.reject", null, {
      application_id: data.applicationId,
      note: data.note,
    });

    return { applicationId: data.applicationId, status: "rejected" };
  });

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

export interface CompanySubscription {
  companyId: string;
  plan: string;
  status: string;
  note: string;
  updatedAt: string;
}

/**
 * Sets a company's plan and status. The row is written with the service role
 * because clients have read-only access; the audit entry records the previous
 * and new values so the trail shows what changed, not only that something did.
 */
export const setCompanySubscriptionFn = createServerFn({ method: "POST" })
  .validator((input: unknown) => {
    const data = (input ?? {}) as Record<string, unknown>;
    const companyId = readText(data["companyId"], 36);
    const plan = readText(data["plan"], 20);
    const status = readText(data["status"], 20);
    const note = readText(data["note"], 500);
    const accessToken = readText(data["accessToken"], 4096);

    if (accessToken.length < 20) {
      throw new Error("Unauthorized: your session expired. Sign in again.");
    }
    if (!UUID_PATTERN.test(companyId)) throw new Error("Unknown company.");
    if (!SUBSCRIPTION_PLANS.includes(plan as SubscriptionPlan)) {
      throw new Error("Choose a plan from the list.");
    }
    if (!SUBSCRIPTION_STATUSES.includes(status as SubscriptionStatus)) {
      throw new Error("Choose a status from the list.");
    }

    return { companyId, plan, status, note, accessToken };
  })
  .handler(async ({ data }): Promise<CompanySubscription> => {
    const { caller, supabaseAdmin } = await requirePlatformManager(data.accessToken);

    const { data: before, error: readError } = await subscriptionsTable(supabaseAdmin)
      .select("plan, status, note")
      .eq("company_id", data.companyId)
      .maybeSingle();
    if (readError) throw new Error(readError.message);

    const { data: savedRow, error } = await subscriptionsTable(supabaseAdmin)
      .upsert(
        {
          company_id: data.companyId,
          plan: data.plan,
          status: data.status,
          note: data.note,
          changed_by: caller.userId,
        },
        { onConflict: "company_id" },
      )
      .select("company_id, plan, status, note, updated_at")
      .single();
    if (error) throw new Error(error.message);
    const saved = savedRow as {
      company_id: string;
      plan: string;
      status: string;
      note: string;
      updated_at: string;
    } | null;
    if (!saved) throw new Error("The subscription could not be saved.");

    const previous = (before ?? null) as { plan?: string; status?: string; note?: string } | null;
    try {
      await writePlatformAudit(supabaseAdmin, caller.userId, "subscription.change", data.companyId, {
        previous_plan: previous?.plan ?? null,
        plan: data.plan,
        previous_status: previous?.status ?? null,
        status: data.status,
        note: data.note,
      });
    } catch (auditError) {
      // The change must not stand without its audit record: put the previous state back.
      const restore = previous
        ? await subscriptionsTable(supabaseAdmin)
            .upsert(
              {
                company_id: data.companyId,
                plan: previous.plan,
                status: previous.status,
                note: previous.note ?? "",
                changed_by: caller.userId,
              },
              { onConflict: "company_id" },
            )
        : await subscriptionsTable(supabaseAdmin).delete().eq("company_id", data.companyId);
      if (restore.error) {
        throw new Error(
          `${(auditError as Error).message} The subscription could not be restored automatically; check it in the Subscriptions tab.`,
        );
      }
      throw auditError;
    }

    return {
      companyId: saved.company_id,
      plan: saved.plan,
      status: saved.status,
      note: saved.note,
      updatedAt: saved.updated_at,
    };
  });

/** Every company's subscription, for the platform owner's subscriptions tab. */
export const listCompanySubscriptionsFn = createServerFn({ method: "POST" })
  .validator((input: unknown) => {
    const data = (input ?? {}) as Record<string, unknown>;
    const accessToken = readText(data["accessToken"], 4096);
    if (accessToken.length < 20) {
      throw new Error("Unauthorized: your session expired. Sign in again.");
    }
    return { accessToken };
  })
  .handler(async ({ data }): Promise<CompanySubscription[]> => {
    const { supabaseAdmin } = await requirePlatformManager(data.accessToken);

    const { data: rows, error } = (await subscriptionsTable(supabaseAdmin).select(
      "company_id, plan, status, note, updated_at",
    )) as unknown as {
      data: Array<{
        company_id: string;
        plan: string;
        status: string;
        note: string;
        updated_at: string;
      }> | null;
      error: { message: string } | null;
    };
    if (error) throw new Error(error.message);

    return (rows ?? []).map((row) => ({
      companyId: row.company_id,
      plan: row.plan,
      status: row.status,
      note: row.note,
      updatedAt: row.updated_at,
    }));
  });

/** The platform audit trail, newest first, for the owner's activity tab. */
export interface PlatformAuditEntry {
  id: string;
  createdAt: string;
  actorEmail: string | null;
  action: string;
  companyId: string | null;
  detail: Record<string, string | number | boolean | null>;
}

export const listPlatformActivityFn = createServerFn({ method: "POST" })
  .validator((input: unknown) => {
    const data = (input ?? {}) as Record<string, unknown>;
    const accessToken = readText(data["accessToken"], 4096);
    if (accessToken.length < 20) {
      throw new Error("Unauthorized: your session expired. Sign in again.");
    }
    return { accessToken };
  })
  .handler(async ({ data }) => {
    const { supabaseAdmin } = await requirePlatformManager(data.accessToken);

    const { data: rows, error } = await supabaseAdmin
      .from("platform_audit_log")
      .select("id, occurred_at, actor_email, action, company_id, detail")
      .order("occurred_at", { ascending: false })
      .limit(200);
    if (error) throw new Error(error.message);

    return (rows ?? []).map((row) => ({
      id: String(row.id),
      createdAt: String(row.occurred_at),
      actorEmail: row.actor_email ?? null,
      action: String(row.action),
      companyId: row.company_id ?? null,
      detail: (row.detail ?? {}) as Record<string, string | number | boolean | null>,
    }));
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
    const origin = readOrigin(data["appOrigin"]);

    return { companyId, accessToken, origin };
  })
  .handler(async ({ data }): Promise<CompanySetupLink> => {
    const { caller, supabaseAdmin } = await requirePlatformManager(data.accessToken);
    const callerDb = await platformRpcClient(data.accessToken);

    const { data: directory, error } = await callerDb.rpc("platform_company_directory");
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

    const setupLink = await generateSetupLink(supabaseAdmin, company.admin_email, data.origin);

    await writePlatformAudit(supabaseAdmin, caller.userId, "company.setup_link", data.companyId, {
      admin_email: company.admin_email,
    });

    return { companyId: data.companyId, adminEmail: company.admin_email, setupLink };
  });

/**
 * Sets a new password for a company's administrator directly, so the platform
 * owner can hand over working sign-in details without a setup link. The account
 * is found from the database, never from the browser, and the password itself is
 * never written to the audit trail.
 */
export const setCompanyPasswordFn = createServerFn({ method: "POST" })
  .validator((input: unknown) => {
    const data = (input ?? {}) as Record<string, unknown>;
    const companyId = readText(data["companyId"], 36);
    const password = typeof data["password"] === "string" ? data["password"] : "";
    const accessToken = readText(data["accessToken"], 4096);

    if (accessToken.length < 20) {
      throw new Error("Unauthorized: your session expired. Sign in again.");
    }
    if (!UUID_PATTERN.test(companyId)) throw new Error("Unknown company.");
    if (password.length < 8) throw new Error("Use a password with at least 8 characters.");
    if (password.length > 72) throw new Error("Password can have at most 72 characters.");

    return { companyId, password, accessToken };
  })
  .handler(async ({ data }): Promise<CompanyPasswordResult> => {
    const { caller, supabaseAdmin } = await requirePlatformManager(data.accessToken);
    const callerDb = await platformRpcClient(data.accessToken);

    const { data: directory, error } = await callerDb.rpc("platform_company_directory");
    if (error) throw new Error(error.message);

    const company = (
      directory as { id: string; name: string; admin_email: string | null }[] | null
    )?.find((row) => row.id === data.companyId);
    if (!company) throw new Error("That company no longer exists.");
    if (!company.admin_email) {
      throw new Error(
        "This company has no active administrator. Create one in the company's staff screen before setting a password.",
      );
    }

    const adminEmail = company.admin_email;
    const { data: profiles, error: profileError } = await supabaseAdmin
      .from("profiles")
      .select("id, email")
      .eq("company_id", data.companyId)
      .eq("active", true);
    if (profileError) throw new Error(profileError.message);

    const admin = (profiles as { id: string; email: string | null }[] | null)?.find(
      (row) => (row.email ?? "").toLowerCase() === adminEmail.toLowerCase(),
    );
    if (!admin) {
      throw new Error(`Could not find the sign-in for ${adminEmail}. Issue a setup link instead.`);
    }

    const { error: updateError } = await supabaseAdmin.auth.admin.updateUserById(admin.id, {
      password: data.password,
    });
    if (updateError) throw new Error(friendlyError(updateError.message));

    await writePlatformAudit(supabaseAdmin, caller.userId, "company.set_password", data.companyId, {
      admin_email: adminEmail,
    });

    return { companyId: data.companyId, adminEmail };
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
    const callerDb = await platformRpcClient(data.accessToken);

    const { data: exported, error } = await callerDb.rpc("platform_export_company", {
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
    const callerDb = await platformRpcClient(data.accessToken);

    const { data: purged, error } = await callerDb.rpc("platform_purge_company", {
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
