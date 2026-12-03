/**
 * Employee mobile money float data access.
 *
 * Reads come from momo_staff_float_positions, which is security-invoker: an
 * employee sees their own float, an administrator sees everyone's. Writes go
 * through allocate_momo_staff_float(), which refuses anyone but a super admin
 * or company owner and never lets a take-back exceed what is left.
 */
import { queryOptions } from "@tanstack/react-query";
import { supabase } from "@/services/backend-client";
import { parseAmount, staffFloatErrorMessage, type StaffFloatPosition } from "@/domain/momoFloat";
import { toDecimalString } from "@/domain/money";

interface PositionRow {
  user_id: string;
  network: string;
  currency: string;
  allocated: string | number;
  remaining: string | number;
}

export function mapStaffFloatPosition(row: PositionRow): StaffFloatPosition {
  return {
    userId: row.user_id,
    network: row.network,
    currency: row.currency,
    allocated: parseAmount(row.allocated, row.currency),
    remaining: parseAmount(row.remaining, row.currency),
  };
}

export async function listStaffFloatPositions(): Promise<StaffFloatPosition[]> {
  const { data, error } = await supabase
    .from("momo_staff_float_positions")
    .select("*")
    .order("currency")
    .order("network");
  if (error) throw new Error(error.message);
  return ((data ?? []) as PositionRow[]).map(mapStaffFloatPosition);
}

export const staffFloatPositionsQuery = queryOptions({
  queryKey: ["momo", "staff-float-positions"],
  queryFn: listStaffFloatPositions,
  staleTime: 15_000,
});

export interface AllocateStaffFloatInput {
  userId: string;
  network: string;
  currency: string;
  /** Signed decimal in `currency`; negative takes float back. */
  amount: string;
  note: string;
}

export interface FundMomoFloatInput {
  network: string;
  floatType: "mobile_money" | "cash";
  currency: string;
  /** Positive decimal in `currency`. */
  amount: string;
  source: "cash" | "bank";
  branchId: string;
  note: string;
  idempotencyKey: string;
}

/**
 * Puts money into a network's float for one currency. The database posts the
 * journal entry (float debited, cash or bank credited), so every later
 * transaction in that currency resolves the same balance.
 */
/**
 * The generated Database types predate this migration, so the RPC is reached
 * through one narrow signature instead of editing generated code by hand.
 */
interface UntypedRpcClient {
  rpc: (
    fn: string,
    args: Record<string, unknown>,
  ) => Promise<{ data: unknown; error: { message: string } | null }>;
}

export async function fundMomoFloat(input: FundMomoFloatInput): Promise<string> {
  const client = supabase as unknown as UntypedRpcClient;
  const { data, error } = await client.rpc("fund_momo_float", {
    _network: input.network,
    _float_type: input.floatType,
    _currency: input.currency,
    _amount: toDecimalString(parseAmount(input.amount, input.currency)),
    _source: input.source,
    _branch_id: input.branchId,
    _note: input.note,
    _idempotency_key: input.idempotencyKey,
  });
  if (error) throw new Error(staffFloatErrorMessage(error.message));
  return data as string;
}

export async function allocateStaffFloat(input: AllocateStaffFloatInput): Promise<string> {
  const { data, error } = await supabase.rpc("allocate_momo_staff_float", {
    _user_id: input.userId,
    _network: input.network,
    _currency: input.currency,
    _amount: toDecimalString(parseAmount(input.amount, input.currency)),
    _note: input.note,
  } as never);
  if (error) throw new Error(staffFloatErrorMessage(error.message));
  return data as string;
}
