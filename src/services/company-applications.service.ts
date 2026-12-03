/**
 * Company subscription requests.
 *
 * Applicants are anonymous, so the table is closed to every client role:
 * submitting goes through one validated security-definer function, and reading
 * the queue through another that checks platform staff. The approve/reject
 * decisions live in the platform server functions, because approving must
 * create the company administrator's sign-in as well as the company.
 */
import { queryOptions } from "@tanstack/react-query";

import { supabase } from "@/services/backend-client";
import { rejectCompanyApplicationFn } from "@/functions/platform";
import {
  normalizeCompanyApplication,
  validateCompanyApplication,
  type CompanyApplicationStatus,
  type NewCompanyApplicationInput,
} from "@/domain/companyApplications";
import { currentAccessToken } from "./staff.service";

/**
 * The generated Database types predate this table and its functions, so the RPC
 * surface is typed here rather than by editing generated code.
 */
interface RpcClient {
  rpc: (
    fn: string,
    args?: Record<string, unknown>,
  ) => Promise<{ data: unknown; error: { message: string } | null }>;
}

function rpcClient(): RpcClient {
  // Member call on purpose: supabase-js reads `this` inside rpc().
  return supabase as unknown as RpcClient;
}

export interface CompanyApplication {
  id: string;
  companyName: string;
  contactName: string;
  email: string;
  phone: string;
  staffCount: string;
  message: string;
  status: CompanyApplicationStatus;
  companyId: string | null;
  decisionNote: string;
  reviewedAt: string | null;
  createdAt: string;
}

/** Public: asks for a portal. The database enforces the same rules again. */
export async function submitCompanyApplication(
  input: NewCompanyApplicationInput,
): Promise<{ id: string; createdAt: string }> {
  const clean = normalizeCompanyApplication(input);
  const problem = validateCompanyApplication(clean);
  if (problem) throw new Error(problem);

  const { data, error } = await rpcClient().rpc("submit_company_application", {
    _company_name: clean.companyName,
    _contact_name: clean.contactName,
    _email: clean.email,
    _phone: clean.phone,
    _staff_count: clean.staffCount,
    _message: clean.message,
  });
  if (error) throw new Error(error.message);

  return data as { id: string; createdAt: string };
}

/** Platform staff only; the function raises rather than returning an empty list. */
export async function listCompanyApplications(): Promise<CompanyApplication[]> {
  const { data, error } = await rpcClient().rpc("platform_company_applications");
  if (error) throw new Error(error.message);
  return (data ?? []) as CompanyApplication[];
}

export async function rejectCompanyApplication(
  applicationId: string,
  note = "",
): Promise<{ applicationId: string; status: "rejected" }> {
  return rejectCompanyApplicationFn({
    data: { applicationId, note, accessToken: await currentAccessToken() },
  });
}

export const platformApplicationsQuery = queryOptions({
  queryKey: ["platform", "applications"],
  queryFn: listCompanyApplications,
  staleTime: 15_000,
});
