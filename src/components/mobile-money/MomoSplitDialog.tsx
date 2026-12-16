import { useEffect, useMemo, useRef, useState, type FormEvent } from "react";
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
import { formatMoney, money, parseMoney, sum, toDecimalString } from "@/domain/money";
import { momoSplitSchema, commissionForPercent } from "@/domain/momo";
import { parseLedgerAmount } from "@/domain/ledger";
import { formatRate, ugxValueOfForeign } from "@/domain/forex";
import { BASE_CURRENCY } from "@/domain/currency";
import { todayUtcDate } from "@/domain/date";
import type { Money } from "@/domain/money";
import type { RecordMomoSplitInput } from "@/services/momo.service";

const NONE = "__none";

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

/** A foreign currency with a published rate, so the foreign leg can be valued. */
export interface SplitRateOption {
  code: string;
  name: string;
  buyRate: string;
}

interface LineDraft {
  id: number;
  currency: string;
  amount: string;
}

interface Props {
  branches: BranchOption[];
  customers: CustomerOption[];
  networks: NetworkOption[];
  foreignRates: SplitRateOption[];
  open: boolean;
  saving: boolean;
  onOpenChange: (open: boolean) => void;
  onSave: (input: Omit<RecordMomoSplitInput, "idempotencyKey">) => void;
}

/**
 * A withdrawal paid in two or more currencies, recorded as one transaction.
 * The commission is one percentage of the total base value and is taken from
 * the first leg. Each leg debits the network's mobile money float and pays
 * out of its cash float, so the cash float goes down.
 */
export function MomoSplitDialog({
  branches,
  customers,
  networks,
  foreignRates,
  open,
  saving,
  onOpenChange,
  onSave,
}: Props) {
  const nextLineId = useRef(2);
  const [network, setNetwork] = useState(networks[0]?.code ?? "");
  const [lines, setLines] = useState<LineDraft[]>(() => [
    { id: 0, currency: BASE_CURRENCY, amount: "" },
    { id: 1, currency: foreignRates[0]?.code ?? "", amount: "" },
  ]);
  const [commission, setCommission] = useState("");
  const [branchId, setBranchId] = useState(branches[0]?.id ?? "");
  const [customerId, setCustomerId] = useState(NONE);
  const [customerRef, setCustomerRef] = useState("");
  const [networkRef, setNetworkRef] = useState("");
  const [notes, setNotes] = useState("");
  const [entryDate, setEntryDate] = useState(todayUtcDate());
  const [error, setError] = useState<string | null>(null);

  // Branches and networks load asynchronously; adopt the first one when it arrives.
  useEffect(() => {
    if (!branchId && branches[0]) setBranchId(branches[0].id);
  }, [branches, branchId]);
  // Published rates also load asynchronously; fill the first foreign line once they arrive.
  useEffect(() => {
    if (!foreignRates[0]) return;
    setLines((current) => {
      const second = current[1];
      if (!second || second.currency !== "") return current;
      return current.map((line, index) =>
        index === 1 ? { ...line, currency: foreignRates[0]?.code ?? "" } : line,
      );
    });
  }, [foreignRates]);
  useEffect(() => {
    if (!networks.some((option) => option.code === network)) {
      setNetwork(networks[0]?.code ?? "");
    }
  }, [networks, network]);

  const availableCurrencies = useMemo(() => {
    const seen = new Set<string>();
    const options: { code: string; name: string }[] = [];
    for (const code of [BASE_CURRENCY, ...foreignRates.map((rate) => rate.code)]) {
      if (seen.has(code)) continue;
      seen.add(code);
      const rate = foreignRates.find((option) => option.code === code);
      options.push({ code, name: code === BASE_CURRENCY ? BASE_CURRENCY : (rate?.name ?? code) });
    }
    return options;
  }, [foreignRates]);

  const unusedCurrencies = availableCurrencies.filter(
    (option) => !lines.some((line) => line.currency === option.code),
  );

  const rateFor = (currency: string) => foreignRates.find((option) => option.code === currency);

  function lineUsdValue(line: LineDraft): Money | null {
    if (!line.currency || line.amount.trim() === "") return null;
    if (line.currency === BASE_CURRENCY) {
      const parsed = parseLedgerAmount(line.amount);
      return parsed && parsed.minor > 0n ? parsed : null;
    }
    const rate = rateFor(line.currency);
    if (!rate) return null;
    const value = ugxValueOfForeign(line.amount, rate.buyRate, line.currency);
    return value && value.minor > 0n ? value : null;
  }

  const lineValues = lines.map((line) => lineUsdValue(line));
  const totalUsd =
    lines.length >= 2 && lineValues.every((value): value is Money => value !== null)
      ? sum(lineValues, BASE_CURRENCY)
      : null;
  const commissionAmount =
    totalUsd && commission.trim() !== "" ? commissionForPercent(totalUsd, commission) : null;

  function updateLine(id: number, patch: Partial<Pick<LineDraft, "currency" | "amount">>) {
    setLines((current) =>
      current.map((line) => (line.id === id ? { ...line, ...patch } : line)),
    );
  }

  function addLine() {
    const next = unusedCurrencies[0];
    if (!next) return;
    setLines((current) => [
      ...current,
      { id: nextLineId.current++, currency: next.code, amount: "" },
    ]);
  }

  function removeLine(id: number) {
    setLines((current) => (current.length <= 2 ? current : current.filter((line) => line.id !== id)));
  }

  function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (lines.length < 2) {
      setError("Enter at least two currencies for a split withdrawal.");
      return;
    }
    if (lines.some((line) => !line.currency)) {
      setError("Choose a currency for each line.");
      return;
    }
    if (new Set(lines.map((line) => line.currency)).size !== lines.length) {
      setError("Each currency can appear only once.");
      return;
    }
    for (const line of lines) {
      if (line.currency !== BASE_CURRENCY && !rateFor(line.currency)) {
        setError(`There is no published rate for ${line.currency} yet. Ask a manager to publish one.`);
        return;
      }
      if (!lineUsdValue(line)) {
        setError(`Enter an amount greater than zero for ${line.currency}.`);
        return;
      }
    }
    if (commission.trim() !== "" && !commissionAmount) {
      setError("Enter a commission rate between 0 and 100, for example 3.");
      return;
    }
    if (commissionAmount && totalUsd && commissionAmount.minor >= totalUsd.minor) {
      setError("The commission must be less than the total USD value.");
      return;
    }
    const commissionValue =
      commission.trim() === "" ? money(0n, BASE_CURRENCY) : commissionAmount;
    if (!commissionValue) {
      setError("Enter a commission rate between 0 and 100, for example 3.");
      return;
    }
    const parsed = momoSplitSchema.safeParse({
      network,
      lines: lines.map((line) => ({ currency: line.currency, amount: line.amount.trim() })),
      commission: toDecimalString(commissionValue),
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
    const commissionParsed = parseLedgerAmount(parsed.data.commission);
    if (!commissionParsed) {
      setError("Enter a valid amount.");
      return;
    }
    setError(null);
    onSave({
      network: parsed.data.network,
      branchId: parsed.data.branchId,
      lines: parsed.data.lines.map((line) => ({
        currency: line.currency,
        amount: toDecimalString(parseMoney(line.amount, line.currency)),
      })),
      commission: commissionParsed,
      customerId: parsed.data.customerId === "" ? null : parsed.data.customerId,
      customerRef: parsed.data.customerRef,
      networkRef: parsed.data.networkRef,
      notes: parsed.data.notes,
      entryDate: parsed.data.entryDate,
    });
  }

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="max-h-[90vh] overflow-y-auto sm:max-w-lg">
        <form onSubmit={handleSubmit} className="space-y-4">
          <DialogHeader>
            <DialogTitle>Split withdrawal in two or more currencies</DialogTitle>
            <DialogDescription>
              One transaction. Each currency debits the network&apos;s mobile money float and pays
              out of its cash float. The commission is charged once on the total {BASE_CURRENCY}{" "}
              value.
            </DialogDescription>
          </DialogHeader>

          <div className="grid grid-cols-2 gap-3">
            <div className="space-y-1.5">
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
            </div>
            <div className="space-y-1.5">
              <Label>Branch</Label>
              <Select value={branchId} onValueChange={setBranchId}>
                <SelectTrigger aria-label="Branch">
                  <SelectValue placeholder="Choose a branch" />
                </SelectTrigger>
                <SelectContent>
                  {branches.map((option) => (
                    <SelectItem key={option.id} value={option.id}>
                      {option.name}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
          </div>

          <div className="space-y-2">
            <div className="flex items-center justify-between">
              <Label>Paid in currencies</Label>
              <Button
                type="button"
                variant="outline"
                size="sm"
                onClick={addLine}
                disabled={unusedCurrencies.length === 0}
                title={
                  unusedCurrencies.length === 0
                    ? "Publish a rate for another currency to add it"
                    : "Add another currency"
                }
              >
                Add currency
              </Button>
            </div>
            {foreignRates.length === 0 && (
              <p className="text-xs text-muted-foreground">
                No foreign exchange rate is published. Ask a manager to publish a rate before
                recording a split in another currency.
              </p>
            )}
            {lines.map((line, index) => {
              const rate = rateFor(line.currency);
              const usd = lineUsdValue(line);
              return (
                <div key={line.id} className="space-y-1">
                  <div className="flex gap-2">
                    <Select
                      value={line.currency}
                      onValueChange={(value) => updateLine(line.id, { currency: value, amount: "" })}
                    >
                      <SelectTrigger
                        aria-label={`Currency for line ${index + 1}`}
                        className="w-28"
                      >
                        <SelectValue placeholder="Currency" />
                      </SelectTrigger>
                      <SelectContent>
                        {availableCurrencies.map((option) => (
                          <SelectItem
                            key={option.code}
                            value={option.code}
                            disabled={
                              option.code !== line.currency &&
                              lines.some(
                                (other) => other.id !== line.id && other.currency === option.code,
                              )
                            }
                          >
                            {option.code}
                          </SelectItem>
                        ))}
                      </SelectContent>
                    </Select>
                    <Input
                      aria-label={`Amount in ${line.currency || "currency"}`}
                      inputMode="decimal"
                      value={line.amount}
                      onChange={(event) => updateLine(line.id, { amount: event.target.value })}
                      placeholder={line.currency === BASE_CURRENCY ? "100.00" : "100"}
                    />
                    <Button
                      type="button"
                      variant="ghost"
                      size="sm"
                      onClick={() => removeLine(line.id)}
                      disabled={lines.length <= 2}
                      title={
                        lines.length <= 2
                          ? "A split needs at least two currencies"
                          : "Remove this currency"
                      }
                    >
                      Remove
                    </Button>
                  </div>
                  {line.currency && line.currency !== BASE_CURRENCY && (
                    <p className="text-xs text-muted-foreground">
                      {rate
                        ? `${line.currency} at ${formatRate(rate.buyRate)} ${BASE_CURRENCY} per ${line.currency}${usd ? ` = ${formatMoney(usd)}` : ""}`
                        : `No published rate for ${line.currency}.`}
                    </p>
                  )}
                </div>
              );
            })}
          </div>

          <div className="grid grid-cols-2 gap-3">
            <div className="space-y-1.5">
              <Label htmlFor="split-commission">Commission (%)</Label>
              <Input
                id="split-commission"
                inputMode="decimal"
                value={commission}
                onChange={(event) => setCommission(event.target.value)}
                placeholder="3"
              />
            </div>
            <div className="space-y-1.5">
              <Label>Date</Label>
              <Input
                type="date"
                value={entryDate}
                max={todayUtcDate()}
                onChange={(event) => setEntryDate(event.target.value)}
              />
            </div>
          </div>

          <div className="space-y-1 rounded-md border border-border bg-muted/40 p-3 text-sm">
            {lines.map((line, index) => {
              const usd = lineValues[index];
              return usd ? (
                <p key={line.id} className="text-muted-foreground">
                  {line.currency} value: {formatMoney(usd)}
                </p>
              ) : null;
            })}
            {totalUsd && <p>Total {BASE_CURRENCY} value: {formatMoney(totalUsd)}</p>}
            {commissionAmount && <p>Commission: {formatMoney(commissionAmount)}</p>}
            {!totalUsd && (
              <p className="text-muted-foreground">
                Enter an amount for every currency to see the total.
              </p>
            )}
          </div>

          <div className="grid grid-cols-2 gap-3">
            <div className="space-y-1.5">
              <Label>Customer</Label>
              <Select value={customerId} onValueChange={setCustomerId}>
                <SelectTrigger aria-label="Customer">
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value={NONE}>No customer</SelectItem>
                  {customers.map((option) => (
                    <SelectItem key={option.id} value={option.id}>
                      {option.name}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-1.5">
              <Label htmlFor="split-network-ref">Network reference</Label>
              <Input
                id="split-network-ref"
                value={networkRef}
                onChange={(event) => setNetworkRef(event.target.value)}
              />
            </div>
          </div>

          <div className="space-y-1.5">
            <Label htmlFor="split-customer-ref">Customer reference</Label>
            <Input
              id="split-customer-ref"
              value={customerRef}
              onChange={(event) => setCustomerRef(event.target.value)}
            />
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="split-notes">Notes</Label>
            <Textarea
              id="split-notes"
              value={notes}
              onChange={(event) => setNotes(event.target.value)}
              rows={2}
            />
          </div>

          <FormError message={error} />

          <DialogFooter>
            <Button type="button" variant="outline" onClick={() => onOpenChange(false)}>
              Cancel
            </Button>
            <Button type="submit" disabled={saving || availableCurrencies.length < 2}>
              {saving ? "Recording…" : "Record split withdrawal"}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}
