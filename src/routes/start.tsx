import { useState, type FormEvent } from "react";
import { createFileRoute, Link } from "@tanstack/react-router";
import { useMutation } from "@tanstack/react-query";
import { ArrowLeft, CheckCircle2, ShieldCheck } from "lucide-react";

import { BrandMark } from "@/components/auth/BrandMark";
import { LanguageToggle } from "@/components/layout/LanguageToggle";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  EMPTY_COMPANY_APPLICATION,
  MAX_MESSAGE_LENGTH,
  TEAM_SIZES,
  normalizeCompanyApplication,
  validateCompanyApplication,
  type NewCompanyApplicationInput,
} from "@/domain/companyApplications";
import { useBranding } from "@/hooks/use-branding";
import { useLanguage } from "@/hooks/use-language";
import { submitCompanyApplication } from "@/services/company-applications.service";

/**
 * Public application page for a business that wants its own portal. Like the
 * service request pages it sits outside AppShell: the person applying has no
 * account yet, so nothing here may redirect them to a sign-in screen.
 */
export const Route = createFileRoute("/start")({
  head: () => ({
    meta: [
      { title: "Start your company — FinDesk" },
      {
        name: "description",
        content:
          "Apply for your own FinDesk portal: your brand, your employees, your books, and nobody else's data.",
      },
      { property: "og:title", content: "Start your company — FinDesk" },
      {
        property: "og:description",
        content: "Apply for your own isolated company portal on FinDesk.",
      },
    ],
  }),
  component: StartCompanyPage,
});

function StartCompanyPage() {
  const { t } = useLanguage();
  const { appName } = useBranding();
  const [form, setForm] = useState<NewCompanyApplicationInput>(EMPTY_COMPANY_APPLICATION);
  const [error, setError] = useState<string | null>(null);
  const [sentTo, setSentTo] = useState<string | null>(null);

  const submit = useMutation({
    mutationFn: () => submitCompanyApplication(form),
    onSuccess: () => {
      setSentTo(form.email.trim().toLowerCase());
      setForm(EMPTY_COMPANY_APPLICATION);
    },
    onError: (caught: Error) => setError(caught.message),
  });

  function send(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const clean = normalizeCompanyApplication(form);
    const invalid = validateCompanyApplication(clean);
    setError(invalid);
    setForm(clean);
    if (!invalid) submit.mutate();
  }

  function field(key: keyof NewCompanyApplicationInput) {
    return {
      value: form[key],
      onChange: (event: React.ChangeEvent<HTMLInputElement | HTMLTextAreaElement>) =>
        setForm((current) => ({ ...current, [key]: event.target.value })),
    };
  }

  return (
    <div className="flex min-h-dvh flex-col bg-background">
      <header className="border-b border-border/70 bg-card/60">
        <div className="mx-auto flex w-full max-w-3xl items-center justify-between gap-3 px-4 py-4 sm:px-6">
          <Link to="/start" className="flex items-center gap-2.5">
            <BrandMark />
            <span className="text-base font-semibold tracking-tight">{appName}</span>
          </Link>
          <LanguageToggle />
        </div>
      </header>

      <main className="mx-auto w-full max-w-3xl flex-1 px-4 py-8 sm:px-6">
        {sentTo ? (
          <div className="mx-auto max-w-xl rounded-2xl border border-border/70 bg-card p-6 text-center shadow-sm sm:p-8">
            <CheckCircle2 className="mx-auto h-10 w-10 text-primary" aria-hidden />
            <h1 className="mt-4 text-2xl font-semibold tracking-tight">
              {t("Your request is in")}
            </h1>
            <p className="mt-3 text-sm text-muted-foreground">
              {t(
                "We will review it and reply to {email}. Once it is approved, you receive a one-time link to set your password and open your company's portal.",
                { email: sentTo },
              )}
            </p>
            <Button asChild variant="outline" className="mt-6">
              <Link to="/request">
                <ArrowLeft className="mr-2 h-4 w-4" aria-hidden />
                {t("Back to customer service")}
              </Link>
            </Button>
          </div>
        ) : (
          <div className="space-y-6">
            <div>
              <p className="text-[11px] font-semibold uppercase tracking-[0.14em] text-primary">
                {t("For businesses")}
              </p>
              <h1 className="mt-2 text-2xl font-semibold tracking-tight sm:text-3xl">
                {t("Start your company")}
              </h1>
              <p className="mt-2 max-w-xl text-sm text-muted-foreground">
                {t(
                  "Apply for your own portal. When it is approved you brand it, add your employees, and run your finance — your books stay separate from every other company on the platform.",
                )}
              </p>
            </div>

            <div className="grid gap-5 lg:grid-cols-[minmax(0,1fr)_260px]">
              <div className="rounded-2xl border border-border/70 bg-card p-5 sm:p-6">
                <form className="space-y-4" onSubmit={send}>
                  {error && (
                    <div
                      role="alert"
                      className="rounded-xl border border-destructive/40 bg-destructive/10 px-3 py-2 text-sm text-destructive"
                    >
                      {error}
                    </div>
                  )}

                  <div className="space-y-1.5">
                    <Label htmlFor="apply-company">{t("Company name")}</Label>
                    <Input id="apply-company" autoComplete="organization" {...field("companyName")} />
                  </div>

                  <div className="grid gap-4 sm:grid-cols-2">
                    <div className="space-y-1.5">
                      <Label htmlFor="apply-contact">{t("Your name")}</Label>
                      <Input id="apply-contact" autoComplete="name" {...field("contactName")} />
                    </div>
                    <div className="space-y-1.5">
                      <Label htmlFor="apply-phone">{t("Phone (optional)")}</Label>
                      <Input
                        id="apply-phone"
                        type="tel"
                        autoComplete="tel"
                        placeholder="+256 700 000 000"
                        {...field("phone")}
                      />
                    </div>
                  </div>

                  <div className="space-y-1.5">
                    <Label htmlFor="apply-email">{t("Work email")}</Label>
                    <Input
                      id="apply-email"
                      type="email"
                      autoComplete="email"
                      placeholder="you@company.com"
                      {...field("email")}
                    />
                  </div>

                  <div className="space-y-1.5">
                    <Label htmlFor="apply-size">{t("Team size")}</Label>
                    <Select
                      value={form.staffCount}
                      onValueChange={(value) =>
                        setForm((current) => ({ ...current, staffCount: value }))
                      }
                    >
                      <SelectTrigger id="apply-size">
                        <SelectValue />
                      </SelectTrigger>
                      <SelectContent>
                        {TEAM_SIZES.map((size) => (
                          <SelectItem key={size} value={size}>
                            {size}
                          </SelectItem>
                        ))}
                      </SelectContent>
                    </Select>
                  </div>

                  <div className="space-y-1.5">
                    <Label htmlFor="apply-message">{t("What does your company do?")}</Label>
                    <Textarea
                      id="apply-message"
                      rows={4}
                      maxLength={MAX_MESSAGE_LENGTH}
                      placeholder={t("Branches, services, anything we should know.")}
                      {...field("message")}
                    />
                  </div>

                  <Button type="submit" className="w-full sm:w-auto" disabled={submit.isPending}>
                    {submit.isPending ? t("Sending…") : t("Send request")}
                  </Button>

                  <p className="text-xs text-muted-foreground">
                    {t(
                      "Approval is done by the platform team. We never ask for your password here.",
                    )}
                  </p>
                </form>
              </div>

              <aside className="space-y-4">
                <div className="rounded-2xl border border-border/70 bg-muted/30 p-4">
                  <ShieldCheck className="h-5 w-5 text-primary" aria-hidden />
                  <h2 className="mt-2 text-sm font-semibold">{t("Your own company, only")}</h2>
                  <p className="mt-1 text-xs text-muted-foreground">
                    {t(
                      "Every company keeps its own employees, branches, branding and books. The database refuses access across companies, so no one can read another company's data — not even by mistake.",
                    )}
                  </p>
                </div>
                <div className="rounded-2xl border border-border/70 p-4">
                  <h2 className="text-sm font-semibold">{t("Already have a portal?")}</h2>
                  <p className="mt-1 text-xs text-muted-foreground">
                    {t("Sign in with the account your administrator gave you.")}
                  </p>
                  <Button asChild size="sm" variant="outline" className="mt-3">
                    <Link to="/staff-portal">{t("Sign in")}</Link>
                  </Button>
                </div>
              </aside>
            </div>
          </div>
        )}
      </main>

      <footer className="border-t border-border/70 px-4 py-4 text-center text-xs text-muted-foreground">
        {t("We review applications during working hours.")}
      </footer>
    </div>
  );
}
