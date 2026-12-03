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
 * A withdrawal paid partly in UGX and partly in a foreign currency, recorded as
 * one transaction. The commission is one percentage of the total UGX value and
 * is taken from the UGX leg; each float is debited for what it paid out.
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
  const [network, setNetwork] = useState(networks[0]?.code ?? "");
  const [foreignCode, setForeignCode] = useState(
    foreignRates.find((option) => option.code === "USD")?.code ?? foreignRates[0]?.code ?? "",
  );
  const [foreignAmount, setForeignAmount] = useState("");
  const [ugxAmount, setUgxAmount] = useState("");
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
  // Published rates also load asynchronously; default to USD once they arrive.
  useEffect(() => {
    if (foreignRates.some((option) => option.code === foreignCode)) return;
    setForeignCode(
      foreignRates.find((option) => option.code === "USD")?.code ?? foreignRates[0]?.code ?? "",
    );
  }, [foreignRates, foreignCode]);
  useEffect(() => {
    if (!networks.some((option) => option.code === network)) {
      setNetwork(networks[0]?.code ?? "");
    }
  }, [networks, network]);

  const foreignRate = foreignRates.find((option) => option.code === foreignCode);
  // The foreign leg is valued once, at the published buy rate, exactly as the
  // database does, so the preview and the saved UGX amounts agree.
  const foreignUgx =
    foreignRate && foreignAmount.trim() !== ""
      ? ugxValueOfForeign(foreignAmount, foreignRate.buyRate)
      : null;
  const ugxLeg = parseLedgerAmount(ugxAmount);
  const totalUgx = ugxLeg && foreignUgx ? money(ugxLeg.minor + foreignUgx.minor, BASE_CURRENCY) : null;
  const commissionAmount =
    totalUgx && commission.trim() !== "" ? commissionForPercent(totalUgx, commission) : null;

  function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!foreignRate) {
      setError("Choose a foreign currency that has a published rate.");
      return;
    }
    if (commission.trim() !== "" && !commissionAmount) {
      setError("Enter a commission rate between 0 and 100, for example 3.");
      return;
    }
    if (commissionAmount && totalUgx && commissionAmount.minor >= totalUgx.minor) {
      setError("The commission must be less than the total UGX value.");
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
      foreignCurrency: foreignCode,
      foreignAmount: foreignAmount.trim(),
      ugxAmount,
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
    const ugxParsed = parseLedgerAmount(parsed.data.ugxAmount);
    const commissionParsed = parseLedgerAmount(parsed.data.commission);
    if (!ugxParsed || !commissionParsed) {
      setError("Enter a valid amount.");
      return;
    }
    setError(null);
    onSave({
      network: parsed.data.network,
      branchId: parsed.data.branchId,
      ugxAmount: ugxParsed as Money,
      commission: commissionParsed as Money,
      foreignCurrency: parsed.data.foreignCurrency,
      foreignAmount: parsed.data.foreignAmount,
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
            <DialogTitle>Split withdrawal in UGX and USD</DialogTitle>
            <DialogDescription>
              One transaction. Each float is debited for what it pays out, and the commission is
              charged once on the total UGX value.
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

          <div className="grid grid-cols-2 gap-3">
            <div className="space-y-1.5">
              <Label htmlFor="split-foreign-amount">Paid in {foreignCode || "foreign currency"}</Label>
              <div className="flex gap-2">
                <Select value={foreignCode} onValueChange={setForeignCode}>
                  <SelectTrigger aria-label="Foreign currency" className="w-24">
                    <SelectValue />
                  </SelectTrigger>
                  <SelectContent>
                    {foreignRates.map((option) => (
                      <SelectItem key={option.code} value={option.code}>
                        {option.code}
                      </SelectItem>
                    ))}
                  </SelectContent>
                </Select>
                <Input
                  id="split-foreign-amount"
                  inputMode="decimal"
                  value={foreignAmount}
                  onChange={(event) => setForeignAmount(event.target.value)}
                  placeholder="100"
                />
              </div>
            </div>
            <div className="space-y-1.5">
              <Label htmlFor="split-ugx-amount">Paid in UGX</Label>
              <Input
                id="split-ugx-amount"
                inputMode="decimal"
                value={ugxAmount}
                onChange={(event) => setUgxAmount(event.target.value)}
                placeholder="100000"
              />
            </div>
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
            {foreignRate && (
              <p className="text-muted-foreground">
                {foreignRate.code} valued at {formatRate(foreignRate.buyRate)} UGX per{" "}
                {foreignRate.code}.
              </p>
            )}
            {foreignUgx && <p>Foreign leg: {formatMoney(foreignUgx)}</p>}
            {totalUgx && <p>Total UGX value: {formatMoney(totalUgx)}</p>}
            {commissionAmount && <p>Commission: {formatMoney(commissionAmount)}</p>}
            {!totalUgx && (
              <p className="text-muted-foreground">Enter both amounts to see the total.</p>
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
            <Button type="submit" disabled={saving}>
              {saving ? "Recording…" : "Record split withdrawal"}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}
