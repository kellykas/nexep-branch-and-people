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
import { BASE_CURRENCY } from "@/domain/currency";
import { fxRateSchema, type FxRateInput } from "@/domain/forex";

interface CurrencyOption {
  code: string;
  name: string;
}

function todayIso(): string {
  return new Date().toISOString().slice(0, 10);
}

/**
 * Publishes a buy and sell rate for one foreign currency. Rates are append-only:
 * each publish adds a new row, and the newest rate effective on or before a trade
 * date is the one that prices it. The database re-checks the caller's role.
 */
export function PublishRateDialog({
  currencies,
  defaultCurrency,
  open,
  saving,
  onOpenChange,
  onSave,
}: {
  /** Foreign currencies the company trades (the base currency is excluded by the caller). */
  currencies: CurrencyOption[];
  /** Pre-selects this currency, for example the one a float is waiting on. */
  defaultCurrency?: string | undefined;
  open: boolean;
  saving: boolean;
  onOpenChange: (open: boolean) => void;
  onSave: (values: FxRateInput) => void;
}) {
  const [currency, setCurrency] = useState(defaultCurrency ?? currencies[0]?.code ?? "");
  const [buyRate, setBuyRate] = useState("");
  const [sellRate, setSellRate] = useState("");
  const [effectiveFrom, setEffectiveFrom] = useState(todayIso);
  const [error, setError] = useState<string | null>(null);

  function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const parsed = fxRateSchema.safeParse({ currency, buyRate, sellRate, effectiveFrom });
    if (!parsed.success) {
      setError(parsed.error.issues[0]?.message ?? "Check the rate and try again.");
      return;
    }
    setError(null);
    onSave(parsed.data);
  }

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="sm:max-w-md">
        <form onSubmit={handleSubmit} className="space-y-4">
          <DialogHeader>
            <DialogTitle>Publish rate</DialogTitle>
            <DialogDescription>
              Publish the buy and sell rate for a currency, in {BASE_CURRENCY} per unit. A new rate
              is added as a new row; earlier rates are kept for past trades.
            </DialogDescription>
          </DialogHeader>

          <FormError message={error} />

          <div className="space-y-2">
            <Label>Currency</Label>
            <Select value={currency} onValueChange={setCurrency}>
              <SelectTrigger aria-label="Currency">
                <SelectValue placeholder="Choose a currency" />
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

          <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <div className="space-y-2">
              <Label htmlFor="publish-rate-buy">Buy rate ({BASE_CURRENCY})</Label>
              <Input
                id="publish-rate-buy"
                value={buyRate}
                onChange={(event) => setBuyRate(event.target.value)}
                inputMode="decimal"
                placeholder="1.10"
                required
              />
            </div>
            <div className="space-y-2">
              <Label htmlFor="publish-rate-sell">Sell rate ({BASE_CURRENCY})</Label>
              <Input
                id="publish-rate-sell"
                value={sellRate}
                onChange={(event) => setSellRate(event.target.value)}
                inputMode="decimal"
                placeholder="1.12"
                required
              />
            </div>
          </div>

          <div className="space-y-2">
            <Label htmlFor="publish-rate-effective">Effective from</Label>
            <Input
              id="publish-rate-effective"
              type="date"
              value={effectiveFrom}
              onChange={(event) => setEffectiveFrom(event.target.value)}
              required
            />
          </div>

          <DialogFooter>
            <Button type="button" variant="outline" onClick={() => onOpenChange(false)}>
              Cancel
            </Button>
            <Button type="submit" disabled={saving || currencies.length === 0}>
              {saving ? "Publishing…" : "Publish rate"}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}
