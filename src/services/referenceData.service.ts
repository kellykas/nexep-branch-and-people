/**
 * Reference data access: mobile money networks and traded currencies.
 *
 * Reads are RLS-scoped to active staff. Writes go through the database
 * functions, which refuse to delete anything already used by a transaction —
 * that record must keep resolving, so the row is deactivated instead.
 */
import { queryOptions } from "@tanstack/react-query";
import { supabase } from "@/services/backend-client";
import type {
  FxCurrencyForm,
  FxCurrencyRecord,
  MomoNetworkForm,
  MomoNetworkRecord,
} from "@/domain/referenceData";
import { referenceErrorMessage } from "@/domain/referenceDataMessages";

interface MomoNetworkRow {
  code: string;
  name: string;
  float_account_code: string;
  active: boolean;
  sort_order: number;
}

interface FxCurrencyRow {
  code: string;
  name: string;
  active: boolean;
  sort_order: number;
}

/** One network float: its type, currency and the asset account it posts to. */
export interface MomoNetworkFloat {
  network: string;
  floatType: "mobile_money" | "cash";
  currency: string;
  floatAccountCode: string;
}

interface MomoNetworkFloatRow {
  network: string;
  float_type: string;
  currency: string;
  float_account_code: string;
}

export function mapMomoNetwork(row: MomoNetworkRow): MomoNetworkRecord {
  return {
    code: row.code,
    name: row.name,
    floatAccountCode: row.float_account_code,
    active: row.active,
    sortOrder: row.sort_order,
  };
}

export function mapFxCurrency(row: FxCurrencyRow): FxCurrencyRecord {
  return {
    code: row.code,
    name: row.name,
    active: row.active,
    sortOrder: row.sort_order,
  };
}

export async function listMomoNetworks(): Promise<MomoNetworkRecord[]> {
  const { data, error } = await supabase
    .from("momo_networks")
    .select("code, name, float_account_code, active, sort_order")
    .order("sort_order")
    .order("code");
  if (error) throw new Error(error.message);
  return ((data ?? []) as MomoNetworkRow[]).map(mapMomoNetwork);
}

export async function listFxCurrencies(): Promise<FxCurrencyRecord[]> {
  const { data, error } = await supabase
    .from("fx_currencies")
    .select("code, name, active, sort_order")
    .order("sort_order")
    .order("code");
  if (error) throw new Error(error.message);
  return ((data ?? []) as FxCurrencyRow[]).map(mapFxCurrency);
}

/**
 * The floats each network holds: mobile money and cash, in USD, UGX and CDF,
 * so the page can show what is left in every wallet rather than only UGX.
 */
export async function listMomoNetworkFloats(): Promise<MomoNetworkFloat[]> {
  const { data, error } = await supabase
    .from("momo_network_floats")
    .select("network, float_type, currency, float_account_code")
    .order("currency");
  // A deployment without this migration has no float rows yet.
  if (error) return [];
  return ((data ?? []) as MomoNetworkFloatRow[]).map((row) => ({
    network: row.network,
    floatType: row.float_type === "cash" ? "cash" : "mobile_money",
    currency: row.currency,
    floatAccountCode: row.float_account_code,
  }));
}

export async function saveMomoNetwork(input: MomoNetworkForm): Promise<void> {
  const { error } = await supabase.rpc("save_momo_network", {
    _code: input.code,
    _name: input.name,
    // Null on a new network: the database creates its own float account.
    _float_account_code: input.floatAccountCode ?? null,
    _active: input.active,
    _sort_order: input.sortOrder,
  } as never);
  if (error) throw new Error(referenceErrorMessage(error.message));
}

export async function deleteMomoNetwork(code: string): Promise<void> {
  const { error } = await supabase.rpc("delete_momo_network", { _code: code } as never);
  if (error) throw new Error(referenceErrorMessage(error.message));
}

export async function saveFxCurrency(input: FxCurrencyForm): Promise<void> {
  const { error } = await supabase.rpc("save_fx_currency", {
    _code: input.code,
    _name: input.name,
    _active: input.active,
    _sort_order: input.sortOrder,
  } as never);
  if (error) throw new Error(referenceErrorMessage(error.message));
}

export async function deleteFxCurrency(code: string): Promise<void> {
  const { error } = await supabase.rpc("delete_fx_currency", { _code: code } as never);
  if (error) throw new Error(referenceErrorMessage(error.message));
}

export const momoNetworksQuery = queryOptions({
  queryKey: ["reference", "momo-networks"],
  queryFn: listMomoNetworks,
  staleTime: 60_000,
});

export const fxCurrenciesQuery = queryOptions({
  queryKey: ["reference", "fx-currencies"],
  queryFn: listFxCurrencies,
  staleTime: 60_000,
});

export const momoNetworkFloatsQuery = queryOptions({
  queryKey: ["reference", "momo-network-floats"],
  queryFn: listMomoNetworkFloats,
  staleTime: 60_000,
});
