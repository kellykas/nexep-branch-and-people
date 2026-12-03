import { useState, type FormEvent } from "react";
import { FormError } from "@/components/shared/FormError";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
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
  momoNetworkSchema,
  type MomoNetworkForm,
  type MomoNetworkRecord,
} from "@/domain/referenceData";

/**
 * Adds or edits a mobile money network. The code is fixed once the network
 * exists, because every recorded transaction stores it.
 */
export function MomoNetworkDialog({
  network,
  open,
  saving,
  onOpenChange,
  onSave,
}: {
  /** The network being edited, or null to add one. */
  network: MomoNetworkRecord | null;
  open: boolean;
  saving: boolean;
  onOpenChange: (open: boolean) => void;
  onSave: (values: MomoNetworkForm) => void;
}) {
  const editing = Boolean(network);
  const [code, setCode] = useState(network?.code ?? "");
  const [name, setName] = useState(network?.name ?? "");
  const [active, setActive] = useState(network?.active ?? true);
  const [sortOrder, setSortOrder] = useState(String(network?.sortOrder ?? 100));
  const [error, setError] = useState<string | null>(null);

  function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const parsed = momoNetworkSchema.safeParse({
      code,
      name,
      active,
      sortOrder,
    });
    if (!parsed.success) {
      setError(parsed.error.issues[0]?.message ?? "Check the form and try again.");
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
            <DialogTitle>{editing ? "Edit network" : "Add network"}</DialogTitle>
            <DialogDescription>
              Each network keeps two floats — mobile money in the network and cash in hand — in USD,
              UGX and Congolese francs, with USD as the principal currency.
            </DialogDescription>
          </DialogHeader>

          <FormError message={error} />

          <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <div className="space-y-2">
              <Label htmlFor="network-code">Code</Label>
              <Input
                id="network-code"
                value={code}
                onChange={(event) => setCode(event.target.value.toLowerCase())}
                placeholder="mpesa"
                maxLength={20}
                disabled={editing}
                required
              />
              <p className="text-xs text-muted-foreground">
                {editing
                  ? "The code cannot change: recorded transactions use it."
                  : "Short lowercase, e.g. mpesa."}
              </p>
            </div>
            <div className="space-y-2">
              <Label htmlFor="network-name">Name</Label>
              <Input
                id="network-name"
                value={name}
                onChange={(event) => setName(event.target.value)}
                placeholder="M-Pesa"
                maxLength={40}
                required
              />
            </div>
          </div>

          <div className="rounded-md border bg-muted/40 p-3">
            <p className="text-sm font-medium">Six float accounts</p>
            <p className="text-xs text-muted-foreground">
              Adding a network creates a mobile money float and a cash float in USD, UGX and
              Congolese francs. Each float has its own asset account, so no wallet mixes with the
              till or another network.
            </p>
          </div>

          <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <div className="space-y-2">
              <Label htmlFor="network-order">Order on lists</Label>
              <Input
                id="network-order"
                value={sortOrder}
                onChange={(event) => setSortOrder(event.target.value.replace(/[^\d]/g, ""))}
                inputMode="numeric"
                placeholder="100"
              />
            </div>
            <div className="flex items-center gap-2 pt-6">
              <Checkbox
                id="network-active"
                checked={active}
                onCheckedChange={(checked) => setActive(checked === true)}
              />
              <Label htmlFor="network-active" className="font-normal">
                Available for recording
              </Label>
            </div>
          </div>

          <DialogFooter>
            <Button type="button" variant="outline" onClick={() => onOpenChange(false)}>
              Cancel
            </Button>
            <Button type="submit" disabled={saving}>
              {saving ? "Saving…" : editing ? "Save network" : "Add network"}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}
