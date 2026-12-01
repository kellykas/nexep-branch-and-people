// The security-definer functions anonymous visitors reach: staff ID cards,
// shared receipts and the public service-request portal. They bypass row level
// security by design, so the suite checks that each one resolves every joined
// row inside the company that owns the token or receipt, and that no token
// returns another company's data.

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

// RPC payloads are jsonb with no generated types; each test asserts the fields
// it reads, so the helper hands back the raw object.
async function rpcJson(session: Session, text: string, params: unknown[]): Promise<any> {
  return session.scalar<unknown>(text, params);
}

describe("get_staff_id_card", () => {
  it("resolves an Alpha card to Alpha's branch, roles and settings", async () => {
    const card = await rpcJson(db.asAnon(), "select public.get_staff_id_card($1)", [
      FIXTURE.alphaCardToken,
    ]);
    expect(card).not.toBeNull();
    expect(card!.displayName).toBe("Alpha Teller");
    expect(card!.companyName).toBe("Alpha Ltd");
    expect(card!.companyAddress).toBe("Alpha Road");
    expect(card!.branchName).toBe("Alpha Main");
    expect(card!.roles).toEqual(["mobile_money_teller"]);
  });

  it("resolves a Beta card to Beta's branch, roles and settings", async () => {
    const card = await rpcJson(db.asAnon(), "select public.get_staff_id_card($1)", [
      FIXTURE.betaCardToken,
    ]);
    expect(card).not.toBeNull();
    expect(card!.displayName).toBe("Beta Teller");
    expect(card!.companyName).toBe("Beta Ltd");
    expect(card!.companyAddress).toBe("Beta Road");
    expect(card!.branchName).toBe("Beta Main");
    expect(card!.roles).toEqual(["mobile_money_teller"]);
  });

  it("returns nothing for an unknown token", async () => {
    const card = await rpcJson(db.asAnon(), "select public.get_staff_id_card($1)", [
      "00000000-0000-4000-8000-00000000dead",
    ]);
    expect(card).toBeNull();
  });
});

describe("get_public_receipt", () => {
  it("prints Alpha's receipt with Alpha's branch and teller", async () => {
    const receipt = await rpcJson(db.asAnon(), "select public.get_public_receipt('fx', $1)", [
      FIXTURE.alphaFx,
    ]);
    expect(receipt).not.toBeNull();
    expect(receipt!.receiptNo).toBe("A-FX-1");
    expect(receipt!.branchName).toBe("Alpha Main");
    expect(receipt!.servedBy).toBe("Alpha Teller");

    const header = await rpcJson(
      db.asAnon(),
      "select public.get_public_receipt_company('fx', $1)",
      [FIXTURE.alphaFx],
    );
    expect(header).not.toBeNull();
    expect(header!.companyName).toBe("Alpha Ltd");
    expect(header!.taxNumber).toBe("TIN-ALPHA");
    expect(header!.receiptFooter).toBe("Alpha footer");
  });

  it("prints Beta's receipt with Beta's branch, teller and header", async () => {
    const receipt = await rpcJson(db.asAnon(), "select public.get_public_receipt('fx', $1)", [
      FIXTURE.betaFx,
    ]);
    expect(receipt).not.toBeNull();
    expect(receipt!.receiptNo).toBe("B-FX-1");
    expect(receipt!.branchName).toBe("Beta Main");
    expect(receipt!.servedBy).toBe("Beta Teller");
    expect(JSON.stringify(receipt)).not.toContain("Alpha");

    const header = await rpcJson(
      db.asAnon(),
      "select public.get_public_receipt_company('fx', $1)",
      [FIXTURE.betaFx],
    );
    expect(header).not.toBeNull();
    expect(header!.companyName).toBe("Beta Ltd");
    expect(header!.taxNumber).toBe("TIN-BETA");
    expect(header!.receiptFooter).toBe("Beta footer");
  });

  it("resolves a mobile money receipt's network, customer, branch and teller", async () => {
    const alpha = await rpcJson(db.asAnon(), "select public.get_public_receipt('momo', $1)", [
      FIXTURE.alphaMomo,
    ]);
    expect(alpha).not.toBeNull();
    expect(alpha!.networkName).toBe("MTN Mobile Money");
    expect(alpha!.customer).toBe("Alpha Customer");
    expect(alpha!.branchName).toBe("Alpha Main");
    expect(alpha!.servedBy).toBe("Alpha Teller");

    const beta = await rpcJson(db.asAnon(), "select public.get_public_receipt('momo', $1)", [
      FIXTURE.betaMomo,
    ]);
    expect(beta).not.toBeNull();
    expect(beta!.networkName).toBe("MTN Mobile Money");
    expect(beta!.customer).toBe("Beta Customer");
    expect(beta!.branchName).toBe("Beta Main");
    expect(beta!.servedBy).toBe("Beta Teller");
    expect(JSON.stringify(beta)).not.toContain("Alpha");
  });

  it("returns nothing for an unknown kind or an unknown id", async () => {
    expect(
      await rpcJson(db.asAnon(), "select public.get_public_receipt('loan', $1)", [FIXTURE.alphaFx]),
    ).toBeNull();
    expect(
      await rpcJson(db.asAnon(), "select public.get_public_receipt('fx', $1)", [
        "00000000-0000-4000-8000-00000000dead",
      ]),
    ).toBeNull();
    expect(
      await rpcJson(db.asAnon(), "select public.get_public_receipt_company('fx', $1)", [
        "00000000-0000-4000-8000-00000000dead",
      ]),
    ).toBeNull();
  });

  it("shows a signed-in teller of one company the same receipt as a stranger", async () => {
    const teller = db.asUser(USERS.alphaTeller);
    const receipt = await rpcJson(teller, "select public.get_public_receipt('fx', $1)", [
      FIXTURE.betaFx,
    ]);
    expect(receipt!.branchName).toBe("Beta Main");
    expect(receipt!.servedBy).toBe("Beta Teller");
  });
});

describe("public_branding", () => {
  it("gives a signed-in employee their own company's branding only", async () => {
    const alpha = await db
      .asUser(USERS.alphaAdmin)
      .query<{ app_name: string }>("select app_name from public.public_branding()");
    expect(alpha).toHaveLength(1);
    expect(alpha[0]?.app_name).toBe("Alpha Portal");

    const beta = await db
      .asUser(USERS.betaAdmin)
      .query<{ app_name: string }>("select app_name from public.public_branding()");
    expect(beta).toHaveLength(1);
    expect(beta[0]?.app_name).toBe("Beta Portal");
  });

  it("gives an anonymous visitor no company's branding while several companies are active", async () => {
    const rows = await db.asAnon().query("select app_name from public.public_branding()");
    expect(rows).toHaveLength(0);
  });
});

describe("public service requests", () => {
  it("returns the thread for a token, and only that thread", async () => {
    const alpha = await rpcJson(db.asAnon(), "select public.get_service_request($1)", [
      FIXTURE.alphaRequestToken,
    ]);
    expect(alpha).not.toBeNull();
    expect(alpha!.customerName).toBe("Alpha Requester");
    const bodies = (alpha!.messages as { body: string }[]).map((m) => m.body);
    expect(bodies).toContain("Alpha question");
    expect(JSON.stringify(alpha)).not.toContain("Beta");

    const beta = await rpcJson(db.asAnon(), "select public.get_service_request($1)", [
      FIXTURE.betaRequestToken,
    ]);
    expect(beta).not.toBeNull();
    expect(beta!.customerName).toBe("Beta Requester");
    expect(JSON.stringify(beta)).not.toContain("Alpha");
  });

  it("returns nothing for an unknown token", async () => {
    expect(
      await rpcJson(db.asAnon(), "select public.get_service_request($1)", ["no-such-token"]),
    ).toBeNull();
  });

  it("adds a customer message to the token's own request", async () => {
    const before = await db.ownerQuery<{ n: number }>(
      "select count(*)::int as n from public.service_request_messages where company_id = $1",
      [COMPANIES.beta],
    );
    await db
      .asAnon()
      .query("select public.add_service_request_message($1, $2)", [
        FIXTURE.betaRequestToken,
        "Beta follow-up",
      ]);
    const after = await db.ownerQuery<{ n: number }>(
      "select count(*)::int as n from public.service_request_messages where company_id = $1",
      [COMPANIES.beta],
    );
    expect(after[0]!.n).toBe(before[0]!.n + 1);

    const alpha = await rpcJson(db.asAnon(), "select public.get_service_request($1)", [
      FIXTURE.alphaRequestToken,
    ]);
    expect(JSON.stringify(alpha)).not.toContain("Beta follow-up");
  });

  it("refuses a message on a closed request and on an unknown token", async () => {
    await expect(
      db
        .asAnon()
        .query("select public.add_service_request_message($1, $2)", [
          "alpha-token-0002",
          "Are you still there?",
        ]),
    ).rejects.toThrow(/closed/i);

    await expect(
      db
        .asAnon()
        .query("select public.add_service_request_message($1, $2)", [
          "no-such-token",
          "Hello?",
        ]),
    ).rejects.toThrow(/not valid/i);
  });

  it("refuses an anonymous request while more than one company is active", async () => {
    await expect(
      db
        .asAnon()
        .query("select public.create_service_request($1, $2, $3, $4, $5)", [
          "Portal Visitor",
          "+256730000001",
          "visitor@example.test",
          "cash_transfer",
          "I would like to send money.",
        ]),
    ).rejects.toThrow(/company-specific link/i);
  });

  it("files an anonymous request under the only active company", async () => {
    await db.ownerQuery("update public.companies set active = false where id = $1", [
      COMPANIES.beta,
    ]);
    try {
      const active = await db.ownerQuery<{ n: number }>(
        "select count(*)::int as n from public.companies where active",
      );
      expect(active[0]?.n).toBe(1);
      const created = await rpcJson(db.asAnon(), "select public.create_service_request($1, $2, $3, $4, $5)", [
        "Portal Visitor",
        "+256730000002",
        "visitor@example.test",
        "cash_transfer",
        "I would like to send money.",
      ]);
      expect(created).not.toBeNull();
      expect(typeof created!.token).toBe("string");

      const stored = await db.ownerQuery<{ company_id: string }>(
        "select company_id from public.service_requests where token = $1",
        [created!.token],
      );
      expect(stored[0]?.company_id).toBe(COMPANIES.alpha);

      const created2 = await rpcJson(db.asAnon(), "select public.get_service_request($1)", [
        created!.token,
      ]);
      expect(created2!.customerName).toBe("Portal Visitor");
    } finally {
      await db.ownerQuery("update public.companies set active = true where id = $1", [
        COMPANIES.beta,
      ]);
    }
  });
});
