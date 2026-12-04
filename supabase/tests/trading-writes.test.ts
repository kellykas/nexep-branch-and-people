// Writes are where a tenant boundary usually breaks: every trading action is a
// security-definer function that resolves the company from the caller and the
// branch, bypasses row level security, and posts to the ledger. The suite calls
// each one as the other company's staff and asserts the call is refused and
// the other company's rows are untouched. A few happy paths pin down that the
// function really does post, so a blanket "forbidden" regression cannot pass.

import { afterAll, beforeAll, describe, expect, it } from "vitest";
import {
  COMPANIES,
  FIXTURE,
  USERS,
  setupTestDatabase,
  type Session,
  type TestDatabase,
} from "./harness";

let db: TestDatabase;

beforeAll(async () => {
  db = await setupTestDatabase();
}, 180_000);

afterAll(async () => {
  await db?.close();
});

const ALPHA = COMPANIES.alpha;
const BETA = COMPANIES.beta;

function rpc<T = string | null>(session: Session, call: string, params: unknown[] = []) {
  return session.scalar<T>(`select ${call}`, params);
}

async function ownRow<T>(sql: string, params: unknown[]) {
  const rows = await db.ownerQuery<T>(sql, params);
  return rows[0] ?? null;
}

async function companyOf(table: string, id: string | null) {
  return ownRow<{ company_id: string }>(
    `select company_id from public.${table} where id = $1`,
    [id],
  ).then((row) => row?.company_id ?? null);
}

describe("fx currencies", () => {
  it("keeps CDF active: deactivating it is refused, other currencies can still be hidden", async () => {
    const admin = db.asUser(USERS.alphaAdmin);
    await expect(
      rpc(admin, "public.save_fx_currency($1,$2,$3,$4)", ["CDF", "Congolese franc", false, 100]),
    ).rejects.toThrow(/stays active/);

    // USD is an existing alpha row; hide it, then restore it so later tests see the same list.
    await rpc(admin, "public.save_fx_currency($1,$2,$3,$4)", ["USD", "US Dollar", false, 100]);
    await rpc(admin, "public.save_fx_currency($1,$2,$3,$4)", ["USD", "US Dollar", true, 100]);
  });
});

describe("forex trades", () => {
  it("records a trade for the caller's own company", async () => {
    const id = await rpc<string>(
      db.asUser(USERS.alphaAdmin),
      "public.record_fx_transaction($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12)",
      ["sell", "USD", 10, 3800, 3700, "cash", FIXTURE.alphaBranch, "", "", "", null, "fx-alpha-own"],
    );

    const row = await ownRow<{ company_id: string; ugx_amount: number; margin: number }>(
      "select company_id, ugx_amount, margin from public.fx_transactions where id = $1",
      [id],
    );
    expect(row?.company_id).toBe(ALPHA);
    expect(Number(row?.ugx_amount)).toBe(38000);
    expect(Number(row?.margin)).toBe(1000);
  });

  it("refuses a trade on another company's branch", async () => {
    const before = await db.ownerQuery<{ n: number }>(
      "select count(*)::int as n from public.fx_transactions where company_id = $1",
      [BETA],
    );

    await expect(
      rpc(
        db.asUser(USERS.alphaAdmin),
        "public.record_fx_transaction($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12)",
        ["sell", "USD", 10, 3800, 3700, "cash", FIXTURE.betaBranch, "", "", "", null, "fx-alpha-beta"],
      ),
    ).rejects.toThrow();

    const after = await db.ownerQuery<{ n: number }>(
      "select count(*)::int as n from public.fx_transactions where company_id = $1",
      [BETA],
    );
    expect(after[0]!.n).toBe(before[0]!.n);
  });

  it("refuses a role that cannot trade forex", async () => {
    await expect(
      rpc(
        db.asUser(USERS.alphaTeller),
        "public.record_fx_transaction($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12)",
        ["buy", "USD", 5, 3700, 3700, "cash", FIXTURE.alphaBranch, "", "", "", null, null],
      ),
    ).rejects.toThrow(/cannot record forex transactions/);
  });

  it("returns the same trade for a repeated idempotency key", async () => {
    const call = "public.record_fx_transaction($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12)";
    const params = ["buy", "USD", 7, 3700, 3700, "cash", FIXTURE.alphaBranch, "", "", "", null, "fx-alpha-repeat"];
    const first = await rpc<string>(db.asUser(USERS.alphaAdmin), call, params);
    const second = await rpc<string>(db.asUser(USERS.alphaAdmin), call, params);
    expect(second).toBe(first);

    const rows = await db.ownerQuery<{ n: number }>(
      "select count(*)::int as n from public.fx_transactions where company_id = $1 and idempotency_key = $2",
      [ALPHA, "fx-alpha-repeat"],
    );
    expect(rows[0]!.n).toBe(1);
  });
});

describe("expenses and income", () => {
  it("records an expense and an income inside the caller's company", async () => {
    const alphaAdmin = db.asUser(USERS.alphaAdmin);
    const expense = await rpc<string>(
      alphaAdmin,
      "public.record_expense($1,$2,$3,$4,$5,$6,$7,$8,$9)",
      [null, "rent", "Alpha shop rent", 25000, "cash", FIXTURE.alphaBranch, "", "", "exp-own"],
    );
    const income = await rpc<string>(
      alphaAdmin,
      "public.record_income($1,$2,$3,$4,$5,$6,$7,$8,$9)",
      [null, "other_income", "Alpha sundry income", 15000, "cash", FIXTURE.alphaBranch, "", "", "inc-own"],
    );

    expect(await companyOf("expenses", expense)).toBe(ALPHA);
    expect(await companyOf("incomes", income)).toBe(ALPHA);
  });

  it("refuses an expense or income posted to another company's branch", async () => {
    const alphaAdmin = db.asUser(USERS.alphaAdmin);

    await expect(
      rpc(
        alphaAdmin,
        "public.record_expense($1,$2,$3,$4,$5,$6,$7,$8,$9)",
        [null, "rent", "Beta branch rent", 25000, "cash", FIXTURE.betaBranch, "", "", "exp-beta"],
      ),
    ).rejects.toThrow();

    await expect(
      rpc(
        alphaAdmin,
        "public.record_income($1,$2,$3,$4,$5,$6,$7,$8,$9)",
        [null, "other_income", "Beta branch income", 15000, "cash", FIXTURE.betaBranch, "", "", "inc-beta"],
      ),
    ).rejects.toThrow();

    const rows = await db.ownerQuery<{ n: number }>(
      "select count(*)::int as n from public.expenses where company_id = $1 and description = $2",
      [BETA, "Beta branch rent"],
    );
    expect(rows[0]!.n).toBe(0);
  });
});

describe("mobile money", () => {
  it("records a deposit for the caller's own company", async () => {
    const id = await rpc<string>(
      db.asUser(USERS.alphaTeller),
      "public.record_momo_transaction($1,$2,$3,$4,$5)",
      ["mtn", "deposit", 5000, 100, FIXTURE.alphaBranch],
    );
    expect(await companyOf("momo_transactions", id)).toBe(ALPHA);
  });

  it("refuses a deposit on another company's branch", async () => {
    await expect(
      rpc(
        db.asUser(USERS.alphaTeller),
        "public.record_momo_transaction($1,$2,$3,$4,$5)",
        ["mtn", "deposit", 5000, 100, FIXTURE.betaBranch],
      ),
    ).rejects.toThrow();
  });

  it("refuses a network that only exists in the other company", async () => {
    await expect(
      rpc(
        db.asUser(USERS.alphaTeller),
        "public.record_momo_transaction($1,$2,$3,$4,$5)",
        [FIXTURE.betaOnlyNetwork, "deposit", 5000, 100, FIXTURE.alphaBranch],
      ),
    ).rejects.toThrow(/float account|network/i);
  });

  it("refuses a split withdrawal on another company's branch or network", async () => {
    await expect(
      rpc(
        db.asUser(USERS.alphaTeller),
        "public.record_momo_withdrawal_split($1,$2,$3,$4,$5,$6)",
        ["mtn", FIXTURE.betaBranch, 20000, 500, "USD", 5],
      ),
    ).rejects.toThrow();

    await expect(
      rpc(
        db.asUser(USERS.alphaTeller),
        "public.record_momo_withdrawal_split($1,$2,$3,$4,$5,$6)",
        [FIXTURE.betaOnlyNetwork, FIXTURE.alphaBranch, 20000, 500, "USD", 5],
      ),
    ).rejects.toThrow();
  });

  it("gives a float to the caller's own staff only", async () => {
    const id = await rpc<string>(
      db.asUser(USERS.alphaAdmin),
      "public.allocate_momo_staff_float($1,$2,$3,$4,$5)",
      [USERS.alphaTeller, "mtn", "UGX", 5000, "test top-up"],
    );
    expect(await companyOf("momo_staff_floats", id)).toBe(ALPHA);

    await expect(
      rpc(
        db.asUser(USERS.alphaAdmin),
        "public.allocate_momo_staff_float($1,$2,$3,$4,$5)",
        [USERS.betaTeller, "mtn", "UGX", 5000, "cross-company"],
      ),
    ).rejects.toThrow();
  });
});

describe("corrections and reversals", () => {
  it("amends and voids a trade the caller recorded", async () => {
    const alphaAdmin = db.asUser(USERS.alphaAdmin);
    const trade = await rpc<string>(
      alphaAdmin,
      "public.record_fx_transaction($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12)",
      ["sell", "USD", 20, 3800, 3700, "cash", FIXTURE.alphaBranch, "", "", "", null, "fx-to-amend"],
    );

    const replacement = await rpc<string>(
      alphaAdmin,
      "public.amend_fx_transaction($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13)",
      [trade, "sell", "USD", 12, 3800, 3700, "cash", FIXTURE.alphaBranch, "", "", "", null, "wrong amount"],
    );
    expect(replacement).not.toBe(trade);
    expect(await companyOf("fx_transactions", replacement)).toBe(ALPHA);

    const voidable = await rpc<string>(
      alphaAdmin,
      "public.record_fx_transaction($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12)",
      ["buy", "USD", 3, 3700, 3700, "cash", FIXTURE.alphaBranch, "", "", "", null, "fx-to-void"],
    );
    const reversal = await rpc<string>(
      alphaAdmin,
      "public.void_fx_transaction($1,$2)",
      [voidable, "entered twice"],
    );
    expect(reversal).toMatch(/^[0-9a-f-]{36}$/);
    const deleted = await ownRow<{ n: number }>(
      "select count(*)::int as n from public.fx_deletions where company_id = $1 and fx_id = $2",
      [ALPHA, voidable],
    );
    expect(deleted?.n).toBe(1);
  });

  it("refuses to amend or void another company's trade", async () => {
    const alphaAdmin = db.asUser(USERS.alphaAdmin);

    await expect(
      rpc(
        alphaAdmin,
        "public.amend_fx_transaction($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13)",
        [FIXTURE.betaFx, "sell", "USD", 12, 3800, 3700, "cash", FIXTURE.betaBranch, "", "", "", null, "cross company"],
      ),
    ).rejects.toThrow();

    await expect(
      rpc(alphaAdmin, "public.void_fx_transaction($1,$2)", [FIXTURE.betaFx, "cross company"]),
    ).rejects.toThrow();
  });

  it("reverses and corrects a mobile money entry the caller recorded", async () => {
    const alphaAdmin = db.asUser(USERS.alphaAdmin);
    const deposit = await rpc<string>(
      alphaAdmin,
      "public.record_momo_transaction($1,$2,$3,$4,$5)",
      ["mtn", "deposit", 8000, 150, FIXTURE.alphaBranch],
    );

    await expect(
      rpc(alphaAdmin, "public.reverse_momo_transaction($1,$2)", [deposit, "customer changed mind"]),
    ).resolves.toBeTruthy();

    const second = await rpc<string>(
      alphaAdmin,
      "public.record_momo_transaction($1,$2,$3,$4,$5)",
      ["mtn", "deposit", 9000, 150, FIXTURE.alphaBranch],
    );
    const corrected = await rpc<string>(
      alphaAdmin,
      "public.correct_momo_transaction($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15)",
      [second, "mtn", "deposit", 9500, 150, FIXTURE.alphaBranch, null, "", "", "", null, null, "UGX", null, "amount typed wrong"],
    );
    expect(corrected).not.toBe(second);
  });

  it("refuses to reverse or correct another company's mobile money entry", async () => {
    const alphaAdmin = db.asUser(USERS.alphaAdmin);

    await expect(
      rpc(alphaAdmin, "public.reverse_momo_transaction($1,$2)", [FIXTURE.betaMomo, "cross company"]),
    ).rejects.toThrow();

    await expect(
      rpc(
        alphaAdmin,
        "public.correct_momo_transaction($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15)",
        [FIXTURE.betaMomo, "mtn", "withdrawal", 90000, 1800, FIXTURE.betaBranch, null, "", "", "", null, null, "UGX", null, "cross company"],
      ),
    ).rejects.toThrow();
  });
});

describe("pending withdrawals", () => {
  async function pendingId(companyId: string) {
    const row = await ownRow<{ id: string }>(
      "select id from public.momo_pending_withdrawals where company_id = $1 and status = 'pending'",
      [companyId],
    );
    return row!.id;
  }

  it("refuses to collect or cancel another company's pending withdrawal", async () => {
    const alphaAdmin = db.asUser(USERS.alphaAdmin);
    const betaPending = await pendingId(BETA);

    await expect(
      rpc(alphaAdmin, "public.collect_pending_momo_withdrawal($1)", [betaPending]),
    ).rejects.toThrow();

    await expect(
      rpc(alphaAdmin, "public.cancel_pending_momo_withdrawal($1,$2)", [betaPending, "cross company"]),
    ).rejects.toThrow();

    const row = await ownRow<{ status: string }>(
      "select status from public.momo_pending_withdrawals where id = $1",
      [betaPending],
    );
    expect(row?.status).toBe("pending");
  });

  it("collects the caller's own pending withdrawal", async () => {
    const alphaAdmin = db.asUser(USERS.alphaAdmin);
    const alphaPending = await pendingId(ALPHA);

    const momoId = await rpc<string>(
      alphaAdmin,
      "public.collect_pending_momo_withdrawal($1)",
      [alphaPending],
    );
    expect(await companyOf("momo_transactions", momoId)).toBe(ALPHA);
  });
});

describe("reference data", () => {
  it("keeps currency changes inside the caller's company", async () => {
    const alphaAdmin = db.asUser(USERS.alphaAdmin);

    await rpc(alphaAdmin, "public.delete_fx_currency($1)", ["EUR"]);
    await rpc(alphaAdmin, "public.save_fx_currency($1,$2)", ["GBP", "Pound Sterling"]);

    const alpha = await db.ownerQuery<{ code: string }>(
      "select code from public.fx_currencies where company_id = $1 order by code",
      [ALPHA],
    );
    const beta = await db.ownerQuery<{ code: string }>(
      "select code from public.fx_currencies where company_id = $1 order by code",
      [BETA],
    );
    // CDF is seeded for every company, so it is present whatever the caller adds.
    expect(alpha.map((row) => row.code)).toEqual(["CDF", "GBP", "USD"]);
    expect(beta.map((row) => row.code)).toEqual(["CDF", "EUR", "GBP", "USD"]);
  });

  it("refuses to delete the Congolese franc the floats rely on", async () => {
    const alphaAdmin = db.asUser(USERS.alphaAdmin);

    await expect(rpc(alphaAdmin, "public.delete_fx_currency($1)", ["CDF"])).rejects.toThrow(
      /Congolese franc/,
    );

    const cdf = await db.ownerQuery<{ code: string }>(
      "select code from public.fx_currencies where company_id = $1 and code = 'CDF'",
      [ALPHA],
    );
    expect(cdf).toEqual([{ code: "CDF" }]);
  });

  it("keeps mobile money network changes inside the caller's company", async () => {
    const alphaAdmin = db.asUser(USERS.alphaAdmin);

    await rpc(alphaAdmin, "public.save_momo_network($1,$2,$3,$4,$5)", [
      FIXTURE.betaOnlyNetwork,
      "Airtel Money",
      "1000",
      true,
      100,
    ]);
    await rpc(alphaAdmin, "public.delete_momo_network($1)", [FIXTURE.betaOnlyNetwork]);

    const beta = await db.ownerQuery<{ code: string }>(
      "select code from public.momo_networks where company_id = $1 order by code",
      [BETA],
    );
    expect(beta.map((row) => row.code)).toEqual(["airtel", "mtn"]);
  });

  it("gives a second network with the same display name its own six floats", async () => {
    const alphaAdmin = db.asUser(USERS.alphaAdmin);
    const code = "mtn_second";

    // momo_networks has no unique display name, so a second network may well be
    // called "MTN Mobile Money". It must still get its own float accounts.
    await rpc(alphaAdmin, "public.save_momo_network($1,$2,$3,$4,$5)", [
      code,
      "MTN Mobile Money",
      null,
      true,
      100,
    ]);
    try {
      const floats = await db.ownerQuery<{ network: string; n: number; accounts: number }>(
        `select network,
                count(*)::int as n,
                count(distinct float_account_code)::int as accounts
           from public.momo_network_floats
          where company_id = $1 and network in ('mtn', $2)
          group by network
          order by network`,
        [ALPHA, code],
      );
      expect(floats).toEqual([
        { network: "mtn", n: 6, accounts: 6 },
        { network: code, n: 6, accounts: 6 },
      ]);
    } finally {
      await rpc(alphaAdmin, "public.delete_momo_network($1)", [code]);
    }
  });
});
