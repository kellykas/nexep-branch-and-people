/**
 * Platform company administration.
 *
 * Reads go through a security-definer directory function so the browser gets
 * company names and counts, never every tenant's staff rows. Writes and exports
 * go through server functions because they need the service role to create
 * sign-ins, issue recovery links, or delete a company.
 */
import { queryOptions } from "@tanstack/react-query";
import { supabase } from "@/services/backend-client";
import {
  createCompanyFn,
  createCompanySetupLinkFn,
  exportCompanyFn,
  purgeCompanyFn,
  listCompanySubscriptionsFn,
  listPlatformActivityFn,
  setCompanyActiveFn,
  setCompanyPasswordFn,
  setCompanySubscriptionFn,
  type CompanyActiveResult,
  type CompanyExport,
  type CompanyPasswordResult,
  type CompanySetupLink,
  type CreatedCompany,
  type PurgedCompany,
} from "@/functions/platform";
import { currentAccessToken } from "./staff.service";

export interface PlatformCompany {
  id: string;
  name: string;
  slug: string;
  active: boolean;
  createdAt: string;
  staffCount: number;
  branchCount: number;
  adminEmail: string | null;
}

export interface NewCompanyInput {
  name: string;
  slug: string;
  adminName: string;
  adminEmail: string;
}

/**
 * Counts come from the database. The old version selected every profile and
 * branch row in the browser and tallied them client-side, which downloaded the
 * whole platform's staff directory to one tab.
 */
export async function listCompanies(): Promise<PlatformCompany[]> {
  const { data, error } = await supabase.rpc("platform_company_directory");
  if (error) throw new Error(error.message);

  return (data ?? []).map((company) => ({
    id: company.id,
    name: company.name,
    slug: company.slug,
    active: company.active,
    createdAt: company.created_at,
    staffCount: company.staff_count,
    branchCount: company.branch_count,
    adminEmail: company.admin_email,
  }));
}

/**
 * The page the setup link must return to. A recovery link without an explicit
 * redirect drops the administrator on the dashboard, signed in but with no
 * password, so the origin travels with every request that mints one.
 */
function appOrigin(): string {
  return typeof window === "undefined" ? "" : window.location.origin;
}

/**
 * Creates the company, its seeded books and its administrator's sign-in. When
 * the form came from a subscription request, its id is sent too so the request
 * is marked approved against the new company in the same action.
 */
export async function createCompany(
  input: NewCompanyInput,
  applicationId?: string,
): Promise<CreatedCompany> {
  return createCompanyFn({
    data: {
      ...input,
      ...(applicationId ? { applicationId } : {}),
      accessToken: await currentAccessToken(),
      appOrigin: appOrigin(),
    },
  });
}

/**
 * Activates or deactivates a company. Deactivation is enforced in PostgreSQL:
 * its people immediately lose company reads and cannot post, while platform
 * staff keep seeing it so they can reactivate it.
 */
export async function setCompanyActive(
  companyId: string,
  active: boolean,
): Promise<CompanyActiveResult> {
  return setCompanyActiveFn({
    data: { companyId, active, accessToken: await currentAccessToken() },
  });
}

/** Issues a fresh recovery link for the company's active administrator. */
export async function createCompanySetupLink(companyId: string): Promise<CompanySetupLink> {
  return createCompanySetupLinkFn({
    data: { companyId, accessToken: await currentAccessToken(), appOrigin: appOrigin() },
  });
}

/** Sets a new password for the company's active administrator directly. */
export async function setCompanyPassword(
  companyId: string,
  password: string,
): Promise<CompanyPasswordResult> {
  return setCompanyPasswordFn({
    data: { companyId, password, accessToken: await currentAccessToken() },
  });
}

/** The complete per-company export, ready to save as a JSON file. */
export async function exportCompany(companyId: string): Promise<CompanyExport> {
  return exportCompanyFn({ data: { companyId, accessToken: await currentAccessToken() } });
}

/** Irreversible: requires the company's short name as confirmation. */
export async function purgeCompany(
  companyId: string,
  confirmation: string,
): Promise<PurgedCompany> {
  return purgeCompanyFn({
    data: { companyId, confirmation, accessToken: await currentAccessToken() },
  });
}

export const platformCompaniesQuery = queryOptions({
  queryKey: ["platform", "companies"],
  queryFn: listCompanies,
  staleTime: 15_000,
});

export interface CompanySubscriptionRecord {
  companyId: string;
  plan: string;
  status: string;
  note: string;
  updatedAt: string;
}

export interface PlatformActivityEntry {
  id: string;
  createdAt: string;
  actorEmail: string | null;
  action: string;
  companyId: string | null;
  detail: Record<string, string | number | boolean | null>;
}

/** Sets a company's plan and status and records the change in the audit trail. */
export async function setCompanySubscription(input: {
  companyId: string;
  plan: string;
  status: string;
  note: string;
}): Promise<CompanySubscriptionRecord> {
  return setCompanySubscriptionFn({
    data: { ...input, accessToken: await currentAccessToken() },
  });
}

export async function listCompanySubscriptions(): Promise<CompanySubscriptionRecord[]> {
  return listCompanySubscriptionsFn({ data: { accessToken: await currentAccessToken() } });
}

export async function listPlatformActivity(): Promise<PlatformActivityEntry[]> {
  return listPlatformActivityFn({ data: { accessToken: await currentAccessToken() } });
}

export const platformSubscriptionsQuery = queryOptions({
  queryKey: ["platform", "subscriptions"],
  queryFn: listCompanySubscriptions,
  staleTime: 15_000,
});

export const platformActivityQuery = queryOptions({
  queryKey: ["platform", "activity"],
  queryFn: listPlatformActivity,
  staleTime: 15_000,
});
