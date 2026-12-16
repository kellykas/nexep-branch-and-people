import { useMemo, useState } from "react";
import { createFileRoute } from "@tanstack/react-router";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { AppShell } from "@/components/layout/AppShell";
import { t } from "@/domain/i18n";
import {
  MomoDialog,
  type MomoFormValues,
  type PayoutCurrencyOption,
} from "@/components/mobile-money/MomoDialog";
import { MomoSplitDialog } from "@/components/mobile-money/MomoSplitDialog";
import {
  CancelPendingDialog,
  HoldWithdrawalDialog,
} from "@/components/mobile-money/MomoPendingDialogs";
import {
  MomoReceiptDialog,
  type MomoReceiptData,
} from "@/components/mobile-money/MomoReceiptDialog";
import { MomoNetworkDialog } from "@/components/mobile-money/MomoNetworkDialog";
import { FundFloatDialog, type FundFloatValues } from "@/components/mobile-money/FundFloatDialog";
import { StaffFloatDialog } from "@/components/mobile-money/StaffFloatDialog";
import { PublishRateDialog } from "@/components/forex/PublishRateDialog";
import { ReverseMomoDialog } from "@/components/mobile-money/ReverseMomoDialog";
import {
  AccessDenied,
  DataTable,
  PageHeader,
  SectionCard,
  SetupNotice,
  StatCard,
} from "@/components/shared";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { formatMoney, money, parseMoney, toDecimalString, type Money } from "@/domain/money";
import {
  BASE_CURRENCY,
  PRINCIPAL_CURRENCY,
  compareCurrencies,
  getCurrency,
} from "@/domain/currency";
import { foreignValueOfUgx, formatRate, ugxValueOfForeign, type FxRateInput } from "@/domain/forex";
import { parseLedgerAmount } from "@/domain/ledger";
import {
  MOMO_TYPE_LABELS,
  momoCashMovement,
  momoForeignAmounts,
  momoNetworkLabel,
  momoPayoutAmount,
} from "@/domain/momo";
import { isSetupMissing } from "@/domain/referenceDataMessages";
import {
  activeCurrencies,
  activeNetworks,
  type MomoNetworkForm,
  type MomoNetworkRecord,
} from "@/domain/referenceData";
import { can } from "@/domain/access";
import { useSession } from "@/hooks/use-session";
import {
  cancelPendingMomoWithdrawal,
  collectPendingMomoWithdrawal,
  correctMomo,
  createPendingMomoWithdrawal,
  momoErrorMessage,
  momoQuery,
  pendingMomoQuery,
  recordMomo,
  recordMomoSplit,
  reverseMomo,
  type CreatePendingMomoInput,
  type MomoRecord,
  type PendingMomoWithdrawal,
  type RecordMomoSplitInput,
} from "@/services/momo.service";
import {
  deleteMomoNetwork,
  momoNetworksQuery,
  saveMomoNetwork,
} from "@/services/referenceData.service";
import { fxRatesQuery, latestRates, setFxRate } from "@/services/forex.service";
import { fxCurrenciesQuery, momoNetworkFloatsQuery } from "@/services/referenceData.service";
import { accountBalancesQuery } from "@/services/ledger.service";
import {
  allocateStaffFloat,
  fundMomoFloat,
  staffFloatPositionsQuery,
} from "@/services/momoFloat.service";
import { networkFloatTypeLabel, usedFloat, type NetworkFloatType } from "@/domain/momoFloat";
import { branchesQuery, staffQuery } from "@/services/staff.service";
import { customersQuery } from "@/services/customers.service";
import { settingsQuery } from "@/services/settings.service";

export const Route = createFileRoute("/mobile-money")({
  head: () => ({
    meta: [
      { title: "Mobile Money — FinDesk" },
      { name: "description", content: "Record mobile money agency deposits and withdrawals." },
      { property: "og:title", title: "Mobile Money — FinDesk" },
      {
        property: "og:description",
        content: "Record mobile money agency deposits and withdrawals.",
      },
    ],
  }),
  component: MobileMoney,
});

const day = (value: string) =>
  new Date(value).toLocaleDateString("en-GB", { day: "2-digit", month: "short", year: "numeric" });

/**
 * The networks every company had before networks became manageable. Used only
 * when the reference-data setup has not been run yet, so recording keeps working.
 */
const FALLBACK_NETWORKS = [
  { code: "mtn", name: "MTN Mobile Money" },
  { code: "airtel", name: "Airtel Money" },
];

/** A converted withdrawal's payout in its payout currency, with the net USD paid out. */
function payoutAmountsFor(row: MomoRecord): { amount: Money; usd: Money } | null {
  if (!row.payoutCurrency || !row.payoutAmount) return null;
  let amount: Money;
  try {
    amount = parseMoney(row.payoutAmount, row.payoutCurrency);
  } catch {
    return null;
  }
  if (amount.minor <= 0n) return null;
  return { amount, usd: momoCashMovement(row.type, row.amount, row.commission) };
}

/** The row's amounts in the currency the customer paid, or null for UGX. */
function foreignAmountsFor(row: MomoRecord) {
  if (row.currency === BASE_CURRENCY || !row.rate) return null;
  return momoForeignAmounts({
    type: row.type,
    amount: row.amount,
    commission: row.commission,
    currency: row.currency,
    rate: row.rate,
  });
}

/** One wallet float's balance, in its own currency and in the UGX ledger. */
interface FloatBalanceRow {
  accountCode: string;
  floatType: NetworkFloatType;
  currency: string;
  /** The balance in the float's own currency. */
  amount: Money;
  /** The ledger's UGX value, when `amount` is a foreign currency. */
  ledger: Money | null;
}

/** A recorded transaction's values, used to open it for correction. */
function formValuesFor(row: MomoRecord): MomoFormValues {
  return {
    network: row.network,
    type: row.type,
    currency: row.currency,
    foreignAmount: row.foreignAmount,
    rate: row.rate,
    amount: row.amount,
    commission: row.commission,
    branchId: row.branchId,
    customerId: row.customerId,
    customerRef: row.customerRef,
    networkRef: row.networkRef,
    notes: row.notes,
    entryDate: row.entryDate,
    payoutCurrency: row.payoutCurrency,
    payoutNetwork: row.payoutNetwork,
    payoutRate: row.payoutRate,
  };
}

/** The customer's currency first; the UGX ledger value stays visible beside it. */
function AmountCell({ ugx, foreign }: { ugx: Money; foreign?: Money | null | undefined }) {
  return (
    <span className="tabular">
      {formatMoney(foreign ?? ugx)}
      {foreign && <span className="ml-1 text-xs text-muted-foreground">{formatMoney(ugx)}</span>}
    </span>
  );
}

function MobileMoney() {
  const { viewer } = useSession();
  const allowed = Boolean(viewer && can(viewer.roles, "momo.transact"));
  const canReverse = Boolean(viewer && can(viewer.roles, "transactions.reverse"));
  // Corrections reverse the original and repost it, so they are narrower than
  // reversing alone: only a super admin or company owner holds this permission.
  const canCorrect = Boolean(viewer && can(viewer.roles, "transactions.correct"));
  const canManageNetworks = Boolean(viewer && can(viewer.roles, "reference.manage"));
  // Giving float is an owner decision, like correcting a posted transaction.
  const canAllocate = Boolean(viewer && can(viewer.roles, "floats.allocate"));
  const transactions = useQuery({ ...momoQuery(100), enabled: allowed });
  const networks = useQuery({ ...momoNetworksQuery, enabled: allowed });
  const branches = useQuery({ ...branchesQuery, enabled: allowed });
  const customers = useQuery({ ...customersQuery, enabled: allowed });
  const settings = useQuery({ ...settingsQuery, enabled: allowed });
  const fxRates = useQuery({ ...fxRatesQuery, enabled: allowed });
  const canPublishRates = Boolean(viewer && can(viewer.roles, "currencies.manage"));
  const fxCurrencies = useQuery({ ...fxCurrenciesQuery, enabled: allowed || canPublishRates });
  const networkFloats = useQuery({ ...momoNetworkFloatsQuery, enabled: canManageNetworks });
  const balances = useQuery({ ...accountBalancesQuery, enabled: canManageNetworks });
  // Everyone sees their own float; an administrator sees every employee's.
  const floatPositions = useQuery({ ...staffFloatPositionsQuery, enabled: allowed });
  const staff = useQuery({ ...staffQuery, enabled: canAllocate });
  const pending = useQuery({ ...pendingMomoQuery, enabled: allowed });
  const queryClient = useQueryClient();
  const [recordForm, setRecordForm] = useState(false);
  const [splitForm, setSplitForm] = useState(false);
  const [holdForm, setHoldForm] = useState(false);
  const [cancelling, setCancelling] = useState<PendingMomoWithdrawal | null>(null);
  const [reversing, setReversing] = useState<MomoRecord | null>(null);
  const [correcting, setCorrecting] = useState<MomoRecord | null>(null);
  const [floatForm, setFloatForm] = useState(false);
  const [fundForm, setFundForm] = useState(false);
  const [rateOpen, setRateOpen] = useState(false);
  const [rateCurrency, setRateCurrency] = useState<string | undefined>(undefined);
  const [networkForm, setNetworkForm] = useState<{ network: MomoNetworkRecord | null } | null>(
    null,
  );
  const [receipt, setReceipt] = useState<MomoReceiptData | null>(null);
  const [search, setSearch] = useState("");

  const branchOptions = (branches.data ?? []).map((b) => ({
    id: b.id,
    code: b.code,
    name: b.name,
  }));
  const branchNames = useMemo(
    () => new Map(branchOptions.map((b) => [b.id, `${b.code} · ${b.name}`])),
    [branchOptions],
  );
  const customerOptions = useMemo(
    () =>
      (customers.data ?? []).map((c) => ({
        id: c.id,
        code: c.code,
        name: c.name,
      })),
    [customers.data],
  );
  const customerNames = useMemo(
    () => new Map(customerOptions.map((c) => [c.id, c.name])),
    [customerOptions],
  );

  const staffOptions = useMemo(
    () =>
      (staff.data ?? [])
        .filter((member) => member.active)
        .map((member) => ({ id: member.id, name: member.displayName })),
    [staff.data],
  );
  const staffNames = useMemo(
    () => new Map(staffOptions.map((member) => [member.id, member.name])),
    [staffOptions],
  );
  // USD is the base and principal float currency, so it is listed first,
  // followed by UGX, the franc and the other managed currencies.
  const floatCurrencies = useMemo(() => {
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
  const myFloats = useMemo(
    () => (floatPositions.data ?? []).filter((position) => position.userId === viewer?.userId),
    [floatPositions.data, viewer?.userId],
  );
  const floatRows = useMemo(
    () =>
      [...(floatPositions.data ?? [])].sort(
        (a, b) =>
          (staffNames.get(a.userId) ?? "").localeCompare(staffNames.get(b.userId) ?? "") ||
          a.network.localeCompare(b.network) ||
          a.currency.localeCompare(b.currency),
      ),
    [floatPositions.data, staffNames],
  );

  // Networks are company-managed rows, so names come from the table; the built-in
  // MTN/Airtel labels are only a fallback for a row that is not loaded.
  const networkNames = useMemo(
    () => new Map((networks.data ?? []).map((network) => [network.code, network.name])),
    [networks.data],
  );
  const networkNameOf = (code: string | null): string | null =>
    code ? (networkNames.get(code) ?? momoNetworkLabel(code)) : null;

  /** The receipt for a just-saved transaction, whether recorded or corrected. */
  const receiptFrom = (id: string, values: MomoFormValues): MomoReceiptData => {
    const payout =
      values.payoutCurrency && values.payoutRate
        ? momoPayoutAmount({
            type: values.type,
            amount: values.amount,
            commission: values.commission,
            payoutCurrency: values.payoutCurrency,
            rate: values.payoutRate,
          })
        : null;
    return {
      id,
      branchId: values.branchId,
      network: values.network,
      type: values.type,
      amount: values.amount,
      commission: values.commission,
      currency: values.currency,
      rate: values.rate,
      entryDate: values.entryDate,
      customer:
        (values.customerId ? customerNames.get(values.customerId) : values.customerRef) ||
        "Walk-in",
      networkRef: values.networkRef,
      notes: values.notes,
      payoutCurrency: values.payoutCurrency,
      payoutAmount: payout ? toDecimalString(payout) : null,
      payoutRate: values.payoutRate,
      payoutNetwork: values.payoutNetwork,
      payoutNetworkName: networkNameOf(values.payoutNetwork),
    };
  };
  const networkOptions = useMemo(() => {
    const managed = activeNetworks(networks.data ?? []).map((network) => ({
      code: network.code,
      name: network.name,
    }));
    if (managed.length > 0) return managed;
    return networks.isError ? FALLBACK_NETWORKS : [];
  }, [networks.data, networks.isError]);
  // Only currencies with a published rate can price a commission; the base
  // currency is never offered here because UGX has its own unit.
  const foreignRateOptions = useMemo(() => {
    const names = new Map(activeCurrencies(fxCurrencies.data ?? []).map((c) => [c.code, c.name]));
    return latestRates(fxRates.data ?? [])
      .filter((rate) => rate.currency !== BASE_CURRENCY && names.has(rate.currency))
      .map((rate) => ({
        code: rate.currency,
        name: names.get(rate.currency) ?? rate.currency,
        buyRate: rate.buyRate,
      }))
      .sort((a, b) => compareCurrencies(a.code, b.code));
  }, [fxRates.data, fxCurrencies.data]);
  // A network holds a mobile money float and a cash float in each currency. The
  // ledger values every float in USD, so a foreign float is shown back in its
  // own currency at today's buy rate, with the USD ledger value kept beside it.
  const buyRateByCurrency = useMemo(() => {
    const rates = new Map<string, string>();
    for (const rate of latestRates(fxRates.data ?? [])) rates.set(rate.currency, rate.buyRate);
    return rates;
  }, [fxRates.data]);
  // A USD withdrawal can pay the customer in another managed currency at a rate
  // the admin types; the latest published buy rate is offered as a starting point.
  const payoutCurrencyOptions: PayoutCurrencyOption[] = useMemo(
    () =>
      activeCurrencies(fxCurrencies.data ?? [])
        .filter((currency) => currency.code !== BASE_CURRENCY)
        .map((currency) => ({
          code: currency.code,
          name: currency.name,
          buyRate: buyRateByCurrency.get(currency.code) ?? null,
        }))
        .sort((a, b) => compareCurrencies(a.code, b.code)),
    [fxCurrencies.data, buyRateByCurrency],
  );

  const floatBalances = useMemo(() => {
    const balancesByCode = new Map(
      (balances.data ?? []).map((account) => [account.code, account.balance]),
    );
    const byNetwork = new Map<string, FloatBalanceRow[]>();
    const add = (
      network: string,
      accountCode: string,
      floatType: NetworkFloatType,
      currency: string,
    ) => {
      const ledger = balancesByCode.get(accountCode);
      if (!ledger) return;
      const rate = buyRateByCurrency.get(currency);
      const foreign =
        currency === BASE_CURRENCY || !rate ? null : foreignValueOfUgx(ledger, rate, currency);
      const rows = byNetwork.get(network) ?? [];
      rows.push({
        accountCode,
        floatType,
        currency,
        amount: foreign ?? ledger,
        ledger: foreign ? ledger : null,
      });
      byNetwork.set(network, rows);
    };
    const floats = networkFloats.data ?? [];
    if (floats.length > 0) {
      for (const float of floats) {
        add(float.network, float.floatAccountCode, float.floatType, float.currency);
      }
    } else {
      // Before the float table exists, a network only has its UGX wallet.
      for (const network of networks.data ?? []) {
        add(network.code, network.floatAccountCode, "mobile_money", BASE_CURRENCY);
      }
    }
    for (const rows of byNetwork.values()) {
      rows.sort((a, b) => {
        const type = a.floatType === b.floatType ? 0 : a.floatType === "mobile_money" ? -1 : 1;
        return type || compareCurrencies(a.currency, b.currency);
      });
    }
    return byNetwork;
  }, [balances.data, networks.data, networkFloats.data, buyRateByCurrency]);

  const saveMomo = useMutation({
    mutationFn: (values: MomoFormValues) =>
      recordMomo({ ...values, idempotencyKey: crypto.randomUUID() }),
    onSuccess: (id, values) => {
      toast.success("Transaction recorded and posted to the ledger.");
      void queryClient.invalidateQueries({ queryKey: ["momo"] });
      void queryClient.invalidateQueries({ queryKey: ["ledger"] });
      setRecordForm(false);
      // Receipts are optional: offer one, and the teller can close it.
      setReceipt(receiptFrom(id, values));
    },
    onError: (error: Error) => toast.error(momoErrorMessage(error.message)),
  });

  const saveSplit = useMutation({
    mutationFn: (values: Omit<RecordMomoSplitInput, "idempotencyKey">) =>
      recordMomoSplit({ ...values, idempotencyKey: crypto.randomUUID() }),
    onSuccess: (id, values) => {
      toast.success("Split withdrawal recorded. Cash floats were reduced in one transaction.");
      void queryClient.invalidateQueries({ queryKey: ["momo"] });
      void queryClient.invalidateQueries({ queryKey: ["ledger"] });
      setSplitForm(false);
      setReceipt(receiptFromSplit(id, values));
    },
    onError: (error: Error) => toast.error(momoErrorMessage(error.message)),
  });

  const holdWithdrawal = useMutation({
    mutationFn: (values: CreatePendingMomoInput) => createPendingMomoWithdrawal(values),
    onSuccess: () => {
      toast.success(
        "Withdrawal held. Confirm the collection when the customer comes to collect it.",
      );
      void queryClient.invalidateQueries({ queryKey: ["momo-pending-withdrawals"] });
      setHoldForm(false);
    },
    onError: (error: Error) => toast.error(momoErrorMessage(error.message)),
  });

  const collectWithdrawal = useMutation({
    mutationFn: (pendingId: string) => collectPendingMomoWithdrawal(pendingId),
    onSuccess: () => {
      toast.success("Collection confirmed. The withdrawal is posted to the ledger.");
      void queryClient.invalidateQueries({ queryKey: ["momo-pending-withdrawals"] });
      void queryClient.invalidateQueries({ queryKey: ["momo"] });
      void queryClient.invalidateQueries({ queryKey: ["ledger"] });
    },
    onError: (error: Error) => toast.error(momoErrorMessage(error.message)),
  });

  const cancelWithdrawal = useMutation({
    mutationFn: (input: { pendingId: string; reason: string }) =>
      cancelPendingMomoWithdrawal(input.pendingId, input.reason),
    onSuccess: () => {
      toast.success("Held withdrawal cancelled. Nothing was posted.");
      void queryClient.invalidateQueries({ queryKey: ["momo-pending-withdrawals"] });
      setCancelling(null);
    },
    onError: (error: Error) => toast.error(momoErrorMessage(error.message)),
  });

  const allocateFloat = useMutation({
    mutationFn: (values: {
      userId: string;
      network: string;
      currency: string;
      amount: string;
      note: string;
    }) => allocateStaffFloat(values),
    onSuccess: () => {
      toast.success("Float allocated. That employee's deposits are checked against it.");
      void queryClient.invalidateQueries({ queryKey: ["momo"] });
      setFloatForm(false);
    },
    // The service already turns database errors into readable sentences.
    onError: (error: Error) => toast.error(error.message),
  });

  const fundFloat = useMutation({
    mutationFn: (values: FundFloatValues) =>
      fundMomoFloat({ ...values, idempotencyKey: crypto.randomUUID() }),
    onSuccess: () => {
      toast.success("Float added and posted to the ledger.");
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

  const correct = useMutation({
    mutationFn: (input: { momoId: string; values: MomoFormValues; reason: string }) =>
      correctMomo({
        ...input.values,
        momoId: input.momoId,
        reason: input.reason,
        idempotencyKey: crypto.randomUUID(),
      }),
    onSuccess: (id, input) => {
      toast.success(
        "Correction posted. The original was reversed and the corrected entry recorded.",
      );
      void queryClient.invalidateQueries({ queryKey: ["momo"] });
      void queryClient.invalidateQueries({ queryKey: ["ledger"] });
      setCorrecting(null);
      setReceipt(receiptFrom(id, input.values));
    },
    onError: (error: Error) => toast.error(momoErrorMessage(error.message)),
  });

  const saveNetwork = useMutation({
    mutationFn: (values: MomoNetworkForm) => saveMomoNetwork(values),
    onSuccess: () => {
      toast.success("Network saved.");
      void queryClient.invalidateQueries({ queryKey: ["reference"] });
      setNetworkForm(null);
    },
    onError: (error: Error) => toast.error(error.message),
  });

  const removeNetwork = useMutation({
    mutationFn: (code: string) => deleteMomoNetwork(code),
    onSuccess: () => {
      toast.success("Network deleted.");
      void queryClient.invalidateQueries({ queryKey: ["reference"] });
    },
    onError: (error: Error) => toast.error(error.message),
  });

  const reverse = useMutation({
    mutationFn: (input: { momoId: string; reason: string }) => reverseMomo(input),
    onSuccess: () => {
      toast.success("Transaction reversed. The cancelling entry is in the ledger.");
      void queryClient.invalidateQueries({ queryKey: ["momo"] });
      void queryClient.invalidateQueries({ queryKey: ["ledger"] });
      setReversing(null);
    },
    onError: (error: Error) => toast.error(momoErrorMessage(error.message)),
  });

  const rows = useMemo(() => transactions.data ?? [], [transactions.data]);
  const visibleRows = useMemo(() => {
    const needle = search.trim().toLowerCase();
    if (!needle) return rows;
    return rows.filter((row) => {
      const customer = row.customerId ? (customerNames.get(row.customerId) ?? "") : row.customerRef;
      return [
        MOMO_TYPE_LABELS[row.type],
        networkNames.get(row.network) ?? momoNetworkLabel(row.network),
        row.networkRef,
        customer,
        row.reversal ? "reversed" : "posted",
      ]
        .join(" ")
        .toLowerCase()
        .includes(needle);
    });
  }, [rows, search, customerNames, networkNames]);

  function receiptFor(row: MomoRecord): MomoReceiptData {
    return {
      id: row.id,
      branchId: row.branchId,
      network: row.network,
      type: row.type,
      amount: row.amount,
      commission: row.commission,
      currency: row.currency,
      rate: row.rate,
      entryDate: row.entryDate,
      customer: (row.customerId ? customerNames.get(row.customerId) : row.customerRef) || "Walk-in",
      networkRef: row.networkRef,
      notes: row.notes,
      splitLines: row.splitLines,
      payoutCurrency: row.payoutCurrency,
      payoutAmount: row.payoutAmount,
      payoutRate: row.payoutRate,
      payoutNetwork: row.payoutNetwork,
      payoutNetworkName: networkNameOf(row.payoutNetwork),
    };
  }

  /** The receipt for a split withdrawal that was just saved. */
  function receiptFromSplit(
    id: string,
    values: Omit<RecordMomoSplitInput, "idempotencyKey">,
  ): MomoReceiptData {
    const lines = values.lines.map((line) => {
      const rate =
        line.currency === BASE_CURRENCY
          ? null
          : (foreignRateOptions.find((option) => option.code === line.currency)?.buyRate ?? null);
      const usdValue =
        line.currency === BASE_CURRENCY
          ? (parseLedgerAmount(line.amount) ?? money(0n, BASE_CURRENCY))
          : ((rate ? ugxValueOfForeign(line.amount, rate, line.currency) : null) ??
            money(0n, BASE_CURRENCY));
      return { currency: line.currency, amount: line.amount, rate, usdValue };
    });
    const total = lines.reduce((acc, line) => acc + line.usdValue.minor, 0n);
    return {
      id,
      branchId: values.branchId,
      network: values.network,
      type: "withdrawal",
      amount: money(total, BASE_CURRENCY),
      commission: values.commission,
      currency: BASE_CURRENCY,
      rate: null,
      entryDate: values.entryDate,
      customer:
        (values.customerId ? customerNames.get(values.customerId) : values.customerRef) ||
        "Walk-in",
      networkRef: values.networkRef,
      notes: values.notes,
      splitLines: lines,
    };
  }

  if (!allowed) {
    return (
      <AppShell>
        <PageHeader
          title={t("Mobile Money")}
          description={t("Record mobile money agency deposits and withdrawals.")}
        />
        <AccessDenied
          title="This module is restricted"
          description="Mobile money recording is available to staff with mobile money permissions. Ask a super admin or the company owner to review your roles."
        />
      </AppShell>
    );
  }

  // Reversed transactions cancel out, so the headline figures count only the
  // ones that still stand. Showing both together would overstate the day.
  const activeRows = rows.filter((row) => !row.reversal);
  const reversedCount = rows.length - activeRows.length;
  const deposits = activeRows.filter((row) => row.type === "deposit");
  const withdrawals = activeRows.filter((row) => row.type === "withdrawal");
  const depositCash = deposits.reduce(
    (total, row) => total + momoCashMovement(row.type, row.amount, row.commission).minor,
    0n,
  );
  const withdrawalCash = withdrawals.reduce(
    (total, row) => total + momoCashMovement(row.type, row.amount, row.commission).minor,
    0n,
  );
  const commission = activeRows.reduce((total, row) => total + row.commission.minor, 0n);

  return (
    <AppShell>
      <PageHeader
        title={t("Mobile Money")}
        description={t(
          "Record agency deposits and withdrawals. Network references are entered by staff, never verified with the network.",
        )}
        actions={
          <div className="flex gap-2">
            <Button size="sm" variant="outline" onClick={() => setSplitForm(true)}>
              Split withdrawal
            </Button>
            <Button size="sm" variant="outline" onClick={() => setHoldForm(true)}>
              Hold withdrawal
            </Button>
            <Button size="sm" onClick={() => setRecordForm(true)}>
              Record transaction
            </Button>
          </div>
        }
      />

      <div className="mb-6 grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard
          label="Standing transactions"
          value={String(activeRows.length)}
          hint={
            reversedCount === 0
              ? "Latest 100 records"
              : `Latest 100 records · ${reversedCount} reversed`
          }
        />
        <StatCard
          label="Deposits"
          value={String(deposits.length)}
          hint={`${formatMoney(money(depositCash, BASE_CURRENCY))} cash in`}
        />
        <StatCard
          label="Withdrawals"
          value={String(withdrawals.length)}
          hint={`${formatMoney(money(withdrawalCash, BASE_CURRENCY))} cash out`}
        />
        <StatCard label="Commission" value={formatMoney(money(commission, BASE_CURRENCY))} />
      </div>

      <SectionCard title="Held withdrawals awaiting collection">
        {pending.isPending && (
          <p className="px-4 py-6 text-sm text-muted-foreground">Loading held withdrawals…</p>
        )}
        {pending.isError && (
          <p className="px-4 py-6 text-sm text-destructive">
            Could not load held withdrawals: {pending.error.message}
          </p>
        )}
        {!pending.isPending && !pending.isError && (pending.data ?? []).length === 0 && (
          <p className="px-4 py-6 text-sm text-muted-foreground">No withdrawals are waiting.</p>
        )}
        {(pending.data ?? []).length > 0 && (
          <DataTable
            rows={pending.data ?? []}
            rowKey={(row) => row.id}
            columns={[
              { header: "Held on", cell: (row) => day(row.createdAt.slice(0, 10)) },
              {
                header: "Network",
                cell: (row) => networkNames.get(row.network) ?? momoNetworkLabel(row.network),
              },
              {
                header: "Amount",
                align: "right",
                cell: (row) => <AmountCell ugx={row.amount} />,
              },
              {
                header: "Customer",
                cell: (row) =>
                  (row.customerId ? customerNames.get(row.customerId) : row.customerRef) ??
                  "Walk-in",
              },
              {
                header: "Actions",
                align: "right",
                cell: (row) => (
                  <div className="flex justify-end gap-2">
                    {allowed && (
                      <Button
                        size="sm"
                        disabled={collectWithdrawal.isPending}
                        onClick={() => collectWithdrawal.mutate(row.id)}
                      >
                        Confirm collection
                      </Button>
                    )}
                    {allowed && (
                      <Button size="sm" variant="outline" onClick={() => setCancelling(row)}>
                        Cancel
                      </Button>
                    )}
                  </div>
                ),
              },
            ]}
          />
        )}
      </SectionCard>

      <SectionCard
        title="Mobile money transactions"
        action={
          <Button
            variant="outline"
            size="sm"
            onClick={() => void transactions.refetch()}
            disabled={transactions.isFetching}
          >
            {transactions.isFetching ? "Refreshing…" : "Refresh"}
          </Button>
        }
      >
        <div className="px-4 pt-4">
          <input
            className="mb-3 w-full max-w-xs rounded-md border bg-transparent px-3 py-2 text-sm placeholder:text-muted-foreground focus-visible:ring-2 focus-visible:ring-ring focus-visible:outline-none"
            placeholder="Search by type, network, customer or reference"
            value={search}
            onChange={(event) => setSearch(event.target.value)}
          />
        </div>
        {transactions.isPending && (
          <p className="px-4 py-6 text-sm text-muted-foreground">Loading transactions…</p>
        )}
        {transactions.isError && (
          <div className="space-y-2 px-4 py-6 text-sm">
            <p className="text-destructive">
              Could not load transactions: {transactions.error.message}
            </p>
            <Button variant="outline" size="sm" onClick={() => void transactions.refetch()}>
              Try again
            </Button>
          </div>
        )}
        {!transactions.isPending && !transactions.isError && visibleRows.length === 0 && (
          <p className="px-4 py-6 text-sm text-muted-foreground">
            {search ? "No transactions match that search." : "No transactions recorded yet."}
          </p>
        )}
        {visibleRows.length > 0 && (
          <DataTable
            rows={visibleRows}
            rowKey={(row) => row.id}
            columns={[
              { header: "Date", cell: (row) => day(row.entryDate) },
              {
                header: "Transaction",
                cell: (row) => (
                  <span className="font-medium">
                    {MOMO_TYPE_LABELS[row.type]} ·{" "}
                    {networkNames.get(row.network) ?? momoNetworkLabel(row.network)}
                  </span>
                ),
              },
              {
                header: "Amount",
                align: "right",
                cell: (row) =>
                  row.splitLines.length > 0 ? (
                    <span className="tabular">
                      {row.splitLines.map((line) => (
                        <span key={line.currency} className="block">
                          {formatMoney(parseMoney(line.amount, line.currency))}
                        </span>
                      ))}
                      <span className="block text-xs text-muted-foreground">
                        {formatMoney(row.amount)} total
                      </span>
                    </span>
                  ) : (
                    <AmountCell ugx={row.amount} foreign={foreignAmountsFor(row)?.amount} />
                  ),
              },
              {
                header: "Commission",
                align: "right",
                cell: (row) => (
                  <AmountCell ugx={row.commission} foreign={foreignAmountsFor(row)?.commission} />
                ),
              },
              {
                header: "Cash movement",
                align: "right",
                cell: (row) => {
                  const payout = payoutAmountsFor(row);
                  if (payout) {
                    const rate = row.payoutRate ? formatRate(row.payoutRate) : "";
                    const network = networkNameOf(row.payoutNetwork);
                    return (
                      <span
                        className="tabular"
                        title={`Paid in ${row.payoutCurrency} at ${rate} ${row.payoutCurrency} per ${BASE_CURRENCY}${network ? ` from ${network}` : ""}`}
                      >
                        {formatMoney(payout.amount)}
                        <span className="ml-1 text-xs text-muted-foreground">
                          {formatMoney(payout.usd)}
                        </span>
                      </span>
                    );
                  }
                  return (
                    <AmountCell
                      ugx={momoCashMovement(row.type, row.amount, row.commission)}
                      foreign={foreignAmountsFor(row)?.cash}
                    />
                  );
                },
              },
              {
                header: "Customer",
                cell: (row) =>
                  (row.customerId ? customerNames.get(row.customerId) : row.customerRef) ??
                  "Walk-in",
              },
              {
                header: "Network ref",
                cell: (row) => (
                  <span className="text-xs text-muted-foreground">{row.networkRef || "—"}</span>
                ),
              },
              {
                header: "Status",
                cell: (row) =>
                  row.reversal ? (
                    <Badge
                      variant="secondary"
                      className="font-normal"
                      title={`Reversed ${new Date(row.reversal.reversedAt).toLocaleDateString("en-GB")}: ${row.reversal.reason}`}
                    >
                      Reversed
                    </Badge>
                  ) : (
                    <Badge variant="outline" className="font-normal">
                      Posted
                    </Badge>
                  ),
              },
              {
                header: "",
                align: "right",
                cell: (row) => (
                  <Button
                    variant="ghost"
                    size="sm"
                    title="Show the customer receipt"
                    onClick={() => setReceipt(receiptFor(row))}
                  >
                    Receipt
                  </Button>
                ),
              },
              ...(canCorrect
                ? [
                    {
                      header: "",
                      align: "right" as const,
                      cell: (row: MomoRecord) => (
                        <Button
                          variant="ghost"
                          size="sm"
                          disabled={
                            Boolean(row.reversal) || correct.isPending || row.splitLines.length > 0
                          }
                          title={
                            row.reversal
                              ? `Already reversed: ${row.reversal.reason}`
                              : row.splitLines.length > 0
                                ? "Split withdrawals cannot be corrected; reverse and record a new one"
                                : "Correct this transaction: the original is reversed and a corrected entry is posted"
                          }
                          onClick={() => setCorrecting(row)}
                        >
                          Edit
                        </Button>
                      ),
                    },
                  ]
                : []),
              ...(canReverse
                ? [
                    {
                      header: "",
                      align: "right" as const,
                      cell: (row: MomoRecord) => (
                        <Button
                          variant="ghost"
                          size="sm"
                          disabled={Boolean(row.reversal) || reverse.isPending}
                          title={
                            row.reversal
                              ? `Already reversed: ${row.reversal.reason}`
                              : "Post a cancelling entry for this transaction"
                          }
                          onClick={() => setReversing(row)}
                        >
                          Reverse
                        </Button>
                      ),
                    },
                  ]
                : []),
            ]}
          />
        )}
      </SectionCard>

      {myFloats.length > 0 && (
        <div className="mt-6">
          <SectionCard title="Your float">
            <p className="px-5 pb-3 text-sm text-muted-foreground">
              What you can still pay out on each wallet. Deposits reduce it; withdrawals add back.
            </p>
            <DataTable
              rows={myFloats}
              rowKey={(position) => `${position.userId}|${position.network}|${position.currency}`}
              columns={[
                {
                  header: "Network",
                  cell: (position) =>
                    networkNames.get(position.network) ?? momoNetworkLabel(position.network),
                },
                { header: "Currency", cell: (position) => position.currency },
                {
                  header: "Given",
                  align: "right",
                  cell: (position) => formatMoney(position.allocated),
                },
                {
                  header: "Used",
                  align: "right",
                  cell: (position) => formatMoney(usedFloat(position)),
                },
                {
                  header: "Remaining",
                  align: "right",
                  cell: (position) => (
                    <span className="font-semibold">{formatMoney(position.remaining)}</span>
                  ),
                },
              ]}
            />
          </SectionCard>
        </div>
      )}

      {canAllocate && (
        <div className="mt-6">
          <SectionCard
            title="Employee floats"
            action={
              <Button variant="outline" size="sm" onClick={() => setFloatForm(true)}>
                Give float
              </Button>
            }
          >
            <p className="px-5 pb-3 text-sm text-muted-foreground">
              Give a teller part of a network&apos;s float. Their deposits are checked against what
              is left; the money stays in the network&apos;s own float account.
            </p>
            {floatPositions.isPending && (
              <p className="px-5 py-6 text-sm text-muted-foreground">Loading floats…</p>
            )}
            {floatPositions.isError &&
              (isSetupMissing(floatPositions.error.message) ? (
                <SetupNotice file="supabase/migrations/20261117140000_momo_staff_floats.sql">
                  <p className="text-muted-foreground">
                    Employee floats are not enabled in the database yet. Recording keeps working
                    until then.
                  </p>
                  <Button variant="outline" size="sm" onClick={() => void floatPositions.refetch()}>
                    Try again
                  </Button>
                </SetupNotice>
              ) : (
                <div className="space-y-2 px-5 py-6 text-sm">
                  <p className="text-destructive">
                    Could not load employee floats: {floatPositions.error.message}
                  </p>
                  <Button variant="outline" size="sm" onClick={() => void floatPositions.refetch()}>
                    Try again
                  </Button>
                </div>
              ))}
            {!floatPositions.isPending && !floatPositions.isError && floatRows.length === 0 && (
              <p className="px-5 py-6 text-sm text-muted-foreground">
                No float has been given yet. Until one is given, an employee can record against the
                whole network float.
              </p>
            )}
            {floatRows.length > 0 && (
              <DataTable
                rows={floatRows}
                rowKey={(position) => `${position.userId}|${position.network}|${position.currency}`}
                columns={[
                  {
                    header: "Employee",
                    cell: (position) => staffNames.get(position.userId) ?? "Unknown staff",
                  },
                  {
                    header: "Network",
                    cell: (position) =>
                      networkNames.get(position.network) ?? momoNetworkLabel(position.network),
                  },
                  { header: "Currency", cell: (position) => position.currency },
                  {
                    header: "Given",
                    align: "right",
                    cell: (position) => formatMoney(position.allocated),
                  },
                  {
                    header: "Used",
                    align: "right",
                    cell: (position) => formatMoney(usedFloat(position)),
                  },
                  {
                    header: "Remaining",
                    align: "right",
                    cell: (position) => (
                      <span className="font-semibold">{formatMoney(position.remaining)}</span>
                    ),
                  },
                ]}
              />
            )}
          </SectionCard>
        </div>
      )}

      {canManageNetworks && (
        <div className="mt-6">
          <SectionCard
            title="Mobile money networks"
            action={
              networks.isError ? undefined : (
                <div className="flex flex-wrap items-center gap-2">
                  {canAllocate && (
                    <Button variant="outline" size="sm" onClick={() => setFundForm(true)}>
                      Add float
                    </Button>
                  )}
                  <Button
                    variant="outline"
                    size="sm"
                    onClick={() => setNetworkForm({ network: null })}
                  >
                    Add network
                  </Button>
                </div>
              )
            }
          >
            <p className="px-5 pb-3 text-sm text-muted-foreground">
              Add the wallets you work with: each one gets its own float account, so its balance
              stays separate, and a separate account per currency it holds. A network that already
              has transactions can be switched off, but not deleted.
            </p>
            {networks.isPending && (
              <p className="px-5 py-6 text-sm text-muted-foreground">Loading networks…</p>
            )}{" "}
            {networks.isError &&
              (isSetupMissing(networks.error.message) ? (
                <SetupNotice file="supabase/migrations/20261104150000_reference_data.sql">
                  <p className="text-muted-foreground">
                    Recording keeps working with MTN and Airtel until then.
                  </p>
                  <Button variant="outline" size="sm" onClick={() => void networks.refetch()}>
                    Try again
                  </Button>
                </SetupNotice>
              ) : (
                <div className="space-y-2 px-5 py-6 text-sm">
                  <p className="text-destructive">{networks.error.message}</p>
                  <Button variant="outline" size="sm" onClick={() => void networks.refetch()}>
                    Try again
                  </Button>
                </div>
              ))}
            {!networks.isPending && !networks.isError && (networks.data ?? []).length === 0 && (
              <p className="px-5 py-6 text-sm text-muted-foreground">
                No networks yet. Add the first one to start recording.
              </p>
            )}
            {(networks.data ?? []).length > 0 && (
              <DataTable
                rows={networks.data ?? []}
                rowKey={(network) => network.code}
                columns={[
                  {
                    header: "Network",
                    cell: (network) => <span className="font-medium">{network.name}</span>,
                  },
                  {
                    header: "Code",
                    cell: (network) => (
                      <span className="text-xs text-muted-foreground">{network.code}</span>
                    ),
                  },
                  {
                    header: "Float balances",
                    cell: (network) => {
                      const rows = floatBalances.get(network.code) ?? [];
                      if (balances.isError) {
                        return (
                          <span className="text-xs text-muted-foreground">Balance unavailable</span>
                        );
                      }
                      if (rows.length === 0) {
                        return (
                          <span className="text-xs text-muted-foreground">
                            {balances.isPending || networkFloats.isPending ? "Loading…" : "—"}
                          </span>
                        );
                      }
                      return (
                        <div className="space-y-0.5">
                          {rows.map((row) => (
                            <div
                              key={`${row.floatType}-${row.accountCode}`}
                              className="flex items-baseline gap-2 text-sm"
                            >
                              <span
                                className="w-24 shrink-0 text-xs text-muted-foreground"
                                title={networkFloatTypeLabel(row.floatType)}
                              >
                                {row.floatType === "cash" ? "Cash" : "Mobile money"}
                              </span>
                              <span className="tabular font-medium">{formatMoney(row.amount)}</span>
                              {row.ledger && (
                                <span className="text-xs text-muted-foreground">
                                  {formatMoney(row.ledger)}
                                </span>
                              )}
                              <span
                                className="text-xs text-muted-foreground"
                                title={`Account ${row.accountCode}`}
                              >
                                {row.accountCode}
                              </span>
                            </div>
                          ))}
                        </div>
                      );
                    },
                  },
                  {
                    header: "Status",
                    cell: (network) =>
                      network.active ? (
                        <Badge variant="outline" className="font-normal">
                          In use
                        </Badge>
                      ) : (
                        <Badge variant="secondary" className="font-normal">
                          Switched off
                        </Badge>
                      ),
                  },
                  {
                    header: "",
                    align: "right",
                    cell: (network) => (
                      <Button variant="ghost" size="sm" onClick={() => setNetworkForm({ network })}>
                        Edit
                      </Button>
                    ),
                  },
                  {
                    header: "",
                    align: "right",
                    cell: (network) => (
                      <Button
                        variant="ghost"
                        size="sm"
                        disabled={removeNetwork.isPending}
                        onClick={() => {
                          if (
                            window.confirm(
                              `Delete ${network.name}? A network that already has transactions cannot be deleted — switch it off instead.`,
                            )
                          ) {
                            removeNetwork.mutate(network.code);
                          }
                        }}
                      >
                        Delete
                      </Button>
                    ),
                  },
                ]}
              />
            )}
            <p className="px-5 pb-4 text-xs text-muted-foreground">
              Every float is posted in the ledger at its {BASE_CURRENCY} value, so a foreign (for
              example UGX) float is shown back in its own currency at today&apos;s published buy
              rate, with the {BASE_CURRENCY} value beside it.
            </p>
          </SectionCard>
        </div>
      )}

      <p className="mt-4 text-xs text-muted-foreground">
        Every recording posts a balanced journal entry, so these figures always agree with the
        ledger. A reversal never deletes anything: it posts the mirror image of the original entry
        and keeps both for audit.
      </p>

      {/* Mounted only while open, so the form always starts blank. */}
      {holdForm && (
        <HoldWithdrawalDialog
          branches={branchOptions}
          customers={customerOptions}
          networks={networkOptions}
          open
          saving={holdWithdrawal.isPending}
          onOpenChange={setHoldForm}
          onSave={(values) => holdWithdrawal.mutate(values)}
        />
      )}

      {cancelling && (
        <CancelPendingDialog
          open
          saving={cancelWithdrawal.isPending}
          onOpenChange={(open) => {
            if (!open) setCancelling(null);
          }}
          onConfirm={(reason) => cancelWithdrawal.mutate({ pendingId: cancelling.id, reason })}
        />
      )}

      {splitForm && (
        <MomoSplitDialog
          branches={branchOptions}
          customers={customerOptions}
          networks={networkOptions}
          foreignRates={foreignRateOptions}
          open
          saving={saveSplit.isPending}
          onOpenChange={setSplitForm}
          onSave={(values) => saveSplit.mutate(values)}
        />
      )}

      {recordForm && (
        <MomoDialog
          branches={branchOptions}
          customers={customerOptions}
          networks={networkOptions}
          foreignRates={foreignRateOptions}
          payoutCurrencies={payoutCurrencyOptions}
          floatPositions={myFloats}
          open
          saving={saveMomo.isPending}
          onOpenChange={setRecordForm}
          onSave={(values) => saveMomo.mutate(values)}
        />
      )}

      {/* Correction keeps the original: it is reversed, and the edit is reposted. */}
      {correcting && (
        <MomoDialog
          branches={branchOptions}
          customers={customerOptions}
          networks={networkOptions}
          foreignRates={foreignRateOptions}
          payoutCurrencies={payoutCurrencyOptions}
          initial={formValuesFor(correcting)}
          correcting
          floatPositions={myFloats}
          open
          saving={correct.isPending}
          onOpenChange={(next) => {
            if (!next) setCorrecting(null);
          }}
          onSave={(values, reason) =>
            correct.mutate({ momoId: correcting.id, values, reason: reason ?? "" })
          }
        />
      )}

      {reversing && (
        <ReverseMomoDialog
          transaction={reversing}
          open
          saving={reverse.isPending}
          onOpenChange={(next) => {
            if (!next) setReversing(null);
          }}
          onConfirm={(reason) => reverse.mutate({ momoId: reversing.id, reason })}
        />
      )}

      {networkForm && (
        <MomoNetworkDialog
          network={networkForm.network}
          open
          saving={saveNetwork.isPending}
          onOpenChange={(next) => {
            if (!next) setNetworkForm(null);
          }}
          onSave={(values) => saveNetwork.mutate(values)}
        />
      )}

      {fundForm && (
        <FundFloatDialog
          hidden={rateOpen}
          networks={networkOptions}
          currencies={floatCurrencies}
          branches={branchOptions}
          open
          saving={fundFloat.isPending}
          balance={(network, floatType, currency) =>
            floatBalances
              .get(network)
              ?.find((row) => row.floatType === floatType && row.currency === currency)?.amount ??
            null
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

      {floatForm && (
        <StaffFloatDialog
          employees={staffOptions}
          networks={networkOptions}
          currencies={floatCurrencies}
          positions={floatPositions.data ?? []}
          open
          saving={allocateFloat.isPending}
          onOpenChange={setFloatForm}
          onSave={(values) => allocateFloat.mutate(values)}
        />
      )}

      {receipt && (
        <MomoReceiptDialog
          receipt={receipt}
          settings={settings.data ?? null}
          branchName={branchNames.get(receipt.branchId) ?? "—"}
          servedBy={viewer?.displayName ?? "—"}
          networkName={networkNames.get(receipt.network)}
          open
          onOpenChange={(next) => {
            if (!next) setReceipt(null);
          }}
        />
      )}
    </AppShell>
  );
}
