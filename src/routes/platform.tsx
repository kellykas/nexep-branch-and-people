import { useState, type FormEvent } from "react";
import { createFileRoute } from "@tanstack/react-router";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { AppShell } from "@/components/layout/AppShell";
import { t } from "@/domain/i18n";
import { AccessDenied, DataTable, PageHeader, SectionCard } from "@/components/shared";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { useSession } from "@/hooks/use-session";
import { APPLICATION_STATUS_LABELS, suggestCompanySlug } from "@/domain/companyApplications";
import {
  platformApplicationsQuery,
  rejectCompanyApplication,
  type CompanyApplication,
} from "@/services/company-applications.service";
import {
  createCompany,
  createCompanySetupLink,
  exportCompany,
  platformCompaniesQuery,
  purgeCompany,
  setCompanyActive,
  type NewCompanyInput,
  type PlatformCompany,
} from "@/services/platform.service";

export const Route = createFileRoute("/platform")({
  head: () => ({
    meta: [
      { title: "Companies — FinDesk" },
      {
        name: "description",
        content: "Create companies, seed their books and appoint their first administrator.",
      },
      { property: "og:title", content: "Companies — FinDesk" },
      { property: "og:description", content: "Platform company administration." },
    ],
  }),
  component: Platform,
});

const EMPTY: NewCompanyInput = {
  name: "",
  slug: "",
  adminName: "",
  adminEmail: "",
};

interface SetupLinkState {
  companyName: string;
  email: string;
  link: string;
}

function Platform() {
  const { viewer } = useSession();
  const allowed = viewer?.platformStaff === true;
  const companies = useQuery({ ...platformCompaniesQuery, enabled: allowed });
  const applications = useQuery({ ...platformApplicationsQuery, enabled: allowed });
  const queryClient = useQueryClient();
  const [form, setForm] = useState<NewCompanyInput>(EMPTY);
  const [setup, setSetup] = useState<SetupLinkState | null>(null);
  const [approving, setApproving] = useState<CompanyApplication | null>(null);
  const pendingCount = (applications.data ?? []).filter((row) => row.status === "pending").length;

  const create = useMutation({
    mutationFn: (input: NewCompanyInput) => createCompany(input, approving?.id),
    onSuccess: async (result) => {
      setSetup({
        companyName: form.name,
        email: result.adminEmail,
        link: result.setupLink,
      });
      toast.success(
        approving
          ? "Company created and the subscription request approved. Share the one-time setup link with its administrator."
          : "Company created. Share the one-time setup link with its administrator.",
      );
      setForm(EMPTY);
      setApproving(null);
      await Promise.all([
        queryClient.invalidateQueries({ queryKey: platformCompaniesQuery.queryKey }),
        queryClient.invalidateQueries({ queryKey: platformApplicationsQuery.queryKey }),
      ]);
    },
    onError: (error) => {
      toast.error(error instanceof Error ? error.message : "Could not create the company.");
    },
  });

  const recovery = useMutation({
    mutationFn: (company: PlatformCompany) => createCompanySetupLink(company.id),
    onSuccess: (result, company) => {
      setSetup({ companyName: company.name, email: result.adminEmail, link: result.setupLink });
      toast.success("New setup link created. It can be used once, then expires.");
    },
    onError: (error) => {
      toast.error(error instanceof Error ? error.message : "Could not create a setup link.");
    },
  });

  async function copySetupLink() {
    if (!setup) return;
    try {
      await navigator.clipboard.writeText(setup.link);
      toast.success("Setup link copied.");
    } catch {
      toast.error("Could not copy. Select the link and copy it manually.");
    }
  }

  const downloadExport = useMutation({
    mutationFn: (companyId: string) => exportCompany(companyId),
    onSuccess: ({ fileName, json }) => {
      const url = URL.createObjectURL(new Blob([json], { type: "application/json" }));
      const link = document.createElement("a");
      link.href = url;
      link.download = fileName;
      document.body.appendChild(link);
      link.click();
      link.remove();
      URL.revokeObjectURL(url);
      toast.success(`Exported ${fileName}. Keep this file before deleting anything.`);
    },
    onError: (error) => {
      toast.error(error instanceof Error ? error.message : "Could not export the company.");
    },
  });

  const purge = useMutation({
    mutationFn: ({ companyId, confirmation }: { companyId: string; confirmation: string }) =>
      purgeCompany(companyId, confirmation),
    onSuccess: async (result) => {
      toast.success(
        `${result.name} deleted: ${result.deletedRows} row(s) and ${result.removedSignIns} sign-in(s) removed.`,
      );
      await queryClient.invalidateQueries({ queryKey: platformCompaniesQuery.queryKey });
    },
    onError: (error) => {
      toast.error(error instanceof Error ? error.message : "Could not delete the company.");
    },
  });

  function requestPurge(company: PlatformCompany) {
    const typed = window.prompt(
      `This permanently deletes ${company.name} and all of its books, staff and sign-ins. Export it first if you have not.\n\nType the short name "${company.slug}" to confirm:`,
    );
    if (typed === null) return;
    if (typed.trim().toLowerCase() !== company.slug.toLowerCase()) {
      toast.error("The short name did not match. Nothing was deleted.");
      return;
    }
    if (!window.confirm(`Delete ${company.name} permanently? This cannot be undone.`)) return;
    purge.mutate({ companyId: company.id, confirmation: typed });
  }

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

  function approveRequest(application: CompanyApplication) {
    setApproving(application);
    setSetup(null);
    setForm({
      name: application.companyName,
      slug: suggestCompanySlug(application.companyName),
      adminName: application.contactName,
      adminEmail: application.email,
    });
    document.getElementById("company-name")?.scrollIntoView({ behavior: "smooth", block: "center" });
  }

  function declineRequest(application: CompanyApplication) {
    const note = window.prompt(
      `Decline ${application.companyName}'s subscription request? Optionally write a note for the record. Their details stay in the list.`,
      "",
    );
    if (note === null) return;
    reject.mutate({ application, note: note.trim() });
  }

  const setActive = useMutation({
    mutationFn: ({ companyId, active }: { companyId: string; active: boolean }) =>
      setCompanyActive(companyId, active),
    onSuccess: async (result) => {
      toast.success(
        result.active
          ? "Company activated. Its staff can use the workspace again."
          : "Company deactivated. Its staff can no longer read or post.",
      );
      await queryClient.invalidateQueries({ queryKey: platformCompaniesQuery.queryKey });
    },
    onError: (error) => {
      toast.error(error instanceof Error ? error.message : "Could not change the company.");
    },
  });

  if (!allowed) {
    return (
      <AppShell>
        <PageHeader title={t("Companies")} description={t("Platform company administration.")} />
        <AccessDenied
          title={t("This screen belongs to the platform team")}
          description={t(
            "Company administration is only open to platform staff. Your company's employees and settings live inside your own portal.",
          )}
        />
      </AppShell>
    );
  }

  function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    create.mutate(form);
  }

  function field(key: keyof NewCompanyInput) {
    return {
      value: form[key],
      onChange: (event: React.ChangeEvent<HTMLInputElement>) =>
        setForm((current) => ({ ...current, [key]: event.target.value })),
    };
  }

  return (
    <AppShell>
      <PageHeader
        title={t("Companies")}
        description={t(
          "Each company gets its own books, branches and administrator. Nothing is shared between companies.",
        )}
        actions={
          pendingCount > 0 ? (
            <Badge variant="destructive">
              {t("{count} awaiting decision", { count: pendingCount })}
            </Badge>
          ) : null
        }
      />

      <div className="space-y-6">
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
                          disabled={create.isPending}
                          onClick={() => approveRequest(application)}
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
                        {application.decisionNote ||
                          companies.data?.find((company) => company.id === application.companyId)
                            ?.name ||
                          "—"}
                      </span>
                    ),
                },
              ]}
            />
          )}
        </SectionCard>

        <SectionCard title={t("New company")}>
          {approving ? (
            <div className="mx-4 mt-4 flex flex-wrap items-center justify-between gap-3 rounded-xl border border-primary/30 bg-primary/5 px-3 py-2 text-sm">
              <span>
                {t(
                  "Approving the request from {company}. Submitting this form creates the company and marks the request approved.",
                  { company: approving.companyName },
                )}
              </span>
              <Button
                type="button"
                size="sm"
                variant="ghost"
                onClick={() => {
                  setApproving(null);
                  setForm(EMPTY);
                }}
              >
                {t("Cancel")}
              </Button>
            </div>
          ) : null}
          <form onSubmit={handleSubmit} className="grid gap-4 px-4 py-4 sm:grid-cols-2">
            <div className="space-y-1.5">
              <Label htmlFor="company-name">{t("Company name")}</Label>
              <Input
                id="company-name"
                required
                maxLength={120}
                placeholder="Acme Forex Ltd"
                {...field("name")}
              />
            </div>
            <div className="space-y-1.5">
              <Label htmlFor="company-slug">{t("Short name")}</Label>
              <Input
                id="company-slug"
                required
                maxLength={40}
                placeholder="acme-forex"
                pattern="[a-z0-9][a-z0-9\-]{1,38}[a-z0-9]"
                {...field("slug")}
              />
              <p className="text-xs text-muted-foreground">
                {t(
                  "Lowercase letters, digits and dashes. It identifies the company and cannot change later.",
                )}
              </p>
            </div>
            <div className="space-y-1.5">
              <Label htmlFor="admin-name">{t("Administrator's full name")}</Label>
              <Input id="admin-name" required maxLength={120} {...field("adminName")} />
            </div>
            <div className="space-y-1.5">
              <Label htmlFor="admin-email">{t("Administrator's email")}</Label>
              <Input
                id="admin-email"
                type="email"
                required
                maxLength={200}
                {...field("adminEmail")}
              />
            </div>
            <div className="flex items-end">
              <Button type="submit" disabled={create.isPending}>
                {create.isPending ? t("Creating…") : t("Create company")}
              </Button>
            </div>
          </form>
          <p className="px-4 pb-4 text-xs text-muted-foreground">
            {t(
              "No password is set here. After creating the company you get a one-time link to send to its administrator, who chooses their own password.",
            )}
          </p>
        </SectionCard>

        {setup ? (
          <SectionCard title={t("One-time setup link")}>
            <div className="space-y-3 px-4 py-4">
              <p className="text-sm">
                {t("Send this link to")} <span className="font-medium">{setup.email}</span>{" "}
                {t("for")} <span className="font-medium">{setup.companyName}</span>.{" "}
                {t("It opens the password screen once and expires; issue a new one if it is lost.")}
              </p>
              <div className="flex flex-col gap-2 sm:flex-row">
                <Input
                  readOnly
                  value={setup.link}
                  onFocus={(event) => event.currentTarget.select()}
                />
                <Button type="button" onClick={copySetupLink}>
                  {t("Copy link")}
                </Button>
              </div>
            </div>
          </SectionCard>
        ) : null}

        <SectionCard title={t("All companies")}>
          {companies.isPending ? (
            <p className="px-4 py-6 text-sm text-muted-foreground">{t("Loading companies…")}</p>
          ) : companies.isError ? (
            <p className="px-4 py-6 text-sm text-destructive">
              {t("Could not load companies")}: {companies.error.message}
            </p>
          ) : companies.data.length === 0 ? (
            <p className="px-4 py-6 text-sm text-muted-foreground">{t("No companies yet.")}</p>
          ) : (
            <DataTable<PlatformCompany>
              rows={companies.data}
              rowKey={(company) => company.id}
              columns={[
                {
                  header: "Company",
                  cell: (company) => (
                    <div className="leading-tight">
                      <div className="font-medium">{company.name}</div>
                      <div className="font-mono text-xs text-muted-foreground">{company.slug}</div>
                    </div>
                  ),
                },
                {
                  header: "Status",
                  cell: (company) => (
                    <Badge variant={company.active ? "default" : "outline"}>
                      {company.active ? "Active" : "Inactive"}
                    </Badge>
                  ),
                },
                { header: "Staff", cell: (company) => company.staffCount },
                { header: "Branches", cell: (company) => company.branchCount },
                {
                  header: "Created",
                  cell: (company) => new Date(company.createdAt).toLocaleDateString(),
                },
                {
                  header: "Actions",
                  cell: (company) => (
                    <div className="flex flex-wrap gap-2">
                      <Button
                        type="button"
                        size="sm"
                        variant="outline"
                        disabled={downloadExport.isPending}
                        onClick={() => downloadExport.mutate(company.id)}
                      >
                        {t("Export")}
                      </Button>
                      <Button
                        type="button"
                        size="sm"
                        variant="outline"
                        className="text-destructive"
                        disabled={purge.isPending}
                        onClick={() => requestPurge(company)}
                      >
                        {t("Delete")}
                      </Button>
                      <Button
                        type="button"
                        size="sm"
                        variant="outline"
                        disabled={recovery.isPending || !company.adminEmail}
                        title={
                          company.adminEmail
                            ? t("Create a one-time password link for this company's administrator")
                            : t("This company has no active administrator")
                        }
                        onClick={() => recovery.mutate(company)}
                      >
                        {t("Setup link")}
                      </Button>
                      <Button
                        type="button"
                        size="sm"
                        variant={company.active ? "outline" : "default"}
                        disabled={setActive.isPending}
                        onClick={() => {
                          if (
                            company.active &&
                            !window.confirm(
                              `Deactivate ${company.name}? Its staff will immediately lose access to its books and cannot post until it is reactivated.`,
                            )
                          ) {
                            return;
                          }
                          setActive.mutate({ companyId: company.id, active: !company.active });
                        }}
                      >
                        {company.active ? t("Deactivate") : t("Activate")}
                      </Button>
                    </div>
                  ),
                },
              ]}
            />
          )}
        </SectionCard>
      </div>
    </AppShell>
  );
}
