import { supabase } from "@/services/backend-client";
import { BASE_CURRENCY } from "@/domain/currency";
import { parseMoney, parseStoredMoney, toDecimalString } from "@/domain/money";
import { RECEIPT_FORMATS, type CompanySettings, type ReceiptFormat } from "@/domain/settings";
import { toMoney } from "./ledger.service";
import type { FxRecord } from "./forex.service";
import type { MomoNetwork, MomoType } from "@/domain/momo";
import type { Money } from "@/domain/money";

/** One currency leg of a split withdrawal on a receipt. */
export interface MomoReceiptSplitLine {
  currency: string;
  amount: string;
  rate: string | null;
  usdValue: Money;
}

/** Everything a mobile money receipt prints. Defined here so the dialog and this page share it without a cycle. */
export interface MomoReceiptData {
  id: string;
  branchId: string;
  network: MomoNetwork;
  type: MomoType;
  amount: Money;
  commission: Money;
  /** The currency the customer paid; the base currency unless a foreign deposit. */
  currency?: string;
  /** The buy rate that valued the foreign amount, or null for base currency. */
  rate?: string | null;
  entryDate: string;
  customer: string;
  networkRef: string;
  notes: string;
  /** Currency legs of a split withdrawal; empty for every other transaction. */
  splitLines?: MomoReceiptSplitLine[];
  /** Converted payout: currency the customer received; absent unless converted. */
  payoutCurrency?: string | null;
  /** Converted payout: amount in payoutCurrency as a decimal string. */
  payoutAmount?: string | null;
  /** Converted payout: USD per 1 unit of payoutCurrency. */
  payoutRate?: string | null;
  /** Converted payout: network the cash left from. */
  payoutNetwork?: string | null;
  /** Converted payout: company-set name of the payout network. */
  payoutNetworkName?: string | null;
}

/**
 * Public receipt lookup used by the QR link. Anyone holding the link can read
 * the one receipt it names; the database returns only the printed fields.
 * Migration: supabase/migrations/20261105120000_public_receipts.sql
 */

type Row = Record<string, unknown>;
type RpcClient = {
  rpc: (
    fn: string,
    args: Record<string, unknown>,
  ) => Promise<{ data: unknown; error: { message: string } | null }>;
};

export type PublicReceipt =
  | { kind: "fx"; record: FxRecord; branchName: string; servedBy: string }
  | {
      kind: "momo";
      record: MomoReceiptData;
      networkName: string;
      branchName: string;
      servedBy: string;
    };

export interface PublicReceiptPage {
  receipt: PublicReceipt;
  settings: CompanySettings;
}

const str = (value: unknown): string => (typeof value === "string" ? value : "");

/** The sheet was printed on the company's own paper size; fall back to the default. */
const formatFrom = (value: string): ReceiptFormat =>
  (RECEIPT_FORMATS as readonly string[]).includes(value) ? (value as ReceiptFormat) : "80mm";

/** Only the fields the printed header uses; the rest of the profile is not needed. */
function companyFromRow(row: Row): CompanySettings {
  return {
    companyName: str(row["companyName"]) || "FinDesk",
    legalName: "",
    address: str(row["address"]),
    phone: str(row["phone"]),
    email: str(row["email"]),
    taxNumber: str(row["taxNumber"]),
    appName: "FinDesk",
    logoUrl: "",
    themePrimary: "",
    baseCurrency: BASE_CURRENCY,
    currencyCodes: [],
    receiptFormat: formatFrom(str(row["receiptFormat"])),
    receiptFooter: str(row["receiptFooter"]),
    fiscalYearStartMonth: 1,
    updatedAt: "",
  };
}

function fxFromRow(row: Row): FxRecord {
  const currency = str(row["currency"]);
  if (!/^[A-Z]{3}$/.test(currency)) throw new Error(`Unknown currency: ${currency}`);
  return {
    id: str(row["id"]),
    type: str(row["type"]) as FxRecord["type"],
    currency,
    foreignAmount: parseMoney(String(row["foreignAmount"]), currency),
    rate: String(row["rate"]),
    costRate: "",
    ugxAmount: toMoney(String(row["ugxAmount"])),
    costAmount: toMoney(String(row["costAmount"])),
    margin: toMoney(String(row["margin"])),
    settlement: str(row["settlement"]) as FxRecord["settlement"],
    branchId: "",
    customerRef: str(row["customerRef"]),
    receiptNo: str(row["receiptNo"]),
    notes: str(row["notes"]),
    entryDate: str(row["entryDate"]),
    createdBy: null,
    createdAt: "",
  };
}

function momoFromRow(row: Row): MomoReceiptData {
  // A database without the currency columns yet returns nothing here, so the
  // receipt falls back to its UGX figures instead of failing to load.
  const currency = str(row["currency"]);
  const rate = row["rate"] === null || row["rate"] === undefined ? null : String(row["rate"]);
  const splitLines: MomoReceiptSplitLine[] = Array.isArray(row["splitLines"])
    ? (row["splitLines"] as unknown[]).flatMap((raw) => {
        if (!raw || typeof raw !== "object") return [];
        const line = raw as Row;
        const lineCurrency = str(line["currency"]);
        if (!/^[A-Z]{3}$/.test(lineCurrency)) return [];
        const rawAmount = line["amount"];
        const amountText = rawAmount === null || rawAmount === undefined ? "" : String(rawAmount);
        const storedAmount = parseStoredMoney(amountText, lineCurrency);
        const lineRate = line["rate"];
        const usd = line["usd_value"];
        return [
          {
            currency: lineCurrency,
            amount: storedAmount ? toDecimalString(storedAmount) : amountText,
            rate: lineRate === null || lineRate === undefined ? null : String(lineRate),
            usdValue: toMoney(usd === null || usd === undefined ? "0" : String(usd)),
          },
        ];
      })
    : [];
  const payoutCurrencyRaw = str(row["payoutCurrency"]);
  const payoutCurrency = /^[A-Z]{3}$/.test(payoutCurrencyRaw) ? payoutCurrencyRaw : null;
  const rawPayoutAmount = row["payoutAmount"];
  const payoutAmountText =
    rawPayoutAmount === null || rawPayoutAmount === undefined ? "" : String(rawPayoutAmount);
  const storedPayoutAmount = payoutCurrency
    ? parseStoredMoney(payoutAmountText, payoutCurrency)
    : null;
  const rawPayoutRate = row["payoutRate"];
  const payoutRate =
    rawPayoutRate === null || rawPayoutRate === undefined ? null : String(rawPayoutRate);
  const payoutNetwork = str(row["payoutNetwork"]) || null;
  const payoutNetworkName = str(row["payoutNetworkName"]) || null;
  return {
    id: str(row["id"]),
    branchId: "",
    network: str(row["network"]) as MomoNetwork,
    type: str(row["type"]) as MomoType,
    amount: toMoney(String(row["amount"])),
    commission: toMoney(String(row["commission"])),
    ...(/^[A-Z]{3}$/.test(currency) ? { currency } : {}),
    rate,
    entryDate: str(row["entryDate"]),
    customer: str(row["customer"]),
    networkRef: str(row["networkRef"]),
    notes: str(row["notes"]),
    splitLines,
    ...(payoutCurrency
      ? {
          payoutCurrency,
          payoutAmount: storedPayoutAmount ? toDecimalString(storedPayoutAmount) : payoutAmountText,
          payoutRate,
          payoutNetwork,
          payoutNetworkName,
        }
      : {}),
  };
}

/** Absolute link the QR code opens: the receipt page on this app's origin. */
export function receiptLink(kind: "fx" | "momo", id: string): string {
  const origin = typeof window === "undefined" ? "" : window.location.origin;
  return `${origin}/receipt/${kind}/${encodeURIComponent(id)}`;
}

export async function getPublicReceipt(
  kind: "fx" | "momo",
  id: string,
): Promise<PublicReceiptPage | null> {
  // The generated Database types predate these functions, so the call is typed locally.
  const client = supabase as unknown as RpcClient;
  const [receiptRes, companyRes] = await Promise.all([
    client.rpc("get_public_receipt", { _kind: kind, _id: id }),
    client.rpc("get_public_receipt_company", { _kind: kind, _id: id }),
  ]);
  if (receiptRes.error) throw new Error(receiptRes.error.message);
  if (companyRes.error) throw new Error(companyRes.error.message);
  const row = receiptRes.data as Row | null;
  if (!row) return null;

  const branchName = str(row["branchName"]);
  const servedBy = str(row["servedBy"]);
  const receipt: PublicReceipt =
    kind === "fx"
      ? { kind: "fx", record: fxFromRow(row), branchName, servedBy }
      : {
          kind: "momo",
          record: momoFromRow(row),
          networkName: str(row["networkName"]),
          branchName,
          servedBy,
        };
  return { receipt, settings: companyFromRow((companyRes.data ?? {}) as Row) };
}
