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
import { BASE_CURRENCY, PRINCIPAL_CURRENCY, getCurrency } from "@/domain/currency";
import { formatMoney, money, toDecimalString, type Money } from "@/domain/money";
import { NETWORK_FLOAT_TYPES, parseAmount, type NetworkFloatType } from "@/domain/momoFloat";

export interface FundFloatValues {
  network: string;
  floatType: NetworkFloatType;
  currency: string;
  /** Positive decimal in `currency`. */
  amount: string;
  source: "cash" | "bank";
  branchId: string;
  note: string;
}

interface NetworkOption {
  code: string;
  name: string;
}

interface CurrencyOption {
  code: string;
  name: string;
}

interface BranchOption {
  id: string;
  code: string;
  name: string;
}

/**
 * Puts money into one network's float from cash or the bank. The entry is a
 * journal posting, so the float balance and the ledger move together; nothing
 * here keeps a second running total.
 */
export function FundFloatDialog({
  networks,
  currencies,
  branches,
  open,
  hidden = false,
  saving,
  balance,
  hasRate,
  onPublishRate,
  onOpenChange,
  onSave,
}: {
  networks: NetworkOption[];
  currencies: CurrencyOption[];
  branches: BranchOption[];
  open: boolean;
  /** Keeps the dialog mounted (so typed values survive) while another dialog is on top. */
  hidden?: boolean | undefined;
  saving: boolean;
  /** Current float balance for the chosen network, float type and currency, when known. */
  balance: (network: string, floatType: NetworkFloatType, currency: string) => Money | null;
  /** Whether the currency has a published buy rate; the base currency needs none. */
  hasRate: (currency: string) => boolean;
  /** Opens the publish rate dialog for the currency. Omit when the viewer cannot publish rates. */
  onPublishRate?: ((currency: string) => void) | undefined;
  onOpenChange: (open: boolean) => void;
  onSave: (values: FundFloatValues) => void;
}) {
  const [network, setNetwork] = useState(networks[0]?.code ?? "");
  const [floatType, setFloatType] = useState<NetworkFloatType>("mobile_money");
  const [currency, setCurrency] = useState(currencies[0]?.code ?? PRINCIPAL_CURRENCY);
  const [amount, setAmount] = useState("");
  const [source, setSource] = useState<"cash" | "bank">("cash");
  const [branchId, setBranchId] = useState(branches[0]?.id ?? "");
  const [note, setNote] = useState("");
  const [error, setError] = useState<string | null>(null);

  const typed = amount.trim();
  const parsed = typed !== "" && /^\d*\.?\d*$/.test(typed) ? parseAmount(typed, currency) : null;
  // A foreign float is valued in the base currency at the published buy rate, so
  // without one the database refuses the posting. Say so here rather than after the save.
  const missingRate = currency !== BASE_CURRENCY && !hasRate(currency);
  const current = balance(network, floatType, currency);
  const after =
    parsed && parsed.minor > 0n ? money((current?.minor ?? 0n) + parsed.minor, currency) : null;

  function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!network) {
      setError("Choose a network.");
      return;
    }
    if (!branchId) {
      setError("Choose the branch this float belongs to.");
      return;
    }
    if (missingRate) {
      setError(`Publish a ${currency} rate before adding a ${currency} float.`);
      return;
    }
    if (!parsed || parsed.minor <= 0n) {
      setError("Enter an amount greater than zero.");
      return;
    }
    if (note.trim().length > 200) {
      setError("Keep the note under 200 characters.");
      return;
    }
    setError(null);
    onSave({
      network,
      floatType,
      currency,
      amount: toDecimalString(parsed),
      source,
      branchId,
      note: note.trim(),
    });
  }

  return (
    <Dialog open={open && !hidden} onOpenChange={onOpenChange}>
      <DialogContent className="sm:max-w-md">
        <form onSubmit={handleSubmit} className="space-y-4">
          <DialogHeader>
            <DialogTitle>Add float</DialogTitle>
            <DialogDescription>
              Move money from cash or the bank into one of a network&apos;s floats. Mobile money is
              the money in the network; cash float is the money held in hand. Each is kept in USD,
              UGX and Congolese francs. Withdrawals are paid out of the cash float, so it goes down
              when you record one.
            </DialogDescription>
          </DialogHeader>

          <FormError message={error} />

          {missingRate && (
            <div
              role="alert"
              className="rounded-md border border-destructive/40 bg-destructive/10 px-3 py-2 text-sm text-destructive"
            >
              <p className="font-medium">No published rate for {currency}</p>
              <p className="mt-1">
                A {currency} float is valued in {BASE_CURRENCY} at the day&apos;s buy rate. Until a {currency}{" "}
                rate is published this money cannot be posted, so it cannot be added yet.
              </p>
              {onPublishRate && (
                <Button
                  type="button"
                  variant="link"
                  className="mt-1 h-auto p-0 text-destructive underline"
                  onClick={() => onPublishRate(currency)}
                >
                  Publish {currency} rate
                </Button>
              )}
            </div>
          )}

          <div className="space-y-2">
            <Label>Float</Label>
            <Select
              value={floatType}
              onValueChange={(value) => setFloatType(value as NetworkFloatType)}
            >
              <SelectTrigger aria-label="Float">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                {NETWORK_FLOAT_TYPES.map((option) => (
                  <SelectItem key={option.value} value={option.value}>
                    {option.label} · {option.hint}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>

          <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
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
            </div>
            <div className="space-y-2">
              <Label>Currency</Label>
              <Select value={currency} onValueChange={setCurrency}>
                <SelectTrigger aria-label="Currency">
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  {currencies.map((option) => (
                    <SelectItem key={option.code} value={option.code}>
                      {option.code} · {option.name}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
          </div>

          <div className="space-y-2">
            <Label htmlFor="fund-float-amount">Amount ({currency})</Label>
            <Input
              id="fund-float-amount"
              value={amount}
              onChange={(event) => setAmount(event.target.value)}
              inputMode="decimal"
              placeholder={getCurrency(currency).decimals === 0 ? "2000000" : "100.00"}
              required
            />
          </div>

          <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <div className="space-y-2">
              <Label>Money comes from</Label>
              <Select value={source} onValueChange={(value) => setSource(value as "cash" | "bank")}>
                <SelectTrigger aria-label="Money comes from">
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="cash">Cash on hand</SelectItem>
                  <SelectItem value="bank">Bank account</SelectItem>
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-2">
              <Label>Branch</Label>
              <Select value={branchId} onValueChange={setBranchId}>
                <SelectTrigger aria-label="Branch">
                  <SelectValue placeholder="Choose a branch" />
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
          </div>

          <div className="rounded-md border bg-muted/40 px-3 py-2 text-sm">
            <div className="flex justify-between">
              <span className="text-muted-foreground">Float now</span>
              <span className="tabular">{formatMoney(current ?? money(0n, currency))}</span>
            </div>
            {after && (
              <div className="mt-1 flex justify-between">
                <span className="text-muted-foreground">After this</span>
                <span className="tabular font-semibold">{formatMoney(after)}</span>
              </div>
            )}
          </div>

          <div className="space-y-2">
            <Label htmlFor="fund-float-note">Note</Label>
            <Textarea
              id="fund-float-note"
              value={note}
              onChange={(event) => setNote(event.target.value)}
              maxLength={200}
              rows={2}
              placeholder="Optional, for example the bank slip number"
            />
          </div>

          <DialogFooter>
            <Button type="button" variant="outline" onClick={() => onOpenChange(false)}>
              Cancel
            </Button>
            <Button type="submit" disabled={saving || !network || !branchId || missingRate}>
              {saving ? "Adding…" : "Add float"}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}
