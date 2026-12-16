import { useState, type FormEvent } from "react";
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
import { momoPendingSchema, momoReversalSchema, commissionForPercent } from "@/domain/momo";
import { parseLedgerAmount } from "@/domain/ledger";
import { BASE_CURRENCY } from "@/domain/currency";
import type { Money } from "@/domain/money";
import type { CreatePendingMomoInput } from "@/services/momo.service";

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

/**
 * Holds a base currency withdrawal until the customer comes to collect it. Nothing is
 * posted now: the float and cash move only when the collection is confirmed.
 */
export function HoldWithdrawalDialog({
  branches,
  customers,
  networks,
  open,
  saving,
  onOpenChange,
  onSave,
}: {
  branches: BranchOption[];
  customers: CustomerOption[];
  networks: NetworkOption[];
  open: boolean;
  saving: boolean;
  onOpenChange: (open: boolean) => void;
  onSave: (input: CreatePendingMomoInput) => void;
}) {
  const [network, setNetwork] = useState(networks[0]?.code ?? "");
  const [amount, setAmount] = useState("");
  const [commission, setCommission] = useState("");
  const [branchId, setBranchId] = useState(branches[0]?.id ?? "");
  const [customerId, setCustomerId] = useState(NONE);
  const [customerRef, setCustomerRef] = useState("");
  const [networkRef, setNetworkRef] = useState("");
  const [notes, setNotes] = useState("");
  const [error, setError] = useState<string | null>(null);

  const amountValue = parseLedgerAmount(amount);
  const commissionAmount: Money | null =
    amountValue && commission.trim() !== ""
      ? commissionForPercent(money(amountValue.minor, BASE_CURRENCY), commission)
      : null;

  function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (commission.trim() !== "" && !commissionAmount) {
      setError("Enter a commission rate between 0 and 100, for example 3.");
      return;
    }
    const commissionValue = commissionAmount ?? money(0n, BASE_CURRENCY);
    const parsed = momoPendingSchema.safeParse({
      network,
      amount,
      commission: toDecimalString(commissionValue),
      branchId,
      customerId: customerId === NONE ? "" : customerId,
      customerRef,
      networkRef,
      notes,
    });
    if (!parsed.success) {
      setError(parsed.error.issues[0]?.message ?? "Check the form and try again.");
      return;
    }
    const amountParsed = parseLedgerAmount(parsed.data.amount);
    const commissionParsed = parseLedgerAmount(parsed.data.commission);
    if (!amountParsed || !commissionParsed) {
      setError("Enter a valid amount.");
      return;
    }
    setError(null);
    onSave({
      network: parsed.data.network,
      branchId: parsed.data.branchId,
      amount: amountParsed as Money,
      commission: commissionParsed as Money,
      customerId: parsed.data.customerId === "" ? null : parsed.data.customerId,
      customerRef: parsed.data.customerRef,
      networkRef: parsed.data.networkRef,
      notes: parsed.data.notes,
    });
  }

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="sm:max-w-lg">
        <form onSubmit={handleSubmit} className="space-y-4">
          <DialogHeader>
            <DialogTitle>Hold a withdrawal for collection</DialogTitle>
            <DialogDescription>
              Use this when the customer will collect the cash later. Nothing is posted to the
              ledger until you confirm the collection.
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
              <Label htmlFor="hold-amount">Amount in {BASE_CURRENCY}</Label>
              <Input
                id="hold-amount"
                inputMode="decimal"
                value={amount}
                onChange={(event) => setAmount(event.target.value)}
                placeholder="100.00"
              />
            </div>
            <div className="space-y-1.5">
              <Label htmlFor="hold-commission">Commission (%)</Label>
              <Input
                id="hold-commission"
                inputMode="decimal"
                value={commission}
                onChange={(event) => setCommission(event.target.value)}
                placeholder="3"
              />
            </div>
          </div>

          <div className="rounded-md border border-border bg-muted/40 p-3 text-sm">
            {commissionAmount ? (
              <p>
                Commission {formatMoney(commissionAmount)} · customer receives{" "}
                {formatMoney(money((amountValue?.minor ?? 0n) - commissionAmount.minor, BASE_CURRENCY))}
              </p>
            ) : (
              <p className="text-muted-foreground">Enter an amount to see what the customer receives.</p>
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
              <Label htmlFor="hold-network-ref">Network reference</Label>
              <Input
                id="hold-network-ref"
                value={networkRef}
                onChange={(event) => setNetworkRef(event.target.value)}
              />
            </div>
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="hold-customer-ref">Customer reference</Label>
            <Input
              id="hold-customer-ref"
              value={customerRef}
              onChange={(event) => setCustomerRef(event.target.value)}
            />
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="hold-notes">Notes</Label>
            <Textarea
              id="hold-notes"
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
              {saving ? "Holding…" : "Hold withdrawal"}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}

/** Drops a held withdrawal. Asks for a reason so the cancellation is explained later. */
export function CancelPendingDialog({
  open,
  saving,
  onOpenChange,
  onConfirm,
}: {
  open: boolean;
  saving: boolean;
  onOpenChange: (open: boolean) => void;
  onConfirm: (reason: string) => void;
}) {
  const [reason, setReason] = useState("");
  const [error, setError] = useState<string | null>(null);

  function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const parsed = momoReversalSchema.safeParse({ reason });
    if (!parsed.success) {
      setError(parsed.error.issues[0]?.message ?? "Give a short reason for cancelling.");
      return;
    }
    setError(null);
    onConfirm(parsed.data.reason);
  }

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="sm:max-w-md">
        <form onSubmit={handleSubmit} className="space-y-4">
          <DialogHeader>
            <DialogTitle>Cancel this held withdrawal?</DialogTitle>
            <DialogDescription>
              Nothing was posted, so nothing is reversed. The request is closed and kept for audit.
            </DialogDescription>
          </DialogHeader>

          <FormError message={error} />

          <div className="space-y-2">
            <Label htmlFor="cancel-pending-reason">Reason</Label>
            <Textarea
              id="cancel-pending-reason"
              value={reason}
              onChange={(event) => setReason(event.target.value)}
              maxLength={300}
              rows={3}
              placeholder="Customer did not come back"
              required
            />
          </div>

          <DialogFooter>
            <Button type="button" variant="outline" onClick={() => onOpenChange(false)}>
              Keep it held
            </Button>
            <Button type="submit" variant="destructive" disabled={saving}>
              {saving ? "Cancelling…" : "Cancel withdrawal"}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}
