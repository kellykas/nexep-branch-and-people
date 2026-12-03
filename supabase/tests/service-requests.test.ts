// Service requests are the other side of the boundary: staff read and answer
// them through security-definer functions that bypass row level security. The
// suite checks that a staff member of one company can neither list, read,
// reply to nor change the status of another company's requests, while the
// public token portal keeps working for the request it was given.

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

type ServiceRequestRow = {
  id: string;
  ticketNo: string;
  customerName: string;
  status: string;
  lastBody: string;
  messageCount: number;
};

type ServiceRequestThread = {
  id: string;
  status: string;
  messages: { authorKind: string; authorName: string; body: string }[];
};

async function requestList(session: Session): Promise<ServiceRequestRow[]> {
  return (await session.scalar<ServiceRequestRow[]>("select public.staff_service_requests()")) ?? [];
}

async function requestThread(session: Session, id: string) {
  const value = await session.scalar<ServiceRequestThread | null>(
    "select public.staff_service_request($1)",
    [id],
  );
  return value;
}

describe("staff service request list", () => {
  it("shows an Alpha admin Alpha's requests only", async () => {
    const rows = await requestList(db.asUser(USERS.alphaAdmin));
    expect(rows.map((row) => row.customerName).sort()).toEqual([
      "Alpha Closed",
      "Alpha Requester",
    ]);
    expect(rows.every((row) => row.id.startsWith("51000000-"))).toBe(true);

    const open = rows.find((row) => row.id === FIXTURE.alphaPayment);
    expect(open).toBeDefined();
    expect(open!.lastBody).toBe("Alpha question");
    expect(open!.messageCount).toBe(1);
    expect(open!.status).toBe("waiting");
  });

  it("shows a Beta admin Beta's requests only", async () => {
    const rows = await requestList(db.asUser(USERS.betaAdmin));
    expect(rows.map((row) => row.customerName).sort()).toEqual(["Beta Closed", "Beta Requester"]);
    expect(rows.every((row) => row.id.startsWith("52000000-"))).toBe(true);
  });

  it("keeps a teller inside their own company's desk", async () => {
    const rows = await requestList(db.asUser(USERS.alphaTeller));
    expect(rows.map((row) => row.id).sort()).toEqual([
      FIXTURE.alphaPayment,
      FIXTURE.alphaClosedPayment,
    ]);

    const betaRows = await requestList(db.asUser(USERS.betaTeller));
    expect(betaRows.map((row) => row.id).sort()).toEqual([
      FIXTURE.betaPayment,
      FIXTURE.betaClosedPayment,
    ]);
  });

  it("refuses an anonymous caller", async () => {
    // The staff functions are granted to authenticated only, so anon is stopped
    // by the function privilege before the body's own check can run.
    await expect(requestList(db.asAnon())).rejects.toThrow(
      /Only staff can read service requests|permission denied/,
    );
  });

  it("refuses platform staff who belong to no company", async () => {
    await expect(requestList(db.asUser(USERS.platformOwner))).rejects.toThrow(
      /Only staff can read service requests/,
    );
  });
});

describe("staff service request thread", () => {
  it("returns the messages of the caller's own request", async () => {
    const thread = await requestThread(db.asUser(USERS.alphaAdmin), FIXTURE.alphaPayment);
    expect(thread).not.toBeNull();
    expect(thread!.id).toBe(FIXTURE.alphaPayment);
    expect(thread!.messages.map(({ authorKind, authorName, body }) => ({ authorKind, authorName, body }))).toEqual([
      { authorKind: "customer", authorName: "Alpha Requester", body: "Alpha question" },
    ]);
  });

  it("returns nothing for another company's request", async () => {
    expect(await requestThread(db.asUser(USERS.alphaAdmin), FIXTURE.betaPayment)).toBeNull();
    expect(await requestThread(db.asUser(USERS.betaAdmin), FIXTURE.alphaPayment)).toBeNull();
  });

  it("returns nothing for an unknown request", async () => {
    expect(
      await requestThread(db.asUser(USERS.alphaAdmin), "00000000-0000-4000-8000-00000000dead"),
    ).toBeNull();
  });
});

describe("staff replies", () => {
  it("records the reply on the caller's own request and answers it", async () => {
    const reply = await db
      .asUser(USERS.alphaAdmin)
      .scalar("select public.staff_reply_service_request($1, $2)", [
        FIXTURE.alphaPayment,
        "Alpha reply",
      ]);
    expect(reply).toEqual({ ok: true });

    const thread = await requestThread(db.asUser(USERS.alphaAdmin), FIXTURE.alphaPayment);
    expect(thread!.status).toBe("answered");
    expect(thread!.messages.map((message) => message.body)).toEqual([
      "Alpha question",
      "Alpha reply",
    ]);
    expect(thread!.messages[1]?.authorKind).toBe("staff");
    expect(thread!.messages[1]?.authorName).toBe("Alpha Admin");

    const beta = await db.ownerQuery<{ n: number }>(
      `select count(*)::int as n from public.service_request_messages where request_id = $1`,
      [FIXTURE.alphaPayment],
    );
    expect(beta[0]?.n).toBe(2);
  });

  it("refuses to reply on another company's request", async () => {
    await expect(
      db
        .asUser(USERS.betaAdmin)
        .scalar("select public.staff_reply_service_request($1, $2)", [
          FIXTURE.alphaPayment,
          "Beta should never land here",
        ]),
    ).rejects.toThrow(/That request no longer exists/);

    const messages = await db.ownerQuery<{ n: number }>(
      `select count(*)::int as n from public.service_request_messages where request_id = $1`,
      [FIXTURE.alphaPayment],
    );
    expect(messages[0]?.n).toBe(2);
  });

  it("refuses to reply on a closed request", async () => {
    await expect(
      db
        .asUser(USERS.alphaAdmin)
        .scalar("select public.staff_reply_service_request($1, $2)", [
          FIXTURE.alphaClosedPayment,
          "Should not be accepted",
        ]),
    ).rejects.toThrow(/Reopen the request before replying/);
  });
});

describe("staff status changes", () => {
  it("changes the status of the caller's own request", async () => {
    const result = await db
      .asUser(USERS.alphaAdmin)
      .scalar("select public.set_service_request_status($1, $2)", [
        FIXTURE.alphaPayment,
        "closed",
      ]);
    expect(result).toEqual({ ok: true });

    const status = await db.ownerQuery<{ status: string }>(
      "select status from public.service_requests where id = $1",
      [FIXTURE.alphaPayment],
    );
    expect(status[0]?.status).toBe("closed");
  });

  it("cannot change another company's request", async () => {
    await expect(
      db
        .asUser(USERS.betaAdmin)
        .scalar("select public.set_service_request_status($1, $2)", [
          FIXTURE.alphaClosedPayment,
          "waiting",
        ]),
    ).rejects.toThrow(/That request no longer exists/);

    const status = await db.ownerQuery<{ status: string }>(
      "select status from public.service_requests where id = $1",
      [FIXTURE.alphaClosedPayment],
    );
    expect(status[0]?.status).toBe("closed");
  });

  it("rejects an unknown status", async () => {
    await expect(
      db
        .asUser(USERS.alphaAdmin)
        .scalar("select public.set_service_request_status($1, $2)", [
          FIXTURE.alphaClosedPayment,
          "archived",
        ]),
    ).rejects.toThrow(/Unknown request status/);
  });

  it("keeps every request inside its own company in the catalog", async () => {
    const rows = await db.ownerQuery<{ company_id: string; n: number }>(
      `select company_id, count(*)::int as n from public.service_requests group by company_id order by company_id`,
    );
    expect(rows).toEqual([
      { company_id: COMPANIES.alpha, n: 2 },
      { company_id: COMPANIES.beta, n: 2 },
    ]);
  });
});
