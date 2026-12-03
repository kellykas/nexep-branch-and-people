import { useQuery } from "@tanstack/react-query";
import { t } from "@/domain/i18n";
import { DataTable, SectionCard } from "@/components/shared";
import { Badge } from "@/components/ui/badge";
import {
  platformActivityQuery,
  platformCompaniesQuery,
  type PlatformActivityEntry,
} from "@/services/platform.service";

/** Everything platform staff have changed, newest first. Read-only. */
export function ActivityPanel() {
  const activity = useQuery(platformActivityQuery);
  const companies = useQuery(platformCompaniesQuery);

  if (activity.isPending) {
    return <p className="px-4 py-6 text-sm text-muted-foreground">{t("Loading activity…")}</p>;
  }
  if (activity.isError) {
    return (
      <p className="px-4 py-6 text-sm text-destructive">
        {t("Could not load activity")}: {activity.error.message}
      </p>
    );
  }

  const companyNames = new Map((companies.data ?? []).map((company) => [company.id, company.name]));

  return (
    <SectionCard title={t("Activity log")}>
      {activity.data.length === 0 ? (
        <p className="px-4 py-6 text-sm text-muted-foreground">{t("No activity yet.")}</p>
      ) : (
        <DataTable<PlatformActivityEntry>
          rows={activity.data}
          rowKey={(entry) => entry.id}
          columns={[
            {
              header: "When",
              cell: (entry) => (
                <span className="whitespace-nowrap text-xs">
                  {new Date(entry.createdAt).toLocaleString()}
                </span>
              ),
            },
            {
              header: "Action",
              cell: (entry) => <Badge variant="secondary">{entry.action}</Badge>,
            },
            {
              header: "Company",
              cell: (entry) =>
                entry.companyId
                  ? (companyNames.get(entry.companyId) ?? entry.companyId)
                  : <span className="text-xs text-muted-foreground">{t("None")}</span>,
            },
            {
              header: "By",
              cell: (entry) => entry.actorEmail ?? <span className="text-xs text-muted-foreground">{t("System")}</span>,
            },
            {
              header: "Details",
              cell: (entry) => (
                <code className="block max-w-[360px] truncate text-xs text-muted-foreground">
                  {JSON.stringify(entry.detail)}
                </code>
              ),
            },
          ]}
        />
      )}
    </SectionCard>
  );
}
