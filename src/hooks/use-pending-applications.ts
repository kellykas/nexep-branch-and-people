import { useQuery } from "@tanstack/react-query";

import { useSession } from "@/hooks/use-session";
import { platformApplicationsQuery } from "@/services/company-applications.service";

/** Slower than the request inbox: company applications arrive far less often. */
const POLL_MS = 60_000;

/**
 * Number of subscription requests waiting for a decision, for the platform
 * owner's sidebar badge. Non-staff never fetch the queue; the database refuses
 * it for them anyway. The query is shared with the /platform page.
 */
export function usePendingApplications(): number {
  const { viewer } = useSession();
  const allowed = viewer?.platformStaff === true;
  const { data = 0 } = useQuery({
    ...platformApplicationsQuery,
    enabled: allowed,
    refetchInterval: allowed ? POLL_MS : false,
    select: (rows) => rows.filter((row) => row.status === "pending").length,
  });
  return allowed ? data : 0;
}
