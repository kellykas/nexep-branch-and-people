import { useMemo, useState } from "react";
import { createFileRoute } from "@tanstack/react-router";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { AppShell } from "@/components/layout/AppShell";
import { FundFloatDialog, type FundFloatValues } from "@/components/mobile-money/FundFloatDialog";
import { PublishRateDialog } from "@/components/forex/PublishRateDialog";
import { t } from "@/domain/i18n";
import { AccessDenied, DataTable, PageHeader, SectionCard, StatCard } from "@/components/shared";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { BASE_CURRENCY, PRINCIPAL_CURRENCY, compareCurrencies, getCurrency } from "@/domain/currency";
import { foreignValueOfUgx, type FxRateInput } from "@/domain/forex";
import { formatMoney, type Money } from "@/domain/money";
import { can } from "@/domain/access";
import { activeCurrencies, activeNetworks } from "@/domain/referenceData";
import { useSession } from "@/hooks/use-session";
import { accountBalancesQuery } from "@/services/ledger.service";
import { fxRatesQuery, latestRates, setFxRate } from "@/services/forex.service";
import { fundMomoFloat } from "@/services/momoFloat.service";
import {
  fxCurrenciesQuery,
  momoNetworkFloatsQuery,
  momoNetworksQuery,
} from "@/services/referenceData.service";
import { branchesQuery } from "@/services/staff.service";
import {
  CASH_KIND_LABELS,
  cashQuery,
  type CashBranch,
  type CashPosition,
  type CashPosting,
  type CashSnapshot,
} from "@/services/cash.service";

export const Route = createFileRoute("/cash")({
  head: () => ({
    meta: [
      { title: "Cash & Float — FinDesk" },
      { name: "description", content: "Tills, safes, mobile money float and reconciliation." },
      { property: "og:title", content: "Cash & Float — FinDesk" },
      {
        property: "og:description",
        content: "Tills, safes, mobile money float and reconciliation.",
      },
    ],
  }),
  component: Cash,
});

function Cash() {
  const { viewer } = useSession();
  const allowed = Boolean(viewer && can(viewer.roles, "cash.manage"));
  // Putting money into a network float is an owner decision, like giving float.
  const canAllocate = Boolean(viewer && can(viewer.roles, "floats.allocate"));
  const snapshot = useQuery({ ...cashQuery, enabled: allowed });
  const networks = useQuery({ ...momoNetworksQuery, enabled: canAllocate });
  const branches = useQuery({ ...branchesQuery, enabled: canAllocate });
  const fxRates = useQuery({ ...fxRatesQuery, enabled: canAllocate });
  const canPublishRates = Boolean(viewer && can(viewer.roles, "currencies.manage"));
  const fxCurrencies = useQuery({ ...fxCurrenciesQuery, enabled: canAllocate || canPublishRates });
  const networkFloats = useQuery({ ...momoNetworkFloatsQuery, enabled: canAllocate });
  const balances = useQuery({ ...accountBalancesQuery, enabled: canAllocate });
  const queryClient = useQueryClient();
  const [fundForm, setFundForm] = useState(false);
  const [rateOpen, setRateOpen] = useState(false);
  const [rateCurrency, setRateCurrency] = useState<string | undefined>(undefined);

  const networkOptions = useMemo(
    () =>
      activeNetworks(networks.data ?? []).map((network) => ({
        code: network.code,
        name: network.name,
      })),
    [networks.data],
  );
  const branchOptions = useMemo(
    () =>
      (branches.data ?? []).map((branch) => ({
        id: branch.id,
        code: branch.code,
        name: branch.name,
      })),
    [branches.data],
  );
  // USD is the principal float currency, so it leads the list.
  const currencyOptions = useMemo(() => {
    const names = new Map<string, string>([
      [PRINCIPAL_CURRENCY, getCurrency(PRINCIPAL_CURRENCY).name],
      [BASE_CURRENCY, getCurrency(BASE_CURRENCY).name],
      ...activeCurrencies(fxCurrencies.data ?? []).map(
        (currency) => [currency.code, currency.name] as const,
      ),
    ]);
    return [...names.entries()]
      .sort(([a], [b]) => compareCurrencies(a, b))
      .map(([code, name]) => ({ code, name }));
  }, [fxCurrencies.data]);
  const buyRateByCurrency = useMemo(() => {
    const rates = new Map<string, string>();
    for (const rate of latestRates(fxRates.data ?? [])) rates.set(rate.currency, rate.buyRate);
    return rates;
  }, [fxRates.data]);
  // Float balances keyed by network, float type and currency. The ledger is in
  // the base currency, so a foreign float is shown back in its own currency at today's rate.
  const floatBalances = useMemo(() => {
    const balancesByCode = new Map(
      (balances.data ?? []).map((account) => [account.code, account.balance]),
    );
    const byPair = new Map<string, Money>();
    const add = (
      network: string,
      accountCode: string,
      floatType: "mobile_money" | "cash",
      currency: string,
    ) => {
      const ledger = balancesByCode.get(accountCode);
      if (!ledger) return;
      const rate = buyRateByCurrency.get(currency);
      const shown =
        currency === BASE_CURRENCY || !rate
          ? ledger
          : (foreignValueOfUgx(ledger, rate, currency) ?? ledger);
      byPair.set(`${network}:${floatType}:${currency}`, shown);
    };
    const floats = networkFloats.data ?? [];
    if (floats.length > 0) {
      for (const float of floats) {
        add(float.network, float.floatAccountCode, float.floatType, float.currency);
      }
    } else {
      for (const network of networks.data ?? []) {
        add(network.code, network.floatAccountCode, "mobile_money", BASE_CURRENCY);
      }
    }
    return byPair;
  }, [balances.data, networks.data, networkFloats.data, buyRateByCurrency]);

  const fundFloat = useMutation({
    mutationFn: (values: FundFloatValues) =>
      fundMomoFloat({ ...values, idempotencyKey: crypto.randomUUID() }),
    onSuccess: () => {
      toast.success("Float added and posted to the ledger.");
      void queryClient.invalidateQueries({ queryKey: ["cash"] });
      void queryClient.invalidateQueries({ queryKey: ["momo"] });
      void queryClient.invalidateQueries({ queryKey: ["ledger"] });
      setFundForm(false);
    },
    onError: (error: Error) => toast.error(error.message),
  });

  const publishRate = useMutation({
    mutationFn: (values: FxRateInput) => setFxRate(values),
    onSuccess: () => {
      toast.success("Rate published.");
      setRateOpen(false);
      void queryClient.invalidateQueries({ queryKey: ["forex"] });
      void queryClient.invalidateQueries({ queryKey: ["reference"] });
    },
    onError: (error: Error) => toast.error(error.message),
  });

  if (!allowed) {
    return (
      <AppShell>
        <PageHeader
          title={t("Cash & Float")}
          description={t("Tills, safes, mobile money float and reconciliation.")}
        />
        <AccessDenied
          title="This module is restricted"
          description="Cash and float management is available to staff with cash management permissions. Ask a super admin or the company owner to review your roles."
        />
      </AppShell>
    );
  }

  const snap: CashSnapshot | undefined = snapshot.data;
  const loading = snapshot.isPending;
  const hasData = snap?.hasData ?? false;

  return (
    <AppShell>
      <PageHeader
        title={t("Cash & Float")}
        description={t("Tills, safes, mobile money float and reconciliation.")}
        actions={
          <div className="flex flex-wrap items-center gap-2">
            {canAllocate && (
              <Button size="sm" onClick={() => setFundForm(true)}>
                Add float
              </Button>
            )}
            <Button
              variant="outline"
              size="sm"
              onClick={() => void snapshot.refetch()}
              disabled={snapshot.isFetching}
            >
              {snapshot.isFetching ? "Refreshing…" : "Refresh"}
            </Button>
          </div>
        }
      />

      {loading && <p className="mb-6 text-sm text-muted-foreground">Loading cash position…</p>}

      {snapshot.isError && (
        <div className="m-4 rounded-md border border-destructive/20 bg-destructive/10 p-4 text-sm">
          <p className="text-destructive font-medium">
            Could not load cash position: {snapshot.error.message}
          </p>
        </div>
      )}

      {!loading && snap && (
        <>
          <div className="mb-6 grid grid-cols-2 gap-3 lg:grid-cols-3">
            <StatCard
              label="Physical cash"
              value={formatMoney(snap.totals.physical)}
              hint="Notes and coins on hand"
            />
            <StatCard label="Bank" value={formatMoney(snap.totals.bank)} hint="Bank account" />
            <StatCard
              label="Mobile money float"
              value={formatMoney(snap.totals.float)}
              hint="Money in every mobile money network"
            />
            <StatCard
              label="Cash float"
              value={formatMoney(snap.totals.cashFloat)}
              hint="Cash held against a network"
            />
            <StatCard
              label="Staff advances"
              value={formatMoney(snap.totals.imprest)}
              hint="Money held by tellers"
            />
            <StatCard
              label="Total position"
              value={formatMoney(snap.totals.total)}
              hint="All cash & float"
            />
          </div>

          <SectionCard title={t("Cash positions")}>
            <p className="text-xs text-muted-foreground mb-2">
              Full ledger balance per cash and float account, with the change from the latest
              postings.
            </p>
            <div className="divide-y">
              {snap.positions.map((position) => (
                <CashPositionRow key={position.code} position={position} />
              ))}
            </div>
          </SectionCard>

          <div className="mt-6 grid grid-cols-2 gap-3">
            <SectionCard title={t("Branch net movement")}>
              <p className="text-xs text-muted-foreground mb-2">
                Net change on cash and float accounts per branch, from recent postings.
              </p>
              <div className="divide-y">
                {snap.branches.map((branch) => (
                  <BranchRow key={branch.branch} branch={branch} />
                ))}
              </div>
            </SectionCard>
            <SectionCard title={t("Recent cash postings")}>
              <p className="text-xs text-muted-foreground mb-2">
                Latest individual postings that touched cash or float accounts.
              </p>
              <div className="divide-y">
                {snap.recent.slice(0, 12).map((posting, index) => (
                  <PostingRow key={index} posting={posting} />
                ))}
              </div>
            </SectionCard>
          </div>
        </>
      )}

      <div className="mt-4 text-xs text-muted-foreground">
        Every figure above is derived from posted journal entries, so it always agrees with the
        ledger. An empty ledger shows zeros here.
      </div>

      {fundForm && (
        <FundFloatDialog
          hidden={rateOpen}
          networks={networkOptions}
          currencies={currencyOptions}
          branches={branchOptions}
          open
          saving={fundFloat.isPending}
          balance={(network, floatType, currency) =>
            floatBalances.get(`${network}:${floatType}:${currency}`) ?? null
          }
          hasRate={(currency) => buyRateByCurrency.has(currency)}
          onPublishRate={
            canPublishRates
              ? (currency) => {
                  setRateCurrency(currency);
                  setRateOpen(true);
                }
              : undefined
          }
          onOpenChange={setFundForm}
          onSave={(values) => fundFloat.mutate(values)}
        />
      )}

      {fundForm && canPublishRates && rateOpen && (
        <PublishRateDialog
          currencies={activeCurrencies(fxCurrencies.data ?? [])
            .filter((c) => c.code !== BASE_CURRENCY)
            .sort((a, b) => compareCurrencies(a.code, b.code))}
          defaultCurrency={rateCurrency}
          open={rateOpen}
          saving={publishRate.isPending}
          onOpenChange={setRateOpen}
          onSave={(values) => publishRate.mutate(values)}
        />
      )}
    </AppShell>
  );
}

function CashPositionRow({ position }: { position: CashPosition }) {
  const movementText =
    position.movement.minor === 0n
      ? "No recent movement"
      : `Movement ${formatMoney(position.movement)} (${position.movement.minor > 0n ? "in" : "out"})`;
  return (
    <div className="flex justify-between border-t px-4 py-2.5 text-sm">
      <div className="flex gap-x-2">
        <span className="tabular font-medium">{position.code}</span>
        <span className="truncate">{position.name}</span>
        <Badge variant="outline" className="text-[10px]">
          {CASH_KIND_LABELS[position.kind]}
        </Badge>
      </div>
      <div className="tabular text-right">
        <div className="tabular font-medium">{formatMoney(position.balance)}</div>
        <div className="text-xs text-muted-foreground">{movementText}</div>
      </div>
    </div>
  );
}

function BranchRow({ branch }: { branch: CashBranch }) {
  return (
    <div className="flex justify-between border-t px-4 py-2.5 text-sm">
      <div>{branch.branch}</div>
      <div className="tabular text-right">
        <div>{branch.postings} postings</div>
        <div className="tabular font-medium">
          {formatMoney(branch.net)} ({branch.net.minor >= 0n ? "in" : "out"})
        </div>
      </div>
    </div>
  );
}

function PostingRow({ posting }: { posting: CashPosting }) {
  const netClass = posting.net.minor >= 0n ? "text-foreground" : "text-destructive";
  return (
    <div className="flex justify-between border-t px-4 py-2.5 text-sm gap-x-3">
      <div className="min-w-0 flex-1">
        <div className="font-medium">{posting.reference}</div>
        <div className="text-xs text-muted-foreground">
          {posting.account} · {posting.branch}
        </div>
        <div className="text-xs text-muted-foreground">
          {new Date(posting.date).toLocaleDateString("en-GB", {
            day: "2-digit",
            month: "short",
            year: "numeric",
          })}
        </div>
        <div className="text-xs">{posting.description}</div>
      </div>
      <div className={`tabular font-medium text-right ${netClass}`}>{formatMoney(posting.net)}</div>
    </div>
  );
}
