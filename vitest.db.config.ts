// Database regression suite. Separate from vitest.config.ts on purpose: these
// tests create throwaway Postgres databases, run the real migrations and drop
// them again, so they need Node (not jsdom), one file at a time (the bootstrap
// creates server-wide roles) and generous timeouts.
//
// Requires TEST_DATABASE_URL (a superuser connection to a disposable server);
// see .github/workflows/db-tests.yml for the CI service.

import { defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    environment: "node",
    include: ["supabase/tests/**/*.test.ts"],
    fileParallelism: false,
    hookTimeout: 180_000,
    testTimeout: 30_000,
  },
});
