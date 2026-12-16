/**
 * Forex bureau vocabulary and preview arithmetic.
 *
 * The database is the authority: record_fx_transaction() re-reads the latest
 * published rate, recomputes the base currency amounts in NUMERIC and rejects
 * a stale rate or an unbalanced entry. The helpers here only let the interface show the
 * same numbers before a round trip, using bigint arithmetic (never floats).
 */
import { z } from "zod";
import { BASECURRENCY, BASE_CURRENCY, getCurrency } from "./currency";
import { money, toDecimalString, type Money } from "./money";

/**
 * Currencies the company trades are managed rows (public.fx_currencies), so a
 * currency is any three letter code the database accepts. This list is only the
 * seed set, kept so features that need a starting point still compile.
 */
export const FX_CURRENCIES = ["UGX", "EUR", "GBP", "KES", "CDF"] as const;

export type FxCurrency = string;

/** Built-in names for the seeded currencies; unlisted codes fall back to the code. */
export const FX_CURRENCY_LABELS: Record<string, string> = {
  USD: "US Dollar",
  UGX: "Ugandan Shilling",
  EUR: "Euro",
  GBP: "Pound Sterling",
  KES: "Kenyan Shilling",
  CDF: "Congolese Franc",
};

/** Display name for a currency, falling back to the code itself. */
export function fxCurrencyLabel(code: string): string {
  return FX_CURRENCY_LABELS[code] ?? code;
}

/** A currency offered in a form: the company-set code and name. */
export interface FxCurrencyOption {
  code: string;
  name: string;
}

const CURRENCY_CODE = /^[A-Z]{3}$/;

/** A three letter code, in upper case, and never the base currency. */
const currencyCodeField = z
  .string()
  .trim()
  .toUpperCase()
  .regex(CURRENCY_CODE, "Choose a valid three letter currency")
  .refine(
    (code) => code !== BASE_CURRENCY,
    `${BASE_CURRENCY} is the base currency and is not traded`,
  );

export const FX_TYPES = ["buy", "sell"] as const;

export type FxType = (typeof FX_TYPES)[number];

export const FX_TYPE_LABELS: Record<FxType, string> = {
  buy: "Buy",
  sell: "Sell",
};

export const FX_SETTLEMENTS = ["cash", "bank"] as const;

export type FxSettlement = (typeof FX_SETTLEMENTS)[number];

export const FX_SETTLEMENT_LABELS: Record<FxSettlement, string> = {
  cash: "Cash",
  bank: "Bank",
};

/** A published rate. Rates are append-only; the newest row wins. */
export interface FxRate {
  id: string;
  currency: FxCurrency;
  buyRate: string;
  sellRate: string;
  effectiveFrom: string;
  createdAt: string;
}

/** Trim the fixed scale PostgREST returns ("3,720.000000" → "3,720"). */
export function formatRate(value: string): string {
  if (!value.includes(".")) return value;
  return value.replace(/0+$/, "").replace(/\.$/, "");
}

export const formatRateForDisplay = formatRate;

/**
 * The reciprocal of a published rate (for example 0.00027 USD per UGX becomes
 * 3703.703704 UGX per USD), rounded to 6 decimals with trailing zeros trimmed.
 */
export function invertRate(value: string): string | null {
  const micros = rateMicros(value);
  if (micros === null || micros <= 0n) return null;
  const inverseMicros = roundDivide(1_000_000_000_000n, micros);
  if (inverseMicros <= 0n) return null;
  const whole = inverseMicros / 1_000_000n;
  const fraction = (inverseMicros % 1_000_000n).toString().padStart(6, "0").replace(/0+$/, "");
  return fraction ? `${whole}.${fraction}` : whole.toString();
}

const RATE_PATTERN = /^\d+(\.\d{1,6})?$/;

export function isValidRate(value: string): boolean {
  return RATE_PATTERN.test(value.trim()) && Number(value) > 0;
}

/** Parse an amount in the currency's minor units (for example cents, or whole UGX). */
export function parseForeignAmount(value: string, currency = "EUR"): bigint | null {
  const decimals = getCurrency(currency).decimals;
  const pattern = decimals === 0 ? /^(\d+)$/ : new RegExp(`^(\\d+)(?:\\.(\\d{1,${decimals}}))?$`);
  const match = pattern.exec(value.trim().replace(/,/g, ""));
  if (!match) return null;
  const whole = BigInt(match[1] ?? "0");
  const fraction = (match[2] ?? "").padEnd(decimals, "0");
  return whole * 10n ** BigInt(decimals) + BigInt(fraction || "0");
}

function rateMicros(value: string): bigint | null {
  if (!isValidRate(value)) return null;
  const [whole = "0", fraction = ""] = value.trim().split(".");
  return BigInt(whole) * 1_000_000n + BigInt(fraction.padEnd(6, "0").slice(0, 6));
}

/** Half-up rounding of n / d for non-negative values. */
function roundDivide(n: bigint, d: bigint): bigint {
  return (n + d / 2n) / d;
}

const BASE_DECIMALS = getCurrency(BASE_CURRENCY).decimals;

/** Base currency minor units for a foreign amount, rounded half-up. */
function baseMinorFromForeign(foreignMinor: bigint, micros: bigint, currency: string): bigint {
  const diff = BASE_DECIMALS - getCurrency(currency).decimals;
  if (diff >= 0) {
    return roundDivide(foreignMinor * micros * 10n ** BigInt(diff), 1_000_000n);
  }
  return roundDivide(foreignMinor * micros, 1_000_000n * 10n ** BigInt(-diff));
}

/** Foreign currency minor units for a base amount, rounded half-up. */
function foreignMinorFromBase(baseMinor: bigint, micros: bigint, currency: string): bigint {
  const diff = 6 + getCurrency(currency).decimals - BASE_DECIMALS;
  if (diff >= 0) return roundDivide(baseMinor * 10n ** BigInt(diff), micros);
  return roundDivide(baseMinor, micros * 10n ** BigInt(-diff));
}

export interface FxTradePreview {
  ugx: Money;
  cost: Money;
  margin: Money;
}

export function zeroUgx(): Money {
  return money(0n, BASECURRENCY);
}

/**
 * Mirrors record_fx_transaction(): a buy pays base currency at the buy rate for
 * currency inventory (no margin), a sell receives base currency at the sell rate and books the
 * difference against the cost rate as margin.
 */
export function previewTrade(input: {
  type: FxType;
  foreignAmount: string;
  buyRate: string;
  sellRate: string;
  currency?: string;
}): FxTradePreview | null {
  const currency = input.currency ?? "EUR";
  const foreign = parseForeignAmount(input.foreignAmount, currency);
  const buy = rateMicros(input.buyRate);
  const sell = rateMicros(input.sellRate);
  if (foreign === null || foreign <= 0n || buy === null || sell === null) return null;

  const tradeRate = input.type === "buy" ? buy : sell;
  const ugxMinor = baseMinorFromForeign(foreign, tradeRate, currency);
  const costMinor = baseMinorFromForeign(foreign, buy, currency);

  return {
    ugx: money(ugxMinor, BASECURRENCY),
    cost: money(costMinor, BASECURRENCY),
    margin: money(ugxMinor - costMinor, BASECURRENCY),
  };
}

/**
 * Base currency value of a foreign amount at one published rate, rounded
 * half-up to the base's minor unit. Used for a commission the customer pays in another currency: the
 * buy rate values currency held, so it is the rate that matches the ledger.
 */
export function ugxValueOfForeign(
  foreignAmount: string,
  rate: string,
  currency = "EUR",
): Money | null {
  const foreign = parseForeignAmount(foreignAmount, currency);
  const micros = rateMicros(rate);
  if (foreign === null || micros === null) return null;
  return money(baseMinorFromForeign(foreign, micros, currency), BASECURRENCY);
}

/**
 * The currency amount a base currency value represents at one published rate,
 * rounded half-up to the currency's minor unit. The inverse of ugxValueOfForeign(), so
 * a ledger amount can be shown in the currency the customer actually paid.
 */
export function foreignValueOfUgx(ugx: Money, rate: string, currency: string): Money | null {
  const micros = rateMicros(rate);
  if (micros === null) return null;
  return money(foreignMinorFromBase(ugx.minor, micros, currency), currency);
}

/**
 * The published rate that prices this side of a trade: a buy pays base
 * currency at the buy rate, a sell receives base currency at the sell rate. record_fx_transaction()
 * rejects a trade priced off the other side, so this is the rate to send.
 */
export function tradeRateFor(type: FxType, rate: { buyRate: string; sellRate: string }): string {
  return type === "buy" ? rate.buyRate : rate.sellRate;
}

export const fxSchema = z.object({
  type: z.enum(FX_TYPES),
  currency: currencyCodeField,
  foreignAmount: z
    .string()
    .trim()
    .refine((value) => {
      const parsed = parseForeignAmount(value);
      return parsed !== null && parsed > 0n;
    }, "Enter a foreign amount greater than zero"),
  settlement: z.enum(FX_SETTLEMENTS),
  branchId: z.string().min(1, "Choose a branch"),
  customerRef: z.string().max(80, "Customer reference can have at most 80 characters"),
  receiptNo: z.string().max(40, "Receipt number can have at most 40 characters"),
  notes: z.string().max(300, "Notes can have at most 300 characters"),
  entryDate: z.string().min(10, "Choose an entry date"),
});

export type FxTradeInput = z.infer<typeof fxSchema>;

/**
 * The real rate for a trade: the newest published rate effective on or before
 * the trade date. record_fx_transaction() prices a trade the same way, so the
 * preview stays honest when an older trade is corrected.
 */
export function rateEffectiveOn(
  rates: readonly FxRate[],
  currency: string,
  date: string,
): FxRate | undefined {
  let best: FxRate | undefined;
  for (const rate of rates) {
    if (rate.currency !== currency || rate.effectiveFrom > date) continue;
    if (
      !best ||
      rate.effectiveFrom > best.effectiveFrom ||
      (rate.effectiveFrom === best.effectiveFrom && rate.createdAt > best.createdAt)
    ) {
      best = rate;
    }
  }
  return best;
}

/**
 * A correction carries its own rates, because the trade may have been struck at
 * a rate different from the one published for its date, plus a reason for the
 * audit trail.
 */
export const fxAmendmentSchema = fxSchema.extend({
  rate: z.string().trim().refine(isValidRate, "Enter a rate greater than zero"),
  costRate: z.string().trim().refine(isValidRate, "Enter a buy rate greater than zero"),
  reason: z
    .string()
    .trim()
    .min(4, "Give a reason of at least 4 characters")
    .max(300, "Reason can have at most 300 characters"),
});

export type FxAmendmentInput = z.infer<typeof fxAmendmentSchema>;

/**
 * Deleting a posted trade needs a reason too: the ledger entry is reversed, not
 * erased, so the audit trail has to say why.
 */
export const fxDeletionSchema = z.object({
  reason: z
    .string()
    .trim()
    .min(4, "Give a reason of at least 4 characters")
    .max(300, "Reason can have at most 300 characters"),
});

export type FxDeletionInput = z.infer<typeof fxDeletionSchema>;

export const fxRateSchema = z
  .object({
    currency: currencyCodeField,
    buyRate: z.string().trim().refine(isValidRate, "Enter a buy rate greater than zero"),
    sellRate: z.string().trim().refine(isValidRate, "Enter a sell rate greater than zero"),
    effectiveFrom: z.string().min(10, "Choose an effective date"),
  })
  .refine(
    (value) => rateMicros(value.sellRate)! >= rateMicros(value.buyRate)!,
    "The sell rate must be at least the buy rate",
  );

export type FxRateInput = z.infer<typeof fxRateSchema>;

/** Decimal string for the RPC parameters. */
export function formatForeignAmountForRpc(value: string): string {
  const parsed = parseForeignAmount(value);
  if (parsed === null) throw new Error("Invalid foreign amount");
  return toDecimalString(money(parsed, "USD"));
}
