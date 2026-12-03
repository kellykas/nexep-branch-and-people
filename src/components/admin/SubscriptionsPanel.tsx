import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { t } from "@/domain/i18n";
import { DataTable, SectionCard } from "@/components/shared";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  MAX_SUBSCRIPTION_NOTE_LENGTH,
  PLAN_LABELS,
  STATUS_LABELS,
  SUBSCRIPTION_PLANS,
  SUBSCRIPTION_STATUSES,
  isSubscriptionAttention,
  isSubscriptionPlan,
  isSubscriptionStatus,
  type SubscriptionPlan,
  type SubscriptionStatus,
} from "@/domain/subscriptions";
import {
  platformCompaniesQuery,
  platformSubscriptionsQuery,
  setCompanySubscription,
  type CompanySubscriptionRecord,
  type PlatformCompany,
} from "@/services/platform.service";

const DEFAULT_PLAN: SubscriptionPlan = "trial";
const DEFAULT_STATUS: SubscriptionStatus = "trialing";

interface Draft {
  plan: SubscriptionPlan;
  status: SubscriptionStatus;
  note: string;
}

/** Plan and status per company. Changes are set here by platform staff only. */
export function SubscriptionsPanel() {
  const companies = useQuery(platformCompaniesQuery);
  const subscriptions = useQuery(platformSubscriptionsQuery);
  const queryClient = useQueryClient();
  const [drafts, setDrafts] = useState<Record<string, Draft>>({});

  const subscriptionByCompany = new Map<string, CompanySubscriptionRecord>(
    (subscriptions.data ?? []).map((record) => [record.companyId, record]),
  );

  const save = useMutation({
    mutationFn: ({ companyId, draft }: { companyId: string; draft: Draft }) =>
      setCompanySubscription({
        companyId,
        plan: draft.plan,
        status: draft.status,
        note: draft.note.trim(),
      }),
    onSuccess: async (_saved, variables) => {
      setDrafts((current) => {
        const next = { ...current };
        delete next[variables.companyId];
        return next;
      });
      toast.success("Subscription saved and recorded in the activity log.");
      await queryClient.invalidateQueries({ queryKey: platformSubscriptionsQuery.queryKey });
      await queryClient.invalidateQueries({ queryKey: ["platform", "activity"] });
    },
    onError: (error) => {
      toast.error(error instanceof Error ? error.message : "Could not save the subscription.");
    },
  });

  function currentDraft(company: PlatformCompany): Draft {
    const existing = drafts[company.id];
    if (existing) return existing;
    const record = subscriptionByCompany.get(company.id);
    return {
      plan: isSubscriptionPlan(record?.plan) ? record.plan : DEFAULT_PLAN,
      status: isSubscriptionStatus(record?.status) ? record.status : DEFAULT_STATUS,
      note: record?.note ?? "",
    };
  }

  function updateDraft(company: PlatformCompany, patch: Partial<Draft>) {
    setDrafts((current) => ({
      ...current,
      [company.id]: { ...currentDraft(company), ...patch },
    }));
  }

  function commit(company: PlatformCompany) {
    const draft = currentDraft(company);
    if (draft.note.length > MAX_SUBSCRIPTION_NOTE_LENGTH) {
      toast.error(`Keep the note under ${MAX_SUBSCRIPTION_NOTE_LENGTH} characters.`);
      return;
    }
    save.mutate({ companyId: company.id, draft });
  }

  if (companies.isPending || subscriptions.isPending) {
    return <p className="px-4 py-6 text-sm text-muted-foreground">{t("Loading subscriptions…")}</p>;
  }
  if (companies.isError || subscriptions.isError) {
    const message = (companies.error ?? subscriptions.error)?.message ?? "";
    return (
      <p className="px-4 py-6 text-sm text-destructive">
        {t("Could not load subscriptions")}: {message}
      </p>
    );
  }

  return (
    <SectionCard title={t("Company subscriptions")}>
      <p className="px-4 pt-4 text-xs text-muted-foreground">
        {t(
          "Plan and status are records you set; nothing is billed here. Every change is written to the activity log with its previous value.",
        )}
      </p>
      {companies.data.length === 0 ? (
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
              header: "Current",
              cell: (company) => {
                const record = subscriptionByCompany.get(company.id);
                if (!record) return <span className="text-xs text-muted-foreground">{t("Not set")}</span>;
                const status = isSubscriptionStatus(record.status) ? record.status : null;
                return (
                  <div className="flex flex-wrap items-center gap-2">
                    <span>{isSubscriptionPlan(record.plan) ? PLAN_LABELS[record.plan] : record.plan}</span>
                    {status ? (
                      <Badge variant={isSubscriptionAttention(status) ? "destructive" : "secondary"}>
                        {STATUS_LABELS[status]}
                      </Badge>
                    ) : null}
                  </div>
                );
              },
            },
            {
              header: "Change",
              cell: (company) => {
                const draft = currentDraft(company);
                return (
                  <div className="grid min-w-[280px] gap-2">
                    <div className="grid grid-cols-2 gap-2">
                      <div className="space-y-1">
                        <Label className="text-xs">{t("Plan")}</Label>
                        <Select
                          value={draft.plan}
                          onValueChange={(value) =>
                            updateDraft(company, { plan: value as SubscriptionPlan })
                          }
                        >
                          <SelectTrigger aria-label={t("Plan")}>
                            <SelectValue />
                          </SelectTrigger>
                          <SelectContent>
                            {SUBSCRIPTION_PLANS.map((plan) => (
                              <SelectItem key={plan} value={plan}>
                                {PLAN_LABELS[plan]}
                              </SelectItem>
                            ))}
                          </SelectContent>
                        </Select>
                      </div>
                      <div className="space-y-1">
                        <Label className="text-xs">{t("Status")}</Label>
                        <Select
                          value={draft.status}
                          onValueChange={(value) =>
                            updateDraft(company, { status: value as SubscriptionStatus })
                          }
                        >
                          <SelectTrigger aria-label={t("Status")}>
                            <SelectValue />
                          </SelectTrigger>
                          <SelectContent>
                            {SUBSCRIPTION_STATUSES.map((status) => (
                              <SelectItem key={status} value={status}>
                                {STATUS_LABELS[status]}
                              </SelectItem>
                            ))}
                          </SelectContent>
                        </Select>
                      </div>
                    </div>
                    <Input
                      aria-label={t("Note")}
                      placeholder={t("Reason for the change (optional)")}
                      maxLength={MAX_SUBSCRIPTION_NOTE_LENGTH}
                      value={draft.note}
                      onChange={(event) => updateDraft(company, { note: event.target.value })}
                    />
                    <div>
                      <Button
                        type="button"
                        size="sm"
                        disabled={save.isPending}
                        onClick={() => commit(company)}
                      >
                        {t("Save subscription")}
                      </Button>
                    </div>
                  </div>
                );
              },
            },
          ]}
        />
      )}
    </SectionCard>
  );
}
