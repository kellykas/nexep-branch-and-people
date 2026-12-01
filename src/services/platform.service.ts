/**
 * Platform company administration.
 *
 * Reads are ordinary browser queries: RLS lets platform staff see every company
 * while everyone else sees only their own. The write goes through a server
 * function because it must create a sign-in with the service role.
 */
import { queryOptions } from "@tanstack/react-query";
import { supabase } from "@/services/backend-client";
import {
  createCompanyFn,
  setCompanyActiveFn,
  type CompanyActiveResult,
  type CreatedCompany,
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
}

export interface NewCompanyInput {
  name: string;
  slug: string;
  adminName: string;
  adminEmail: string;
  password: string;
}

function countByCompany(rows: { company_id: string | null }[] | null): Map<string, number> {
  const counts = new Map<string, number>();
  for (const row of rows ?? []) {
    if (!row.company_id) continue;
    counts.set(row.company_id, (counts.get(row.company_id) ?? 0) + 1);
  }
  return counts;
}

export async function listCompanies(): Promise<PlatformCompany[]> {
  const [companies, profiles, branches] = await Promise.all([
    supabase.from("companies").select("id, name, slug, active, created_at").order("name"),
    supabase.from("profiles").select("company_id"),
    supabase.from("branches").select("company_id"),
  ]);

  if (companies.error) throw new Error(companies.error.message);
  if (profiles.error) throw new Error(profiles.error.message);
  if (branches.error) throw new Error(branches.error.message);

  const staff = countByCompany(profiles.data);
  const branchCounts = countByCompany(branches.data);

  return (companies.data ?? []).map((company) => ({
    id: company.id,
    name: company.name,
    slug: company.slug,
    active: company.active,
    createdAt: company.created_at,
    staffCount: staff.get(company.id) ?? 0,
    branchCount: branchCounts.get(company.id) ?? 0,
  }));
}

export async function createCompany(input: NewCompanyInput): Promise<CreatedCompany> {
  return createCompanyFn({ data: { ...input, accessToken: await currentAccessToken() } });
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
  return setCompanyActiveFn({ data: { companyId, active, accessToken: await currentAccessToken() } });
}

export const platformCompaniesQuery = queryOptions({
  queryKey: ["platform", "companies"],
  queryFn: listCompanies,
  staleTime: 15_000,
});
