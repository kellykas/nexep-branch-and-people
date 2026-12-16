import { describe, expect, it } from "vitest";
import { invertRate, previewTrade, tradeRateFor, ugxValueOfForeign } from "./forex";

const rate = { buyRate: "1.100000", sellRate: "1.120000" };

describe("ugxValueOfForeign", () => {
  it("converts a foreign amount at the rate, to USD cents", () => {
    expect(ugxValueOfForeign("10", "1.100000", "EUR")?.minor).toBe(1_100n);
  });

  it("rounds half up to the base cent", () => {
    // 1 EUR * 1.105 = 1.105 USD, halfway to the cent -> 1.11 USD
    expect(ugxValueOfForeign("1", "1.105", "EUR")?.minor).toBe(111n);
    expect(ugxValueOfForeign("1", "1.104", "EUR")?.minor).toBe(110n);
    // UGX has no decimals: 1000 UGX * 0.000219 = 0.219 USD -> 0.22 USD
    expect(ugxValueOfForeign("1000", "0.000219", "UGX")?.minor).toBe(22n);
  });

  it("rejects an invalid amount or rate", () => {
    expect(ugxValueOfForeign("abc", "1.10")).toBeNull();
    expect(ugxValueOfForeign("10", "0")).toBeNull();
  });
});

describe("tradeRateFor", () => {
  it("prices a buy at the published buy rate", () => {
    expect(tradeRateFor("buy", rate)).toBe("1.100000");
  });

  it("prices a sell at the published sell rate", () => {
    expect(tradeRateFor("sell", rate)).toBe("1.120000");
  });

  it("agrees with the rate previewTrade uses for the same side", () => {
    // A buy converts at the buy rate, so it never shows a margin.
    const buy = previewTrade({ type: "buy", foreignAmount: "1000", currency: "EUR", ...rate });
    expect(buy?.ugx.minor).toBe(110_000n);
    expect(buy?.margin.minor).toBe(0n);

    // A sell converts at the sell rate and earns the spread.
    const sell = previewTrade({ type: "sell", foreignAmount: "1000", currency: "EUR", ...rate });
    expect(sell?.ugx.minor).toBe(112_000n);
    expect(sell!.margin.minor > 0n).toBe(true);
  });
});

describe("invertRate", () => {
  it("turns a USD-per-UGX rate into UGX per USD", () => {
    expect(invertRate("0.000270")).toBe("3703.703704");
    expect(invertRate("0.000236")).toBe("4237.288136");
  });

  it("refuses values that are not a positive rate", () => {
    expect(invertRate("0")).toBeNull();
    expect(invertRate("abc")).toBeNull();
    expect(invertRate("")).toBeNull();
  });
});
