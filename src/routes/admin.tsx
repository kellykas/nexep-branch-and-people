import { useState } from "react";
import { createFileRoute } from "@tanstack/react-router";
import { useQuery } from "@tanstack/react-query";
import { AppShell } from "@/components/layout/AppShell";
import { t } from "@/domain/i18n";
import { AccessDenied, PageHeader } from "@/components/shared";
import { Badge } from "@/components/ui/badge";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { useSession } from "@/hooks/use-session";
import { usePendingApplications } from "@/hooks/use-pending-applications";
import { RequestsPanel } from "@/components/admin/RequestsPanel";
import { CompaniesPanel } from "@/components/admin/CompaniesPanel";
import { SubscriptionsPanel } from "@/components/admin/SubscriptionsPanel";
import { ActivityPanel } from "@/components/admin/ActivityPanel";
import { platformCompaniesQuery } from "@/services/platform.service";
import type { CompanyApplication } from "@/services/company-applications.service";

export const Route = createFileRoute("/admin")({
  head: () => ({
    meta: [
      { title: "Super admin — FinDesk" },
      {
        name: "description",
        content: "Manage every company, subscription requests, subscriptions and the activity log.",
      },
      { property: "og:title", content: "Super admin — FinDesk" },
      { property: "og:description", content: "Platform administration for FinDesk staff." },
    ],
  }),
  component: AdminPortal,
});

type AdminTab = "requests" | "companies" | "subscriptions" | "activity";

function AdminPortal() {
  const { viewer } = useSession();
  const allowed = viewer?.platformStaff === true;
  const pending = usePendingApplications();
  const companies = useQuery({ ...platformCompaniesQuery, enabled: allowed });
  const [tab, setTab] = useState<AdminTab>("requests");
  const [approval, setApproval] = useState<CompanyApplication | null>(null);

  if (!allowed) {
    return (
      <AppShell>
        <PageHeader title={t("Super admin")} description={t("Platform administration.")} />
        <AccessDenied
          title={t("This screen belongs to the platform team")}
          description={t(
            "Platform administration is only open to platform staff. Your company's employees and settings live inside your own portal.",
          )}
        />
      </AppShell>
    );
  }

  const companyCount = companies.data?.length ?? 0;

  return (
    <AppShell>
      <PageHeader
        title={t("Super admin")}
        description={t(
          "Review subscription requests, create companies, set their plans and statuses, and follow every change.",
        )}
        actions={
          pending > 0 ? (
            <Badge variant="destructive">{t("{count} awaiting decision", { count: pending })}</Badge>
          ) : null
        }
      />

      <Tabs value={tab} onValueChange={(value) => setTab(value as AdminTab)} className="space-y-6">
        <TabsList>
          <TabsTrigger value="requests">
            {t("Requests")}
            {pending > 0 ? <span className="ms-2 text-xs">({pending})</span> : null}
          </TabsTrigger>
          <TabsTrigger value="companies">
            {t("Companies")}
            {companyCount > 0 ? <span className="ms-2 text-xs">({companyCount})</span> : null}
          </TabsTrigger>
          <TabsTrigger value="subscriptions">{t("Subscriptions")}</TabsTrigger>
          <TabsTrigger value="activity">{t("Activity")}</TabsTrigger>
        </TabsList>

        <TabsContent value="requests">
          <RequestsPanel
            onApprove={(application) => {
              setApproval(application);
              setTab("companies");
              requestAnimationFrame(() =>
                document.getElementById("company-name")?.scrollIntoView({ behavior: "smooth", block: "center" }),
              );
            }}
          />
        </TabsContent>

        <TabsContent value="companies">
          <CompaniesPanel approval={approval} onApprovalDone={() => setApproval(null)} />
        </TabsContent>

        <TabsContent value="subscriptions">
          <SubscriptionsPanel />
        </TabsContent>

        <TabsContent value="activity">
          <ActivityPanel />
        </TabsContent>
      </Tabs>
    </AppShell>
  );
}
