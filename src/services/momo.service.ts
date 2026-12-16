/**
 * Mobile money data access.
 *
 * Reads are branch-scoped by RLS. Writes go through
 * record_momo_transaction(), which posts the balanced journal entry in the
 * same transaction; the table itself is read-only to clients. Reversals go
 * through reverse_momo_transaction(), which posts the cancelling entry and
 * records who reversed what and why. The network reference stored here is
 * entered by staff and is never network-verified.
 */
import { queryOptions } from "@tanstack/react-query";
import { supabase } from "@/services/backend-client";
import { MOMO_TYPES, type MomoNetwork, type MomoType } from "@/domain/momo";
import { parseStoredMoney, toDecimalString, type Money } from "@/domain/money";
import { toMoney } from "./ledger.service";
import { fetchAllPages } from "./paged-rows";

export interface MomoReversal {
  id: string;
  reason: string;
  journalEntryId: string;
  reversedBy: string;
  reversedAt: string;
}

/** One currency leg of a split withdrawal, as stored in momo_transactions.split_lines. */
export interface MomoSplitLine {
  currency: string;
  amount: string;
  rate: string | null;
  usdValue: Money;
  floatAccountCode: string;
}

export interface MomoRecord {
  id: string;
  network: MomoNetwork;
  type: MomoType;
  amount: Money;
  /** The currency paid in (UGX unless a foreign deposit). */
  currency: string;
  /** The amount in `currency`, or null for UGX. */
  foreignAmount: string | null;
  /** The buy rate that valued the foreign amount in UGX, or null for UGX. */
  rate: string | null;
  commission: Money;
  branchId: string;
  customerId: string | null;
  customerRef: string;
  networkRef: string;
  notes: string;
  entryDate: string;
  journalEntryId: string | null;
  createdBy: string | null;
  createdAt: string;
  /** Currency legs of a split withdrawal; empty for every other transaction. */
  splitLines: MomoSplitLine[];
  /** Converted payout: network the cash left from; null unless converted. */
  payoutNetwork: string | null;
  /** Converted payout: currency the customer was paid in; null unless converted. */
  payoutCurrency: string | null;
  /** Converted payout: amount in `payoutCurrency` as a decimal string; null unless converted. */
  payoutAmount: string | null;
  /** Converted payout: USD per 1 unit of `payoutCurrency`; null unless converted. */
  payoutRate: string | null;
  /** Null while the transaction stands; set once it has been reversed. */
  reversal: MomoReversal | null;
}

export interface MomoRow {
  id: string;
  network: string;
  type: string;
  amount: string | number;
  currency: string;
  foreign_amount: string | number | null;
  rate: string | number | null;
  commission: string | number;
  branch_id: string;
  customer_id: string | null;
  customer_ref: string;
  network_ref: string;
  notes: string;
  entry_date: string;
  journal_entry_id: string | null;
  created_by: string | null;
  created_at: string;
  split_lines?: unknown;
  payout_network?: string | null;
  payout_currency?: string | null;
  payout_amount?: string | number | null;
  payout_rate?: string | number | null;
}

export interface MomoReversalRow {
  id: string;
  momo_id: string;
  reason: string;
  journal_entry_id: string;
  replacement_id: string | null;
  reversed_by: string;
  created_at: string;
}

const TYPE_SET = new Set<string>(MOMO_TYPES);

function mapSplitLines(value: unknown): MomoSplitLine[] {
  if (!Array.isArray(value)) return [];
  return value.flatMap((raw) => {
    if (!raw || typeof raw !== "object") return [];
    const line = raw as Record<string, unknown>;
    const currency = typeof line["currency"] === "string" ? line["currency"] : "";
    if (!/^[A-Z]{3}$/.test(currency)) return [];
    const rawAmount =
      line["amount"] === null || line["amount"] === undefined ? "" : String(line["amount"]);
    const storedAmount = parseStoredMoney(rawAmount, currency);
    const amount = storedAmount ? toDecimalString(storedAmount) : rawAmount;
    const rate = line["rate"] === null || line["rate"] === undefined ? null : String(line["rate"]);
    const usd = line["usd_value"];
    return [
      {
        currency,
        amount,
        rate,
        usdValue: toMoney(usd === null || usd === undefined ? "0" : String(usd)),
        floatAccountCode:
          typeof line["float_account_code"] === "string" ? line["float_account_code"] : "",
      },
    ];
  });
}

export function mapMomoRow(row: MomoRow, reversal: MomoReversalRow | null = null): MomoRecord {
  // Networks are managed rows, so any stored code is valid; the label is
  // resolved by the page from momo_networks.
  if (!row.network) throw new Error("A mobile money transaction has no network");
  if (!TYPE_SET.has(row.type)) throw new Error(`Unknown transaction type: ${row.type}`);
  const payoutCurrency =
    typeof row.payout_currency === "string" && /^[A-Z]{3}$/.test(row.payout_currency)
      ? row.payout_currency
      : null;
  const rawPayoutAmount = row.payout_amount;
  const payoutAmount = (() => {
    if (!payoutCurrency || rawPayoutAmount === null || rawPayoutAmount === undefined) return null;
    const text = String(rawPayoutAmount);
    const stored = parseStoredMoney(text, payoutCurrency);
    return stored ? toDecimalString(stored) : text;
  })();
  const payoutNetwork =
    typeof row.payout_network === "string" && row.payout_network !== "" ? row.payout_network : null;
  const rawPayoutRate = row.payout_rate;
  const payoutRate =
    payoutCurrency && rawPayoutRate !== null && rawPayoutRate !== undefined
      ? String(rawPayoutRate)
      : null;
  return {
    id: row.id,
    network: row.network,
    type: row.type as MomoType,
    amount: toMoney(row.amount),
    currency: row.currency,
    foreignAmount: row.foreign_amount === null ? null : String(row.foreign_amount),
    rate: row.rate === null ? null : String(row.rate),
    commission: toMoney(row.commission),
    branchId: row.branch_id,
    customerId: row.customer_id,
    customerRef: row.customer_ref,
    networkRef: row.network_ref,
    notes: row.notes,
    entryDate: row.entry_date,
    journalEntryId: row.journal_entry_id,
    createdBy: row.created_by ?? null,
    createdAt: row.created_at,
    splitLines: mapSplitLines(row.split_lines),
    payoutNetwork,
    payoutCurrency,
    payoutAmount,
    payoutRate,
    reversal: reversal
      ? {
          id: reversal.id,
          reason: reversal.reason,
          journalEntryId: reversal.journal_entry_id,
          reversedBy: reversal.reversed_by,
          reversedAt: reversal.created_at,
        }
      : null,
  };
}

export function mapMomoRows(rows: MomoRow[], reversals: MomoReversalRow[] = []): MomoRecord[] {
  const byMomo = new Map(reversals.map((reversal) => [reversal.momo_id, reversal]));
  return rows.map((row) => mapMomoRow(row, byMomo.get(row.id) ?? null));
}

export async function listMomo(limit = 100): Promise<MomoRecord[]> {
  const [transactions, reversals] = await Promise.all([
    supabase
      .from("momo_transactions")
      .select("*")
      .order("entry_date", { ascending: false })
      .order("created_at", { ascending: false })
      .limit(limit),
    supabase.from("momo_reversals").select("*"),
  ]);

  if (transactions.error) throw new Error(transactions.error.message);

  // A deployment without the reversal migration must still be able to read and
  // record transactions, so a missing table only means "nothing reversed yet";
  // attempting a reversal then reports that the feature is not enabled.
  const reversalRows = reversals.error ? [] : ((reversals.data ?? []) as MomoReversalRow[]);

  return mapMomoRows((transactions.data ?? []) as unknown as MomoRow[], reversalRows);
}

export interface RecordMomoInput {
  network: MomoNetwork;
  type: MomoType;
  /** Currency the customer paid in; the amount is valued in UGX for the ledger. */
  currency: string;
  /** The amount in `currency` (null for UGX). */
  foreignAmount: string | null;
  amount: Money;
  commission: Money;
  branchId: string;
  customerId: string | null;
  customerRef: string;
  networkRef: string;
  notes: string;
  entryDate: string;
  idempotencyKey: string;
  /** Converted payout: currency the customer receives; null when paid in the amount currency. */
  payoutCurrency?: string | null;
  /** Converted payout: network the cash leaves from; defaults to the withdrawal network. */
  payoutNetwork?: string | null;
  /** Converted payout: USD per 1 unit of the payout currency. */
  payoutRate?: string | null;
}

/** The RPC arguments shared by recording and correcting a transaction. */
function momoRpcArgs(input: RecordMomoInput) {
  return {
    _network: input.network,
    _type: input.type,
    _amount: toDecimalString(input.amount),
    _commission: toDecimalString(input.commission),
    _branch_id: input.branchId,
    _customer_id: input.customerId,
    _customer_ref: input.customerRef,
    _network_ref: input.networkRef,
    _notes: input.notes,
    _entry_date: input.entryDate,
    _idempotency_key: input.idempotencyKey,
    _currency: input.currency,
    _foreign_amount: input.foreignAmount,
    _payout_network: input.payoutNetwork ?? null,
    _payout_currency: input.payoutCurrency ?? null,
    _payout_rate: input.payoutRate ?? null,
  };
}

export async function recordMomo(input: RecordMomoInput): Promise<string> {
  const { data, error } = await supabase.rpc(
    "record_momo_transaction",
    momoRpcArgs(input) as never,
  );
  if (error) throw new Error(momoErrorMessage(error.message));
  return data as string;
}

export interface RecordMomoSplitLine {
  currency: string;
  amount: string;
}

export interface RecordMomoSplitInput {
  network: string;
  branchId: string;
  /** Two or more currency legs, each paid out of its own float. */
  lines: RecordMomoSplitLine[];
  /** The single commission, charged on the total USD value. */
  commission: Money;
  customerId: string | null;
  customerRef: string;
  networkRef: string;
  notes: string;
  entryDate: string;
  idempotencyKey: string;
}

/** Pays a withdrawal in two or more currencies, in one transaction. */
export async function recordMomoSplit(input: RecordMomoSplitInput): Promise<string> {
  const client = supabase as unknown as RpcClient;
  const { data, error } = await client.rpc("record_momo_withdrawal_split_lines", {
    _network: input.network,
    _branch_id: input.branchId,
    _lines: input.lines,
    _commission: toDecimalString(input.commission),
    _customer_id: input.customerId,
    _customer_ref: input.customerRef,
    _network_ref: input.networkRef,
    _notes: input.notes,
    _entry_date: input.entryDate,
    _idempotency_key: input.idempotencyKey,
  });
  if (error) throw new Error(momoErrorMessage(error.message));
  return data as string;
}

export interface PendingMomoWithdrawal {
  id: string;
  network: MomoNetwork;
  amount: Money;
  commission: Money;
  branchId: string;
  customerId: string | null;
  customerRef: string;
  networkRef: string;
  notes: string;
  createdAt: string;
}

export interface PendingMomoRow {
  id: string;
  network: string;
  amount: string | number;
  commission: string | number;
  branch_id: string;
  customer_id: string | null;
  customer_ref: string;
  network_ref: string;
  notes: string;
  created_at: string;
}

export function mapPendingMomoRow(row: PendingMomoRow): PendingMomoWithdrawal {
  return {
    id: row.id,
    network: row.network,
    amount: toMoney(row.amount),
    commission: toMoney(row.commission),
    branchId: row.branch_id,
    customerId: row.customer_id,
    customerRef: row.customer_ref,
    networkRef: row.network_ref,
    notes: row.notes,
    createdAt: row.created_at,
  };
}

/** Withdrawals held for collection. Pending rows are not in the ledger yet. */
export async function listPendingMomoWithdrawals(): Promise<PendingMomoWithdrawal[]> {
  const { data, error } = await supabase
    .from("momo_pending_withdrawals")
    .select(
      "id, network, amount, commission, branch_id, customer_id, customer_ref, network_ref, notes, created_at",
    )
    .eq("status", "pending")
    .order("created_at", { ascending: false });
  if (error) throw new Error(momoErrorMessage(error.message));
  return ((data ?? []) as unknown as PendingMomoRow[]).map(mapPendingMomoRow);
}

export const pendingMomoQuery = queryOptions({
  queryKey: ["momo-pending-withdrawals"] as const,
  queryFn: listPendingMomoWithdrawals,
});

export interface CreatePendingMomoInput {
  network: string;
  branchId: string;
  /** The UGX cash to be paid out when collected, commission included. */
  amount: Money;
  commission: Money;
  customerId: string | null;
  customerRef: string;
  networkRef: string;
  notes: string;
}

/** Holds a withdrawal for later collection. Nothing is posted to the ledger yet. */
export async function createPendingMomoWithdrawal(input: CreatePendingMomoInput): Promise<string> {
  const client = supabase as unknown as RpcClient;
  const { data, error } = await client.rpc("create_pending_momo_withdrawal", {
    _network: input.network,
    _amount: toDecimalString(input.amount),
    _commission: toDecimalString(input.commission),
    _branch_id: input.branchId,
    _customer_id: input.customerId,
    _customer_ref: input.customerRef,
    _network_ref: input.networkRef,
    _notes: input.notes,
  });
  if (error) throw new Error(momoErrorMessage(error.message));
  return data as string;
}

/** Confirms the customer collected the cash. Posts the withdrawal to the ledger now. */
export async function collectPendingMomoWithdrawal(pendingId: string): Promise<string> {
  const client = supabase as unknown as RpcClient;
  const { data, error } = await client.rpc("collect_pending_momo_withdrawal", {
    _pending_id: pendingId,
  });
  if (error) throw new Error(momoErrorMessage(error.message));
  return data as string;
}

/** Drops a held withdrawal that will not be collected. Posts nothing. */
export async function cancelPendingMomoWithdrawal(
  pendingId: string,
  reason: string,
): Promise<void> {
  const client = supabase as unknown as RpcClient;
  const { error } = await client.rpc("cancel_pending_momo_withdrawal", {
    _pending_id: pendingId,
    _reason: reason,
  });
  if (error) throw new Error(momoErrorMessage(error.message));
}

export interface CorrectMomoInput extends RecordMomoInput {
  /** The transaction being corrected; it is reversed, never edited. */
  momoId: string;
  /** Why it is being corrected; stored with the reversal for audit. */
  reason: string;
}

/** The generated Database types predate this function, so the call is typed locally. */
type RpcClient = {
  rpc: (
    fn: string,
    args: Record<string, unknown>,
  ) => Promise<{ data: unknown; error: { message: string } | null }>;
};

/** Reverses the recorded transaction and posts the corrected one in one step. */
export async function correctMomo(input: CorrectMomoInput): Promise<string> {
  const client = supabase as unknown as RpcClient;
  const { data, error } = await client.rpc("correct_momo_transaction", {
    ...momoRpcArgs(input),
    _momo_id: input.momoId,
    _reason: input.reason,
  });
  if (error) throw new Error(correctionErrorMessage(error.message));
  return data as string;
}

function correctionErrorMessage(message: string): string {
  const text = message.toLowerCase();
  if (
    text.includes("could not find the function") ||
    text.includes("schema cache") ||
    text.includes("does not exist")
  ) {
    return "Corrections need a one-time database setup before they can be used. Ask your administrator to run supabase/migrations/20261117120000_momo_corrections.sql in Supabase.";
  }
  return momoErrorMessage(message);
}

export async function reverseMomo(input: { momoId: string; reason: string }): Promise<string> {
  const { data, error } = await supabase.rpc("reverse_momo_transaction", {
    _momo_id: input.momoId,
    _reason: input.reason,
  } as never);
  if (error) throw new Error(momoErrorMessage(error.message));
  return data as string;
}

export function momoErrorMessage(message: string): string {
  const text = message.toLowerCase();
  if (text.includes("cannot record mobile money"))
    return "Your roles cannot record mobile money transactions.";
  if (text.includes("cannot reverse transactions"))
    return "Only a super admin, company owner or general manager can reverse a transaction.";
  if (text.includes("only a super admin can correct"))
    return "Only a super admin or company owner can correct a transaction.";
  if (text.includes("already been reversed")) return "That transaction was already reversed.";
  if (text.includes("reason of at least")) return "Give a reason of at least 4 characters.";
  if (text.includes("no journal entry to reverse"))
    return "This transaction has no ledger entry to reverse.";
  if (text.includes("reversible")) return "That transaction cannot be reversed.";
  if (text.includes("not assigned to this branch")) return "You are not assigned to that branch.";
  if (text.includes("commission must be less"))
    return "Commission must be less than the withdrawal amount.";
  if (text.includes("entry date cannot be in the future"))
    return "Entry date cannot be in the future.";
  if (text.includes("unknown or inactive mobile money network"))
    return "That network is switched off. Ask a manager to enable it, or choose another.";
  if (text.includes("unknown mobile money network")) return "Choose a mobile money network.";
  if (text.includes("unknown transaction type")) return "Choose a deposit or withdrawal.";
  if (text.includes("no published rate for"))
    return "There is no published rate for that currency yet. Ask a manager to publish one.";
  if (text.includes("at least two currencies"))
    return "Enter at least two currencies for a split withdrawal.";
  if (text.includes("each currency can appear only once"))
    return "Each currency can appear only once.";
  if (text.includes("each split amount") || text.includes("each split line must have a value"))
    return "Enter an amount greater than zero for each currency.";
  if (text.includes("unknown currency in split withdrawal"))
    return "Choose a valid currency for each split line.";
  if (text.includes("split withdrawals cannot be corrected"))
    return "Split withdrawals cannot be corrected; reverse and record a new one.";
  if (text.includes("converted payout is only available for withdrawals"))
    return "A payout in another currency is only available for withdrawals.";
  if (text.includes("converted payout is only available for usd withdrawals"))
    return "A payout in another currency is only available for USD withdrawals.";
  if (text.includes("enter a payout rate greater than zero"))
    return "Enter a payout rate greater than zero.";
  if (text.includes("unknown or inactive payout currency"))
    return "That payout currency is switched off. Ask a manager to enable it, or choose another.";
  if (text.includes("payout amount must be greater than zero"))
    return "That rate is too high: it pays the customer nothing. Enter USD per 1 unit of the payout currency.";
  if (text.includes("choose a payout currency")) return "Choose a payout currency.";
  if (text.includes("no cash float for"))
    return "That network has no cash float for the payout currency. Ask a manager to set one up.";
  if (text.includes("no float account for"))
    return "That network has no float account for this currency. Ask a manager to set one up.";
  if (text.includes("invalid or inactive branch")) return "Select an active branch.";
  if (text.includes("unknown customer")) return "That customer no longer exists.";
  if (text.includes("staff profile not found")) return "Your staff profile is inactive.";
  if (text.includes("not authenticated")) return "Your session expired. Sign in again.";
  if (text.includes("duplicate key") || text.includes("unique"))
    return "That transaction was already recorded.";
  if (
    text.includes("could not find the function") ||
    text.includes("schema cache") ||
    text.includes("does not exist")
  ) {
    return "Reversals need a one-time database setup before they can be used. Ask your administrator to run the reversal setup file in Supabase — the steps are in docs/ADMIN-SETUP.md.";
  }
  return message;
}

export function momoQuery(limit = 100) {
  return queryOptions({
    queryKey: ["momo", "list", limit],
    queryFn: () => listMomo(limit),
  });
}

/** Every transaction inside a date range, for reports that must total the period. */
export async function listMomoInRange(from: string, to: string): Promise<MomoRecord[]> {
  const [rows, reversals] = await Promise.all([
    fetchAllPages<MomoRow>((pageFrom, pageTo) =>
      supabase
        .from("momo_transactions")
        .select("*")
        .gte("entry_date", from)
        .lte("entry_date", to)
        .order("entry_date", { ascending: true })
        .order("created_at", { ascending: true })
        .range(pageFrom, pageTo),
    ),
    supabase.from("momo_reversals").select("*"),
  ]);

  const reversalRows = reversals.error ? [] : ((reversals.data ?? []) as MomoReversalRow[]);
  return mapMomoRows(rows, reversalRows);
}

export function momoRangeQuery(range: { from: string; to: string }) {
  return queryOptions({
    queryKey: ["momo", "range", range.from, range.to],
    queryFn: () => listMomoInRange(range.from, range.to),
  });
}
