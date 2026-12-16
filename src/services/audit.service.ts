/**
 * Audit trail data access. Rows are written only by database triggers;
 * reading is limited to oversight roles by RLS.
 */
import { queryOptions } from "@tanstack/react-query";
import { supabase } from "@/services/backend-client";
import { listStaff } from "@/services/staff.service";
import { formatMoney, parseMoney } from "@/domain/money";
import { BASE_CURRENCY, type CurrencyCode } from "@/domain/currency";

export interface AuditEvent {
  id: number;
  occurredAt: string;
  actorId: string | null;
  table: string;
  action: string;
  recordId: string | null;
}

export const auditEventsQuery = (limit = 100, table?: string) =>
  queryOptions({
    queryKey: ["audit", limit, table ?? "all"],
    queryFn: async (): Promise<AuditEvent[]> => {
      let q = supabase
        .from("audit_log")
        .select("id, occurred_at, actor_id, table_name, action, record_id")
        .order("occurred_at", { ascending: false })
        .limit(limit);
      if (table) q = q.eq("table_name", table);
      const { data, error } = await q;
      if (error) throw new Error(error.message);
      return (data ?? []).map((r) => ({
        id: r.id,
        occurredAt: r.occurred_at,
        actorId: r.actor_id,
        table: r.table_name,
        action: r.action,
        recordId: r.record_id,
      }));
    },
  });

/** What happened to a posted or held transaction. */
export type CorrectionKind = "momo_reversal" | "momo_cancelled" | "fx_deletion" | "fx_correction";

export const CORRECTION_LABELS: Record<CorrectionKind, string> = {
  momo_reversal: "Mobile money reversed",
  momo_cancelled: "Pending withdrawal cancelled",
  fx_deletion: "Forex trade deleted",
  fx_correction: "Forex trade corrected",
};

/**
 * One deletion or correction, read from the record that holds its reason.
 * Amounts are display strings, formatted from the stored decimal values.
 */
export interface CorrectionEntry {
  id: string;
  kind: CorrectionKind;
  occurredAt: string;
  /** Date the original transaction was booked for, or null if unknown. */
  transactionDate: string | null;
  /** The original transaction, e.g. "MTN deposit · ref 0772…". */
  description: string;
  /** The amount that was reversed, cancelled or removed. */
  amount: string;
  reason: string;
  /** Who made the change; "Unknown" when the name is not readable by this user. */
  actorName: string;
}

interface MomoTxRef {
  id: string;
  network: string;
  type: string;
  amount: string | number;
  currency: string;
  foreign_amount: string | number | null;
  customer_ref: string;
  entry_date: string;
}

interface FxTxRef {
  id: string;
  type: string;
  currency: string;
  foreign_amount: string | number;
  customer_ref: string;
  entry_date: string;
}

interface MomoReversalRow {
  id: string;
  momo_id: string;
  reason: string;
  reversed_by: string | null;
  created_at: string;
}

interface FxDeletionRow {
  id: string;
  fx_id: string;
  reason: string;
  deleted_by: string | null;
  created_at: string;
}

interface FxAmendmentRow {
  id: string;
  fx_id: string;
  reason: string;
  amended_by: string | null;
  created_at: string;
}

interface PendingCancelRow {
  id: string;
  network: string;
  amount: string | number;
  customer_ref: string;
  cancel_reason: string;
  cancelled_by: string | null;
  cancelled_at: string;
}

function formatAmount(value: string | number, currency: string): string {
  try {
    return formatMoney(parseMoney(String(value), currency as CurrencyCode));
  } catch {
    return `${currency} ${value}`;
  }
}

function describeMomo(tx: MomoTxRef | undefined): {
  description: string;
  transactionDate: string | null;
  amount: string;
} {
  if (!tx) return { description: "Mobile money transaction", transactionDate: null, amount: "—" };
  const foreign = tx.currency !== BASE_CURRENCY;
  const amount =
    foreign && tx.foreign_amount !== null
      ? formatAmount(tx.foreign_amount, tx.currency)
      : formatAmount(tx.amount, BASE_CURRENCY);
  const ref = tx.customer_ref ? ` · ${tx.customer_ref}` : "";
  return {
    description: `${tx.network} ${tx.type}${ref}`,
    transactionDate: tx.entry_date,
    amount,
  };
}

function describeFx(tx: FxTxRef | undefined): {
  description: string;
  transactionDate: string | null;
  amount: string;
} {
  if (!tx) return { description: "Forex trade", transactionDate: null, amount: "—" };
  const ref = tx.customer_ref ? ` · ${tx.customer_ref}` : "";
  return {
    description: `${tx.currency} ${tx.type}${ref}`,
    transactionDate: tx.entry_date,
    amount: formatAmount(tx.foreign_amount, tx.currency),
  };
}

/**
 * Every reversal, forex deletion, forex correction and cancelled pending
 * withdrawal, newest first. Each carries its stated reason and who made it.
 */
export async function listCorrectionsAndDeletions(limit = 200): Promise<CorrectionEntry[]> {
  const [reversals, deletions, amendments, cancels] = await Promise.all([
    supabase
      .from("momo_reversals")
      .select("id, momo_id, reason, reversed_by, created_at")
      .order("created_at", { ascending: false })
      .limit(limit),
    supabase
      .from("fx_deletions")
      .select("id, fx_id, reason, deleted_by, created_at")
      .order("created_at", { ascending: false })
      .limit(limit),
    supabase
      .from("fx_amendments")
      .select("id, fx_id, reason, amended_by, created_at")
      .order("created_at", { ascending: false })
      .limit(limit),
    supabase
      .from("momo_pending_withdrawals")
      .select("id, network, amount, customer_ref, cancel_reason, cancelled_by, cancelled_at")
      .eq("status", "cancelled")
      .order("cancelled_at", { ascending: false })
      .limit(limit),
  ]);

  const failure = [reversals.error, deletions.error, amendments.error, cancels.error].find(
    (error) => error !== null && error !== undefined,
  );
  if (failure) throw new Error(failure.message);

  const reversalRows = (reversals.data ?? []) as unknown as MomoReversalRow[];
  const deletionRows = (deletions.data ?? []) as unknown as FxDeletionRow[];
  const amendmentRows = (amendments.data ?? []) as unknown as FxAmendmentRow[];
  const cancelRows = (cancels.data ?? []) as unknown as PendingCancelRow[];

  const momoIds = [...new Set(reversalRows.map((r) => r.momo_id))];
  const fxIds = [...new Set([...deletionRows, ...amendmentRows].map((r) => r.fx_id))];

  const [momoTxs, fxTxs, staff] = await Promise.all([
    momoIds.length
      ? supabase
          .from("momo_transactions")
          .select("id, network, type, amount, currency, foreign_amount, customer_ref, entry_date")
          .in("id", momoIds)
      : Promise.resolve({ data: [], error: null }),
    fxIds.length
      ? supabase
          .from("fx_transactions")
          .select("id, type, currency, foreign_amount, customer_ref, entry_date")
          .in("id", fxIds)
      : Promise.resolve({ data: [], error: null }),
    // Names are a convenience: a user who cannot read other profiles still sees the record.
    listStaff().catch(() => []),
  ]);
  if (momoTxs.error) throw new Error(momoTxs.error.message);
  if (fxTxs.error) throw new Error(fxTxs.error.message);

  const momoById = new Map(((momoTxs.data ?? []) as unknown as MomoTxRef[]).map((t) => [t.id, t]));
  const fxById = new Map(((fxTxs.data ?? []) as unknown as FxTxRef[]).map((t) => [t.id, t]));
  const names = new Map(staff.map((s) => [s.id, s.displayName]));

  const actor = (id: string | null) =>
    id === null ? "Unrecorded" : (names.get(id) ?? `User ${id.slice(0, 8)}`);

  const entries: CorrectionEntry[] = [
    ...reversalRows.map((r): CorrectionEntry => {
      const d = describeMomo(momoById.get(r.momo_id));
      return {
        id: `reversal-${r.id}`,
        kind: "momo_reversal",
        occurredAt: r.created_at,
        ...d,
        reason: r.reason,
        actorName: actor(r.reversed_by),
      };
    }),
    ...cancelRows.map((c): CorrectionEntry => ({
      id: `cancel-${c.id}`,
      kind: "momo_cancelled",
      occurredAt: c.cancelled_at,
      transactionDate: null,
      description: `${c.network} withdrawal${c.customer_ref ? ` · ${c.customer_ref}` : ""}`,
      amount: formatAmount(c.amount, BASE_CURRENCY),
      reason: c.cancel_reason,
      actorName: actor(c.cancelled_by),
    })),
    ...deletionRows.map((d): CorrectionEntry => {
      const tx = describeFx(fxById.get(d.fx_id));
      return {
        id: `fx-deletion-${d.id}`,
        kind: "fx_deletion",
        occurredAt: d.created_at,
        ...tx,
        reason: d.reason,
        actorName: actor(d.deleted_by),
      };
    }),
    ...amendmentRows.map((a): CorrectionEntry => {
      const tx = describeFx(fxById.get(a.fx_id));
      return {
        id: `fx-amendment-${a.id}`,
        kind: "fx_correction",
        occurredAt: a.created_at,
        ...tx,
        reason: a.reason,
        actorName: actor(a.amended_by),
      };
    }),
  ];

  return entries.sort((a, b) => b.occurredAt.localeCompare(a.occurredAt)).slice(0, limit);
}

export const correctionsQuery = queryOptions({
  queryKey: ["audit", "corrections"],
  queryFn: () => listCorrectionsAndDeletions(),
});
