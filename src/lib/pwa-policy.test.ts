import { describe, expect, it } from "vitest";
import { canRegisterAppWorker, isCacheableAppPath } from "./pwa-policy";

const published = { production: true, embedded: false, hostname: "findesk.example.com", search: "" };

describe("offline app registration", () => {
  it("allows a published custom domain", () => expect(canRegisterAppWorker(published)).toBe(true));
  it("refuses development", () => expect(canRegisterAppWorker({ ...published, production: false })).toBe(false));
  it("refuses an iframe", () => expect(canRegisterAppWorker({ ...published, embedded: true })).toBe(false));
  it("honors the offline kill switch", () => expect(canRegisterAppWorker({ ...published, search: "?sw=off" })).toBe(false));
  it.each([
    "id-preview--87f52690-ad71-440c-87be-28f7918d0c60.lovable.app",
    "preview-v2--findesk.gpt-eng.com", "preview--findesk.gptengineer.run",
    "project--findesk-dev.lovable.app", "lovableproject.com", "app.lovableproject.com",
    "lovableproject-dev.com", "app.lovableproject-dev.com", "beta.lovable.dev", "app.beta.lovable.dev",
  ])("refuses preview %s", (hostname) => expect(canRegisterAppWorker({ ...published, hostname })).toBe(false));
  it("refuses the exact delegated preview", () => expect(canRegisterAppWorker({ ...published, delegatedPreviewHostname: published.hostname })).toBe(false));
  it("allows preview-looking custom domains", () => expect(canRegisterAppWorker({ ...published, hostname: "preview-v2--shop.example.com" })).toBe(true));
  it.each(["/~oauth", "/~oauth/callback", "/api/public/test", "/receipt/fx/token", "/id/token", "/request/token"])("never caches sensitive path %s", (path) => expect(isCacheableAppPath(path)).toBe(false));
  it.each(["/", "/ledger", "/staff-portal", "/reports"])("allows session-free shell %s", (path) => expect(isCacheableAppPath(path)).toBe(true));
});