/**
 * Currency metadata. Currencies are configured in the database; this registry
 * only supplies display defaults. Exchange rates are NEVER defined here.
 */

export type CurrencyCode = "UGX" | "USD" | "EUR" | "GBP" | "KES" | "CDF" | (string & {});

export interface CurrencyInfo {
  code: CurrencyCode;
  name: string;
  decimals: number;
}

export const CURRENCY_REGISTRY: readonly CurrencyInfo[] = [
  { code: "UGX", name: "Ugandan Shilling", decimals: 0 },
  { code: "USD", name: "US Dollar", decimals: 2 },
  { code: "EUR", name: "Euro", decimals: 2 },
  { code: "GBP", name: "Pound Sterling", decimals: 2 },
  { code: "KES", name: "Kenyan Shilling", decimals: 2 },
  { code: "CDF", name: "Congolese Franc", decimals: 2 },
];

const BY_CODE = new Map<string, CurrencyInfo>(CURRENCY_REGISTRY.map((c) => [c.code, c]));

export function getCurrency(code: CurrencyCode): CurrencyInfo {
  return BY_CODE.get(code) ?? { code, name: code, decimals: 2 };
}

export const BASE_CURRENCY: CurrencyCode = "USD";
export const BASECURRENCY: CurrencyCode = BASE_CURRENCY;

/**
 * The currency network floats are stated in first. Every float is still valued
 * in the base currency in the ledger; USD is also the one the business thinks in.
 */
export const PRINCIPAL_CURRENCY: CurrencyCode = "USD";

/** The ledger base first, then the principal currency, then the franc, then anything else. */
export function currencyRank(code: string): number {
  if (code === BASE_CURRENCY) return 0;
  if (code === PRINCIPAL_CURRENCY) return 1;
  if (code === "CDF") return 2;
  return 3;
}

export function compareCurrencies(a: string, b: string): number {
  return currencyRank(a) - currencyRank(b) || a.localeCompare(b);
}
