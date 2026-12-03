import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { t } from "@/domain/i18n";
import { DataTable, SectionCard } from "@/components/shared";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { APPLICATION_STATUS_LABELS } from "@/domain/companyApplications";
import {
  platformApplicationsQuery,
  rejectCompanyApplication,
  type CompanyApplication,
} from "@/services/company-applications.service";

interface RequestsPanelProps {
  onApprove: (application: CompanyApplication) => void;
}

export function RequestsPanel({ onApprove }: RequestsPanelProps) {
  const applications = useQuery(platformApplicationsQuery);
  const queryClient = useQueryClient();

  const reject = useMutation({
    mutationFn: ({ application, note }: { application: CompanyApplication; note: string }) =>
      rejectCompanyApplication(application.id, note),
    onSuccess: async () => {
      toast.success("Request declined. The applicant was not given a portal.");
      await queryClient.invalidateQueries({ queryKey: platformApplicationsQuery.queryKey });
    },
    onError: (error) => {
      toast.error(error instanceof Error ? error.message : "Could not decline the request.");
    },
  });

  function declineRequest(application: CompanyApplication) {
    const note = window.prompt(
      `Decline ${application.companyName}'s subscription request? Optionally write a note for the record. Their details stay in the list.`,
      "",
    );
    if (note === null) return;
    reject.mutate({ application, note: note.trim() });
  }

  return (
    <SectionCard title={t("Subscription requests")}>
      {applications.isPending ? (
        <p className="px-4 py-6 text-sm text-muted-foreground">{t("Loading requests…")}</p>
      ) : applications.isError ? (
        <p className="px-4 py-6 text-sm text-destructive">
          {t("Could not load subscription requests")}: {applications.error.message}
        </p>
      ) : applications.data.length === 0 ? (
        <p className="px-4 py-6 text-sm text-muted-foreground">
          {t("No company has applied yet. The public form lives at /start.")}
        </p>
      ) : (
        <DataTable<CompanyApplication>
          rows={applications.data}
          rowKey={(application) => application.id}
          columns={[
            {
              header: "Company",
              cell: (application) => (
                <div className="leading-tight">
                  <div className="font-medium">{application.companyName}</div>
                  <div className="text-xs text-muted-foreground">
                    {application.staffCount || "—"}
                  </div>
                </div>
              ),
            },
            {
              header: "Contact",
              cell: (application) => (
                <div className="leading-tight">
                  <div>{application.contactName}</div>
                  <div className="text-xs text-muted-foreground">
                    {application.email}
                    {application.phone ? ` · ${application.phone}` : ""}
                  </div>
                </div>
              ),
            },
            {
              header: "Message",
              cell: (application) =>
                application.message ? (
                  <span className="line-clamp-2 block max-w-[220px] text-xs">
                    {application.message}
                  </span>
                ) : (
                  <span className="text-xs text-muted-foreground">—</span>
                ),
            },
            {
              header: "Status",
              cell: (application) => (
                <Badge
                  variant={
                    application.status === "pending"
                      ? "default"
                      : application.status === "approved"
                        ? "secondary"
                        : "outline"
                  }
                >
                  {t(APPLICATION_STATUS_LABELS[application.status])}
                </Badge>
              ),
            },
            {
              header: "Received",
              cell: (application) => new Date(application.createdAt).toLocaleDateString(),
            },
            {
              header: "Actions",
              cell: (application) =>
                application.status === "pending" ? (
                  <div className="flex flex-wrap gap-2">
                    <Button
                      type="button"
                      size="sm"
                      disabled={reject.isPending}
                      onClick={() => onApprove(application)}
                    >
                      {t("Approve")}
                    </Button>
                    <Button
                      type="button"
                      size="sm"
                      variant="outline"
                      className="text-destructive"
                      disabled={reject.isPending}
                      onClick={() => declineRequest(application)}
                    >
                      {t("Decline")}
                    </Button>
                  </div>
                ) : (
                  <span className="text-xs text-muted-foreground">
                    {application.decisionNote || "—"}
                  </span>
                ),
            },
          ]}
        />
      )}
    </SectionCard>
  );
}
