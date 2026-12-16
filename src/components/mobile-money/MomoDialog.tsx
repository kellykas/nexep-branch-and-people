import { useEffect, useState, type FormEvent } from "react";
import { FormError } from "@/components/shared/FormError";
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
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Textarea } from "@/components/ui/textarea";
import { formatMoney, money, toDecimalString } from "@/domain/money";
import {
  MOMO_TYPES,
  MOMO_TYPE_LABELS,
  commissionForPercent,
  commissionPercentOf,
  momoCashMovement,
  momoForeignAmounts,
  momoReversalSchema,
  momoSchema,
} from "@/domain/momo";
import { parseLedgerAmount } from "@/domain/ledger";
import { formatRate, ugxValueOfForeign } from "@/domain/forex";
import { BASE_CURRENCY } from "@/domain/currency";
import { todayUtcDate } from "@/domain/date";
import type { StaffFloatPosition } from "@/domain/momoFloat";
import type { Money } from "@/domain/money";

const NONE = "__none";

export interface MomoFormValues {
  network: string;
  type: "deposit" | "withdrawal";
  /** Currency the customer paid in; the ledger amount is always UGX. */
  currency: string;
  /** The amount in `currency`, or null for UGX. */
  foreignAmount: string | null;
  /** The published rate that valued the foreign amount, or null for UGX. */
  rate: string | null;
  amount: Money;
  commission: Money;
  branchId: string;
  customerId: string | null;
  customerRef: string;
  networkRef: string;
  notes: string;
  entryDate: string;
}

interface BranchOption {
  id: string;
  code: string;
  name: string;
}

interface CustomerOption {
  id: string;
  code: string;
  name: string;
}

interface NetworkOption {
  code: string;
  name: string;
}

/** A foreign currency with a published rate, so a commission can be typed in it. */
export interface ForeignRateOption {
  code: string;
  name: string;
  buyRate: string;
}

interface Props {
  branches: BranchOption[];
  customers: CustomerOption[];
  /** Active networks, in the order the company set. */
  networks: NetworkOption[];
  /** Currencies with a published rate; empty means only UGX and % are offered. */
  foreignRates: ForeignRateOption[];
  /** The transaction being corrected; a fresh entry starts blank. */
  initial?: MomoFormValues;
  /** Correcting a recorded transaction: a reason is required and shown. */
  correcting?: boolean;
  /** The reader's own float, so the form can show what is left on this wallet. */
  floatPositions?: StaffFloatPosition[];
  open: boolean;
  saving: boolean;
  onOpenChange: (open: boolean) => void;
  onSave: (values: MomoFormValues, reason?: string) => void;
}

/** Records one manual agency transaction, with a live preview. */
export function MomoDialog({
  branches,
  customers,
  networks,
  foreignRates,
  initial,
  correcting = false,
  floatPositions,
  open,
  saving,
  onOpenChange,
  onSave,
}: Props) {
  // A correction opens on the recorded values, so only what was wrong changes;
  // a fresh entry still starts blank. The amount is shown in the unit it was
  // paid in, which is the currency the record keeps.
  const initialUnit: "ugx" | "foreign" =
    initial && initial.currency !== BASE_CURRENCY && initial.foreignAmount ? "foreign" : "ugx";
  const [network, setNetwork] = useState(initial?.network ?? networks[0]?.code ?? "");
  const [type, setType] = useState<(typeof MOMO_TYPES)[number]>(initial?.type ?? "deposit");
  const [amount, setAmount] = useState(
    initial
      ? initialUnit === "foreign"
        ? (initial.foreignAmount ?? "")
        : toDecimalString(initial.amount)
      : "",
  );
  // Commission is normally a rate of the amount (3 % on MPESA and Airtel Money
  // withdrawals), so the field opens in percentage mode; a flat fee is one click
  // away, and either way the recorded commission is always the money itself.
  const [commission, setCommission] = useState(
    initial ? (commissionPercentOf(initial.amount, initial.commission) ?? "") : "",
  );
  // The amount can be typed in USD or in a published foreign currency; the
  // commission is always a percentage of the base currency amount.
  const [amountUnit, setAmountUnit] = useState<"ugx" | "foreign">(
    initial ? initialUnit : foreignRates.length > 0 ? "foreign" : "ugx",
  );
  const [foreignCode, setForeignCode] = useState(
    initial && initial.currency !== BASE_CURRENCY
      ? initial.currency
      : (foreignRates[0]?.code ?? ""),
  );
  const [branchId, setBranchId] = useState(initial?.branchId ?? branches[0]?.id ?? "");
  const [customerId, setCustomerId] = useState(initial?.customerId ?? NONE);
  const [customerRef, setCustomerRef] = useState(initial?.customerRef ?? "");
  const [networkRef, setNetworkRef] = useState(initial?.networkRef ?? "");
  const [notes, setNotes] = useState(initial?.notes ?? "");
  const [entryDate, setEntryDate] = useState(initial?.entryDate ?? todayUtcDate());
  const [reason, setReason] = useState("");
  const [error, setError] = useState<string | null>(null);

  // The branch list loads after this dialog mounts; adopt the only branch then.
  useEffect(() => {
    const first = branches[0];
    if (!branchId && first) setBranchId(first.id);
  }, [branches, branchId]);

  // Networks load asynchronously too, and an inactive one may have been removed
  // from the list since this form opened. A correction keeps the recorded
  // network instead of silently swapping in another: the database reports it if
  // that network is switched off.
  useEffect(() => {
    if (correcting) return;
    if (!networks.some((option) => option.code === network)) setNetwork(networks[0]?.code ?? "");
  }, [networks, network, correcting]);

  const foreignRate = foreignRates.find((option) => option.code === foreignCode);
  const floatLeft = floatPositions?.find(
    (position) =>
      position.network === network &&
      position.currency === (amountUnit === "foreign" ? foreignCode : BASE_CURRENCY),
  );
  // A foreign amount is converted once, at the published buy rate, so the
  // preview, the validation and the saved base amount all agree.
  const parsedAmount =
    amountUnit === "foreign"
      ? foreignRate && amount.trim() !== ""
        ? ugxValueOfForeign(amount, foreignRate.buyRate, foreignRate.code)
        : null
      : parseLedgerAmount(amount);
  const percentCommission =
    parsedAmount && commission.trim() !== ""
      ? commissionForPercent(parsedAmount, commission)
      : null;
  const parsedCommission = commission.trim() === "" ? money(0n, BASE_CURRENCY) : percentCommission;
  const commissionPercentLabel = percentCommission ? commission.trim() : null;
  const showPreview =
    parsedAmount !== null &&
    parsedAmount.minor > 0n &&
    parsedCommission !== null &&
    parsedCommission.minor >= 0n &&
    (type !== "withdrawal" || parsedCommission.minor < parsedAmount.minor);
  const cashMovement = showPreview ? momoCashMovement(type, parsedAmount, parsedCommission) : null;
  // A foreign amount is shown back in the currency the customer paid, so the
  // preview and the receipt never present a foreign deposit in the base currency.
  const foreignAmounts =
    amountUnit === "foreign" && foreignRate && parsedAmount && parsedCommission
      ? momoForeignAmounts({
          type,
          amount: parsedAmount,
          commission: parsedCommission,
          currency: foreignCode,
          rate: foreignRate.buyRate,
        })
      : null;

  function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (correcting) {
      const parsedReason = momoReversalSchema.safeParse({ reason });
      if (!parsedReason.success) {
        setError(
          parsedReason.error.issues[0]?.message ?? "Give a short reason for the correction.",
        );
        return;
      }
    }
    if (amountUnit === "foreign" && !parsedAmount) {
      setError(`Enter a ${foreignCode || "foreign"} amount, for example 100.`);
      return;
    }
    if (commission.trim() !== "" && !percentCommission) {
      setError("Enter a commission rate between 0 and 100, for example 3.");
      return;
    }
    const parsed = momoSchema.safeParse({
      network,
      type,
      currency: amountUnit === "foreign" ? foreignCode : BASE_CURRENCY,
      foreignAmount: amountUnit === "foreign" ? amount.trim() : "",
      amount: parsedAmount ? toDecimalString(parsedAmount) : amount,
      commission: parsedCommission ? toDecimalString(parsedCommission) : "0",
      branchId,
      customerId: customerId === NONE ? "" : customerId,
      customerRef,
      networkRef,
      notes,
      entryDate,
    });
    if (!parsed.success) {
      setError(parsed.error.issues[0]?.message ?? "Check the form and try again.");
      return;
    }
    const parsedAmountValue = parseLedgerAmount(parsed.data.amount);
    const parsedCommissionValue = parseLedgerAmount(parsed.data.commission);
    if (!parsedAmountValue || !parsedCommissionValue) {
      setError("Enter a valid amount.");
      return;
    }
    setError(null);
    onSave(
      {
        network: parsed.data.network,
        type: parsed.data.type,
        currency: parsed.data.currency,
        foreignAmount: parsed.data.currency === BASE_CURRENCY ? null : parsed.data.foreignAmount,
        rate: parsed.data.currency === BASE_CURRENCY ? null : (foreignRate?.buyRate ?? null),
        amount: parsedAmountValue,
        commission: parsedCommissionValue,
        branchId: parsed.data.branchId,
        customerId: parsed.data.customerId === "" ? null : parsed.data.customerId,
        customerRef: parsed.data.customerRef,
        networkRef: parsed.data.networkRef,
        notes: parsed.data.notes,
        entryDate: parsed.data.entryDate,
      },
      correcting ? reason.trim() : undefined,
    );
  }

  const selectedCustomer = customers.find((customer) => customer.id === customerId);

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="sm:max-w-lg">
        <form onSubmit={handleSubmit} className="space-y-4">
          <DialogHeader>
            <DialogTitle>
              {correcting ? "Correct mobile money transaction" : "Record mobile money transaction"}
            </DialogTitle>
            <DialogDescription>
              {correcting
                ? "The original is reversed and this corrected entry is posted in its place. Nothing is deleted, so the ledger keeps both."
                : "Deposits take in cash against float; withdrawals pay out cash against float."}
            </DialogDescription>
          </DialogHeader>

          <FormError message={error} />

          <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <div className="space-y-2">
              <Label>Type</Label>
              <Select
                value={type}
                onValueChange={(value) => setType(value as "deposit" | "withdrawal")}
              >
                <SelectTrigger aria-label="Transaction type">
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  {MOMO_TYPES.map((value) => (
                    <SelectItem key={value} value={value}>
                      {MOMO_TYPE_LABELS[value]}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-2">
              <Label>Network</Label>
              <Select value={network} onValueChange={setNetwork}>
                <SelectTrigger aria-label="Network">
                  <SelectValue placeholder="Choose a network" />
                </SelectTrigger>
                <SelectContent>
                  {networks.map((option) => (
                    <SelectItem key={option.code} value={option.code}>
                      {option.name}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
              {networks.length === 0 && (
                <p className="text-xs text-destructive">
                  No network is switched on. A manager can add one under Mobile money networks.
                </p>
              )}
            </div>
          </div>

          <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <div className="space-y-2">
              <div className="flex items-center justify-between gap-2">
                <Label htmlFor="momo-amount">
                  Amount ({amountUnit === "foreign" ? (foreignRate?.code ?? "foreign") : BASE_CURRENCY})
                </Label>
                {foreignRates.length > 0 && (
                  <div className="flex gap-1" role="group" aria-label="Amount currency">
                    <Button
                      type="button"
                      size="sm"
                      variant={amountUnit === "foreign" ? "default" : "outline"}
                      aria-pressed={amountUnit === "foreign"}
                      onClick={() => {
                        setAmountUnit("foreign");
                        setAmount("");
                      }}
                    >
                      {foreignRate?.code ?? "USD"}
                    </Button>
                    <Button
                      type="button"
                      size="sm"
                      variant={amountUnit === "ugx" ? "default" : "outline"}
                      aria-pressed={amountUnit === "ugx"}
                      onClick={() => {
                        setAmountUnit("ugx");
                        setAmount("");
                      }}
                    >
                      Other
                    </Button>
                  </div>
                )}
              </div>
              <Input
                id="momo-amount"
                value={amount}
                onChange={(event) => setAmount(event.target.value)}
                inputMode="decimal"
                placeholder={amountUnit === "foreign" ? "100" : "100000"}
                required
              />
              {amountUnit === "foreign" && foreignRates.length > 0 && (
                <Select value={foreignCode} onValueChange={setForeignCode}>
                  <SelectTrigger aria-label="Amount currency code">
                    <SelectValue />
                  </SelectTrigger>
                  <SelectContent>
                    {foreignRates.map((option) => (
                      <SelectItem key={option.code} value={option.code}>
                        {option.code} · {option.name}
                      </SelectItem>
                    ))}
                  </SelectContent>
                </Select>
              )}
              {amountUnit === "foreign" && parsedAmount && (
                <p className="text-xs text-muted-foreground">
                  {`${amount.trim()} ${foreignRate?.code ?? ""} is ${formatMoney(parsedAmount)} at ${formatRate(foreignRate?.buyRate ?? "0")}`}
                </p>
              )}
            </div>
            <div className="space-y-2">
              <Label htmlFor="momo-commission">Commission % (optional)</Label>
              <Input
                id="momo-commission"
                value={commission}
                onChange={(event) => setCommission(event.target.value)}
                inputMode="decimal"
                placeholder="3"
                aria-describedby="momo-commission-hint"
              />
              <p id="momo-commission-hint" className="text-xs text-muted-foreground">
                {percentCommission && parsedAmount
                  ? foreignAmounts
                    ? `${commissionPercentLabel}% = ${formatMoney(foreignAmounts.commission)} (${formatMoney(percentCommission)}) taken from ${formatMoney(foreignAmounts.amount)}`
                    : `${commissionPercentLabel}% = ${formatMoney(percentCommission)} taken from ${formatMoney(parsedAmount)}`
                  : "Type the rate, e.g. 3 for 3% of the amount. Leave blank for none."}
              </p>
            </div>
          </div>

          <div className="space-y-2">
            <Label>Branch</Label>
            <Select value={branchId} onValueChange={setBranchId}>
              <SelectTrigger aria-label="Branch">
                <SelectValue placeholder="Select a branch" />
              </SelectTrigger>
              <SelectContent>
                {branches.map((branch) => (
                  <SelectItem key={branch.id} value={branch.id}>
                    {branch.code} · {branch.name}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>

          <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <div className="space-y-2">
              <Label>Customer</Label>
              <Select value={customerId} onValueChange={setCustomerId}>
                <SelectTrigger aria-label="Customer">
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value={NONE}>Walk-in (no record)</SelectItem>
                  {customers.map((customer) => (
                    <SelectItem key={customer.id} value={customer.id}>
                      {customer.code} · {customer.name}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-2">
              <Label htmlFor="momo-customer-ref">Customer reference</Label>
              <Input
                id="momo-customer-ref"
                value={customerRef}
                onChange={(event) => setCustomerRef(event.target.value)}
                maxLength={80}
                placeholder={selectedCustomer ? selectedCustomer.name : "Phone or name"}
                disabled={customerId !== NONE}
              />
            </div>
          </div>

          <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <div className="space-y-2">
              <Label htmlFor="momo-network-ref">Network reference</Label>
              <Input
                id="momo-network-ref"
                value={networkRef}
                onChange={(event) => setNetworkRef(event.target.value)}
                maxLength={40}
                placeholder="As typed on the phone"
              />
              <p className="text-xs text-muted-foreground">
                Entered manually — not verified with the network.
              </p>
            </div>
            <div className="space-y-2">
              <Label htmlFor="momo-date">Entry date</Label>
              <Input
                id="momo-date"
                type="date"
                value={entryDate}
                onChange={(event) => setEntryDate(event.target.value)}
                max={todayUtcDate()}
                required
              />
            </div>
          </div>

          <div className="space-y-2">
            <Label htmlFor="momo-notes">Notes</Label>
            <Textarea
              id="momo-notes"
              value={notes}
              onChange={(event) => setNotes(event.target.value)}
              maxLength={300}
              rows={2}
              placeholder="Optional"
            />
          </div>

          {correcting && (
            <div className="space-y-2 rounded-md border border-destructive/30 bg-destructive/5 px-3 py-2">
              <Label htmlFor="momo-correction-reason">Reason for the correction</Label>
              <Textarea
                id="momo-correction-reason"
                value={reason}
                onChange={(event) => setReason(event.target.value)}
                maxLength={300}
                rows={2}
                placeholder="Wrong amount entered"
                required
              />
              <p className="text-xs text-muted-foreground">
                At least 4 characters. Stored with the cancelling entry so auditors can see why the
                original was replaced.
              </p>
            </div>
          )}

          {showPreview && cashMovement && (
            <div className="rounded-md border bg-muted/40 px-3 py-2 text-sm">
              <div className="flex justify-between">
                <span className="text-muted-foreground">
                  {type === "deposit" ? "Cash received" : "Give the customer"}
                </span>
                <span className="tabular font-semibold">
                  {formatMoney(foreignAmounts?.cash ?? cashMovement)}
                </span>
              </div>
              <div className="flex justify-between">
                <span className="text-muted-foreground">
                  Float {type === "deposit" ? "pays out" : "receives"}
                </span>
                <span className="tabular font-medium">
                  {formatMoney(foreignAmounts?.amount ?? parsedAmount)}
                </span>
              </div>
              {(parsedCommission?.minor ?? 0n) > 0n && (
                <div className="flex justify-between">
                  <span className="text-muted-foreground">
                    Commission income{commissionPercentLabel ? ` (${commissionPercentLabel}%)` : ""}
                  </span>
                  <span className="tabular font-medium">
                    {formatMoney(foreignAmounts?.commission ?? parsedCommission)}
                  </span>
                </div>
              )}
              {floatLeft && (
                <div className="flex justify-between">
                  <span className="text-muted-foreground">Your float left on this wallet</span>
                  <span className="tabular font-medium">{formatMoney(floatLeft.remaining)}</span>
                </div>
              )}
            </div>
          )}

          <DialogFooter>
            <Button type="button" variant="outline" onClick={() => onOpenChange(false)}>
              Cancel
            </Button>
            <Button type="submit" disabled={saving || !network}>
              {correcting
                ? saving
                  ? "Saving correction…"
                  : "Save correction"
                : saving
                  ? "Recording…"
                  : "Record transaction"}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}
