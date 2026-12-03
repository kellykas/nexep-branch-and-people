import { useState } from "react";
import { createFileRoute } from "@tanstack/react-router";
import { useQuery } from "@tanstack/react-query";
import { AppShell } from "@/components/layout/AppShell";
import { t } from "@/domain/i18n";
import { AccessDenied, PageHeader } from "@/components/shared";
import { useSession } from "@/hooks/use-session";
import { AdminSignIn } from "@/components/admin/AdminSignIn";
import { AdminConsoleShell, type AdminSection } from "@/components/admin/AdminConsoleShell";
import { usePendingApplications } from "@/hooks/use-pending-applications";
import { RequestsPanel } from "@/components/admin/RequestsPanel";
import { CompaniesPanel } from "@/components/admin/CompaniesPanel";
import { SubscriptionsPanel } from "@/components/admin/SubscriptionsPanel";
import { ActivityPanel } from "@/components/admin/ActivityPanel";
import { AdminStats } from "@/components/admin/AdminStats";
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

const SECTION_COPY: Record<AdminSection, { title: string; description: string }> = {
  requests: {
    title: "Subscription requests",
    description: "Review new company applications and approve or decline them.",
  },
  companies: {
    title: "Companies",
    description: "Create companies and review every company on the platform.",
  },
  subscriptions: {
    title: "Subscriptions",
    description: "Set each company's plan and status. Every change is written to the activity log.",
  },
  activity: {
    title: "Activity log",
    description: "Every platform change, who made it and when.",
  },
};

function AdminPortal() {
  const { status, viewer } = useSession();
  const allowed = viewer?.platformStaff === true;
  const pending = usePendingApplications();
  const companies = useQuery({ ...platformCompaniesQuery, enabled: allowed });
  const [section, setSection] = useState<AdminSection>("requests");
  const [approval, setApproval] = useState<CompanyApplication | null>(null);

  if (status === "signed_out") return <AdminSignIn />;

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
  const copy = SECTION_COPY[section];

  return (
    <AdminConsoleShell
      section={section}
      onSectionChange={setSection}
      pendingRequests={pending}
      companyCount={companyCount}
      title={copy.title}
      description={copy.description}
    >
      <AdminStats companies={companies.data} />
      {section === "requests" && (
        <RequestsPanel
          onApprove={(application) => {
            setApproval(application);
            setSection("companies");
            requestAnimationFrame(() =>
              document.getElementById("company-name")?.scrollIntoView({ behavior: "smooth", block: "center" }),
            );
          }}
        />
      )}
      {section === "companies" && (
        <CompaniesPanel approval={approval} onApprovalDone={() => setApproval(null)} />
      )}
      {section === "subscriptions" && <SubscriptionsPanel />}
      {section === "activity" && <ActivityPanel />}
    </AdminConsoleShell>
  );
}
