import { createFileRoute } from "@tanstack/react-router";

import { CompanySignIn } from "@/components/auth/CompanySignIn";

/**
 * The sign-in for client companies. Each company's staff open this address to
 * reach their own portal; it is kept out of search results like the other logins.
 */
export const Route = createFileRoute("/portal")({
  head: () => ({
    meta: [
      { title: "Company sign in — FinDesk" },
      { name: "description", content: "Sign in to your company portal." },
      { name: "robots", content: "noindex, nofollow" },
    ],
  }),
  component: CompanySignIn,
});
