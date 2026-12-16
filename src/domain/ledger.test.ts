import { describe, expect, it } from "vitest";
import { money } from "./money";
import {
  buildTrialBalance,
  expectedNormalBalance,
  parseLedgerAmount,
  signedBalance,
  validateJournalLines,
  type LedgerLineInput,
} from "./ledger";

const base = (minor: number | bigint) => money(BigInt(minor), "USD");

describe("expectedNormalBalance", () => {
  it("assigns debits to assets and expenses only", () => {
    expect(expectedNormalBalance("asset")).toBe("debit");
    expect(expectedNormalBalance("expense")).toBe("debit");
    expect(expectedNormalBalance("liability")).toBe("credit");
    expect(expectedNormalBalance("equity")).toBe("credit");
    expect(expectedNormalBalance("income")).toBe("credit");
  });
});

describe("validateJournalLines", () => {
  const cashDeposit: LedgerLineInput[] = [
    { accountCode: "1000", side: "debit", amount: base(500_000) },
    { accountCode: "4000", side: "credit", amount: base(500_000) },
  ];

  it("returns matching totals for a balanced entry", () => {
    const totals = validateJournalLines(cashDeposit);
    expect(totals.debit.minor).toBe(500_000n);
    expect(totals.credit.minor).toBe(500_000n);
  });

  it("rejects fewer than two lines", () => {
    expect(() => validateJournalLines([cashDeposit[0]!])).toThrow(/at least two lines/);
  });

  it("rejects an unbalanced entry and shows both totals", () => {
    expect(() =>
      validateJournalLines([
        { accountCode: "1000", side: "debit", amount: base(500_000) },
        { accountCode: "4000", side: "credit", amount: base(400_000) },
      ]),
    ).toThrow(/not balanced: debits USD 5,000\.00 vs credits USD 4,000\.00/);
  });

  it("rejects zero, negative and missing accounts", () => {
    expect(() =>
      validateJournalLines([
        { accountCode: "1000", side: "debit", amount: base(0) },
        { accountCode: "4000", side: "credit", amount: base(0) },
      ]),
    ).toThrow(/greater than zero/);
    expect(() =>
      validateJournalLines([
        { accountCode: "  ", side: "debit", amount: base(10) },
        { accountCode: "4000", side: "credit", amount: base(10) },
      ]),
    ).toThrow(/needs an account/);
  });

  it("refuses foreign currency lines", () => {
    expect(() =>
      validateJournalLines([
        { accountCode: "1000", side: "debit", amount: money(100n, "UGX") },
        { accountCode: "4000", side: "credit", amount: money(100n, "UGX") },
      ]),
    ).toThrow(/must use USD/);
  });
});

describe("signedBalance", () => {
  it("counts debits positive on debit-normal accounts", () => {
    expect(signedBalance({ normalBalance: "debit", debit: base(900), credit: base(400) }).minor).toBe(
      500n,
    );
  });

  it("counts credits positive on credit-normal accounts", () => {
    expect(
      signedBalance({ normalBalance: "credit", debit: base(400), credit: base(900) }).minor,
    ).toBe(500n);
  });

  it("can go negative when the normal side is reversed", () => {
    expect(signedBalance({ normalBalance: "debit", debit: base(100), credit: base(250) }).minor).toBe(
      -150n,
    );
  });
});

describe("buildTrialBalance", () => {
  it("adds up every account and proves the ledger balances", () => {
    const result = buildTrialBalance([
      {
        code: "1000",
        name: "Cash",
        type: "asset",
        normalBalance: "debit",
        debit: base(750_000),
        credit: base(0),
      },
      {
        code: "4000",
        name: "Forex income",
        type: "income",
        normalBalance: "credit",
        debit: base(0),
        credit: base(750_000),
      },
    ]);

    expect(result.balanced).toBe(true);
    expect(result.debitTotal.minor).toBe(750_000n);
    expect(result.rows[0]?.balance.minor).toBe(750_000n);
    expect(result.rows[1]?.balance.minor).toBe(750_000n);
  });

  it("flags an unbalanced ledger", () => {
    const result = buildTrialBalance([
      {
        code: "1000",
        name: "Cash",
        type: "asset",
        normalBalance: "debit",
        debit: base(100),
        credit: base(0),
      },
    ]);

    expect(result.balanced).toBe(false);
  });
});

describe("parseLedgerAmount", () => {
  it("parses grouped base amounts with decimals", () => {
    expect(parseLedgerAmount("1,250,000")?.minor).toBe(125_000_000n);
    expect(parseLedgerAmount("10.50")?.minor).toBe(1_050n);
  });

  it("rejects non-numeric amounts and more than two decimals", () => {
    expect(parseLedgerAmount("")).toBeNull();
    expect(parseLedgerAmount("abc")).toBeNull();
    expect(parseLedgerAmount("10.505")).toBeNull();
  });
});
