import { describe, expect, it, vi } from "vitest";

const query = vi.hoisted(() => ({ entryPages: [] as number[], lineIds: [] as string[][] }));
vi.mock("@/services/backend-client", () => ({
  supabase: {
    from: (table: string) => {
      let ids: string[] = [];
      const builder = {
        select: () => builder,
        lte: () => builder,
        eq: () => builder,
        order: () => builder,
        in: (_column: string, selectedIds: string[]) => { ids = selectedIds; return builder; },
        range: async (from: number, to: number) => {
          if (table === "journal_entries") {
            query.entryPages.push(from);
            const entries = Array.from({ length: 1001 }, (_, index) => ({
              id: `entry-${index}`, reference: `JV-${index}`, entry_date: "2026-11-01",
              description: "Opening", entry_type: "manual", created_at: "2026-11-01T00:00:00Z",
            }));
            return { data: entries.slice(from, to + 1), error: null };
          }
          query.lineIds.push(ids);
          return { data: ids.map((entry_id) => ({ entry_id, side: "debit", amount: "0.01", memo: "" })).slice(from, to + 1), error: null };
        },
      };
      return builder;
    },
  },
}));

import { loadAccountHistory } from "./ledger.service";

describe("account history paging", () => {
  it("keeps the 1001st posting and bounds entry filters", async () => {
    const history = await loadAccountHistory("account-1", "2026-11-30");
    expect(query.entryPages).toEqual([0, 1000]);
    expect(history).toHaveLength(1001);
    expect(history.at(-1)?.entryId).toBe("entry-1000");
    expect(history.reduce((total, row) => total + row.amount.minor, 0n)).toBe(1001n);
    expect(query.lineIds.every((ids) => ids.length <= 100)).toBe(true);
  });
});