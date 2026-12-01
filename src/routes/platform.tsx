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
import {
  createCompany,
  platformCompaniesQuery,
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
  password: "",
};

function Platform() {
  const { viewer } = useSession();
  const allowed = viewer?.platformStaff === true;
  const companies = useQuery({ ...platformCompaniesQuery, enabled: allowed });
  const queryClient = useQueryClient();
  const [form, setForm] = useState<NewCompanyInput>(EMPTY);

  const create = useMutation({
    mutationFn: (input: NewCompanyInput) => createCompany(input),
    onSuccess: async (result) => {
      toast.success(`Company created. ${result.adminEmail} can now sign in.`);
      setForm(EMPTY);
      await queryClient.invalidateQueries({ queryKey: platformCompaniesQuery.queryKey });
    },
    onError: (error) => {
      toast.error(error instanceof Error ? error.message : "Could not create the company.");
    },
  });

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
      />

      <div className="space-y-6">
        <SectionCard title={t("New company")}>
          <form onSubmit={handleSubmit} className="grid gap-4 px-4 py-4 sm:grid-cols-2">
            <div className="space-y-1.5">
              <Label htmlFor="company-name">{t("Company name")}</Label>
              <Input id="company-name" required maxLength={120} placeholder="Acme Forex Ltd" {...field("name")} />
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
                {t("Lowercase letters, digits and dashes. It identifies the company and cannot change later.")}
              </p>
            </div>
            <div className="space-y-1.5">
              <Label htmlFor="admin-name">{t("Administrator's full name")}</Label>
              <Input id="admin-name" required maxLength={120} {...field("adminName")} />
            </div>
            <div className="space-y-1.5">
              <Label htmlFor="admin-email">{t("Administrator's email")}</Label>
              <Input id="admin-email" type="email" required maxLength={200} {...field("adminEmail")} />
            </div>
            <div className="space-y-1.5">
              <Label htmlFor="admin-password">{t("First password")}</Label>
              <Input
                id="admin-password"
                type="password"
                required
                minLength={8}
                autoComplete="new-password"
                {...field("password")}
              />
              <p className="text-xs text-muted-foreground">
                {t("At least 8 characters. Share it with the administrator; they can change it after signing in.")}
              </p>
            </div>
            <div className="flex items-end">
              <Button type="submit" disabled={create.isPending}>
                {create.isPending ? t("Creating…") : t("Create company")}
              </Button>
            </div>
          </form>
        </SectionCard>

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
