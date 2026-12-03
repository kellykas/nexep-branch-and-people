import { createFileRoute, redirect } from "@tanstack/react-router";

/** The platform screens moved to /admin. Old links and bookmarks land there. */
export const Route = createFileRoute("/platform")({
  beforeLoad: () => {
    throw redirect({ to: "/admin" });
  },
});
