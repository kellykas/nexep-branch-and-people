import { useEffect, useState, type ChangeEvent, type FormEvent } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { t } from "@/domain/i18n";
import { resetPasswordSchema } from "@/domain/auth";
import { DataTable, SectionCard } from "@/components/shared";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { suggestCompanySlug } from "@/domain/companyApplications";
import type { CompanyApplication } from "@/services/company-applications.service";
import {
  createCompany,
  createCompanySetupLink,
  exportCompany,
  platformCompaniesQuery,
  purgeCompany,
  setCompanyActive,
  setCompanyPassword,
  type NewCompanyInput,
  type PlatformCompany,
} from "@/services/platform.service";
import { platformApplicationsQuery } from "@/services/company-applications.service";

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

interface CompaniesPanelProps {
  /** A subscription request the operator chose to approve from the Requests tab. */
  approval: CompanyApplication | null;
  onApprovalDone: () => void;
}

export function CompaniesPanel({ approval, onApprovalDone }: CompaniesPanelProps) {
  const companies = useQuery(platformCompaniesQuery);
  const applications = useQuery(platformApplicationsQuery);
  const pendingApplications = (applications.data ?? []).filter(
    (application) => application.status === "pending",
  );
  const queryClient = useQueryClient();
  const [form, setForm] = useState<NewCompanyInput>(EMPTY);
  const [setup, setSetup] = useState<SetupLinkState | null>(null);
  const [passwordTarget, setPasswordTarget] = useState<PlatformCompany | null>(null);
  const [newPassword, setNewPassword] = useState("");
  const [confirmNewPassword, setConfirmNewPassword] = useState("");
  const [passwordError, setPasswordError] = useState<string | null>(null);

  // Prefill the form from the request being approved.
  useEffect(() => {
    if (!approval) return;
    setSetup(null);
    setForm({
      name: approval.companyName,
      slug: suggestCompanySlug(approval.companyName),
      adminName: approval.contactName,
      adminEmail: approval.email,
    });
    document.getElementById("company-name")?.scrollIntoView({ behavior: "smooth", block: "center" });
  }, [approval]);

  const create = useMutation({
    mutationFn: (input: NewCompanyInput) => createCompany(input, approval?.id),
    onSuccess: async (result) => {
      setSetup({
        companyName: form.name,
        email: result.adminEmail,
        link: result.setupLink,
      });
      toast.success(
        approval
          ? "Company created and the subscription request approved. Share the one-time setup link with its administrator."
          : "Company created. Share the one-time setup link with its administrator.",
      );
      setForm(EMPTY);
      onApprovalDone();
      await Promise.all([
        queryClient.invalidateQueries({ queryKey: platformCompaniesQuery.queryKey }),
        queryClient.invalidateQueries({ queryKey: platformApplicationsQuery.queryKey }),
      ]);
    },
    onError: (error) => {
      toast.error(error instanceof Error ? error.message : "Could not create the company.");
    },
  });

  const approve = useMutation({
    mutationFn: (application: CompanyApplication) =>
      createCompany(
        {
          name: application.companyName,
          slug: suggestCompanySlug(application.companyName),
          adminName: application.contactName,
          adminEmail: application.email,
        },
        application.id,
      ),
    onSuccess: async (result, application) => {
      setSetup({
        companyName: application.companyName,
        email: result.adminEmail,
        link: result.setupLink,
      });
      toast.success("Company approved. Share the one-time setup link with its administrator.");
      await Promise.all([
        queryClient.invalidateQueries({ queryKey: platformCompaniesQuery.queryKey }),
        queryClient.invalidateQueries({ queryKey: platformApplicationsQuery.queryKey }),
      ]);
    },
    onError: (error) => {
      toast.error(error instanceof Error ? error.message : "Could not approve the company.");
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

  const savePassword = useMutation({
    mutationFn: ({ companyId, password }: { companyId: string; password: string }) =>
      setCompanyPassword(companyId, password),
    onSuccess: (result) => {
      toast.success(
        `Password updated for ${result.adminEmail}. Share it with the administrator; they can sign in at /portal now.`,
      );
      closePasswordDialog();
    },
    onError: (error) => {
      setPasswordError(error instanceof Error ? error.message : "Could not set the password.");
    },
  });

  function openPasswordDialog(company: PlatformCompany) {
    setPasswordTarget(company);
    setNewPassword("");
    setConfirmNewPassword("");
    setPasswordError(null);
  }

  function closePasswordDialog() {
    setPasswordTarget(null);
    setNewPassword("");
    setConfirmNewPassword("");
    setPasswordError(null);
  }

  function handleSetPassword(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!passwordTarget) return;
    const parsed = resetPasswordSchema.safeParse({
      password: newPassword,
      confirm: confirmNewPassword,
    });
    if (!parsed.success) {
      setPasswordError(t(parsed.error.issues[0]?.message ?? "Check your details and try again."));
      return;
    }
    setPasswordError(null);
    savePassword.mutate({ companyId: passwordTarget.id, password: parsed.data.password });
  }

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

  function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    create.mutate(form);
  }

  function field(key: keyof NewCompanyInput) {
    return {
      value: form[key],
      onChange: (event: ChangeEvent<HTMLInputElement>) =>
        setForm((current) => ({ ...current, [key]: event.target.value })),
    };
  }

  return (
    <div className="space-y-6">
      <SectionCard title={t("New company")}>
        {approval ? (
          <div className="mx-4 mt-4 flex flex-wrap items-center justify-between gap-3 rounded-xl border border-primary/30 bg-primary/5 px-3 py-2 text-sm">
            <span>
              {t(
                "Approving the request from {company}. Submitting this form creates the company and marks the request approved.",
                { company: approval.companyName },
              )}
            </span>
            <Button
              type="button"
              size="sm"
              variant="ghost"
              onClick={() => {
                onApprovalDone();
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
            <Input id="admin-email" type="email" required maxLength={200} {...field("adminEmail")} />
          </div>
          <div className="flex items-end">
            <Button type="submit" disabled={create.isPending}>
              {create.isPending ? t("Creating…") : t("Create company")}
            </Button>
          </div>
        </form>
        <p className="px-4 pb-4 text-xs text-muted-foreground">
          {t(
            "No password is set here. After creating the company you get a one-time link to send, or you can set a password for its administrator from the company row.",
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

      {pendingApplications.length > 0 ? (
        <SectionCard title={t("Pending approval")}>
          <DataTable<CompanyApplication>
            rows={pendingApplications}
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
                header: "Received",
                cell: (application) => new Date(application.createdAt).toLocaleDateString(),
              },
              {
                header: "Status",
                cell: () => <Badge variant="default">{t("Pending")}</Badge>,
              },
              {
                header: "Actions",
                cell: (application) => (
                  <Button
                    type="button"
                    size="sm"
                    disabled={approve.isPending}
                    onClick={() => approve.mutate(application)}
                  >
                    {t("Approve")}
                  </Button>
                ),
              },
            ]}
          />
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
                      disabled={!company.adminEmail}
                      title={
                        company.adminEmail
                          ? t("Set a new password for this company's administrator")
                          : t("This company has no active administrator")
                      }
                      onClick={() => openPasswordDialog(company)}
                    >
                      {t("Set password")}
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

      <Dialog
        open={passwordTarget !== null}
        onOpenChange={(open) => {
          if (!open) closePasswordDialog();
        }}
      >
        <DialogContent>
          <DialogHeader>
            <DialogTitle>{t("Set a new password")}</DialogTitle>
            <DialogDescription>
              {t(
                "Enter a new password for {email}, the administrator of {company}. Share it with them so they can sign in at /portal.",
                {
                  email: passwordTarget?.adminEmail ?? "",
                  company: passwordTarget?.name ?? "",
                },
              )}
            </DialogDescription>
          </DialogHeader>
          <form className="space-y-4" onSubmit={handleSetPassword}>
            {passwordError && (
              <div
                role="alert"
                className="rounded-xl border border-destructive/40 bg-destructive/10 px-3 py-2 text-sm text-destructive"
              >
                {passwordError}
              </div>
            )}
            <div className="space-y-1.5">
              <Label htmlFor="company-admin-password" className="text-xs font-medium">
                {t("New password")}
              </Label>
              <Input
                id="company-admin-password"
                type="password"
                autoComplete="new-password"
                autoCapitalize="none"
                autoCorrect="off"
                spellCheck={false}
                minLength={8}
                maxLength={72}
                value={newPassword}
                onChange={(event) => setNewPassword(event.target.value)}
                required
                className="h-12 rounded-xl border-border/80 bg-background/60 text-sm"
              />
            </div>
            <div className="space-y-1.5">
              <Label htmlFor="company-admin-password-confirm" className="text-xs font-medium">
                {t("Confirm new password")}
              </Label>
              <Input
                id="company-admin-password-confirm"
                type="password"
                autoComplete="new-password"
                autoCapitalize="none"
                autoCorrect="off"
                spellCheck={false}
                minLength={8}
                maxLength={72}
                value={confirmNewPassword}
                onChange={(event) => setConfirmNewPassword(event.target.value)}
                required
                className="h-12 rounded-xl border-border/80 bg-background/60 text-sm"
              />
            </div>
            <DialogFooter className="gap-2">
              <Button
                type="button"
                variant="outline"
                disabled={savePassword.isPending}
                onClick={closePasswordDialog}
              >
                {t("Cancel")}
              </Button>
              <Button type="submit" disabled={savePassword.isPending}>
                {savePassword.isPending ? t("Saving…") : t("Save password")}
              </Button>
            </DialogFooter>
          </form>
        </DialogContent>
      </Dialog>
    </div>
  );
}
