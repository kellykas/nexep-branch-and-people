import { createContext, useContext, useEffect, useMemo, useState, type ReactNode } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { useRouterState } from "@tanstack/react-router";
import type { Session } from "@supabase/supabase-js";

import {
  authErrorMessage,
  getSession,
  onAuthStateChange,
  signIn as signInRequest,
  signOut as signOutRequest,
  viewerQuery,
  type Viewer,
} from "@/services/auth.service";

export type SessionStatus = "loading" | "signed_out" | "loading_viewer" | "signed_in";

interface SessionContextValue {
  status: SessionStatus;
  session: Session | null;
  viewer: Viewer | null;
  viewerError: string | null;
  signIn: (email: string, password: string) => Promise<void>;
  signOut: () => Promise<void>;
  refreshViewer: () => Promise<void>;
}

const SessionContext = createContext<SessionContextValue | undefined>(undefined);

/**
 * A recovery link carries `type=recovery` in the hash, or a `code` to exchange
 * on a PKCE project. Read once at import time: the auth client consumes those
 * tokens on its first call and clears them from the address bar.
 */
function hasRecoveryTokens(): boolean {
  if (typeof window === "undefined") return false;
  const hash = new URLSearchParams(window.location.hash.replace(/^#/, ""));
  const search = new URLSearchParams(window.location.search);
  return hash.get("type") === "recovery" || search.has("code");
}

const RECOVERY_LINK_AT_LOAD = hasRecoveryTokens();

/**
 * Holds the Supabase session and the signed-in viewer (profile, roles,
 * branches). The session is resolved in the browser only, so nothing here runs
 * during SSR; protected pages render a loading state until it resolves.
 */
export function SessionProvider({ children }: { children: ReactNode }) {
  const queryClient = useQueryClient();
  const [session, setSession] = useState<Session | null | undefined>(undefined);
  const [recovery, setRecovery] = useState(RECOVERY_LINK_AT_LOAD);
  const pathname = useRouterState({ select: (state) => state.location.pathname });

  useEffect(() => {
    let active = true;

    getSession()
      .then((next) => {
        if (active) setSession(next);
      })
      .catch(() => {
        if (active) setSession(null);
      });

    const unsubscribe = onAuthStateChange((event, next) => {
      if (!active) return;
      setSession(next);
      // A recovery link the client consumed itself: the tokens are gone from the
      // URL by now, but the session is not a normal sign-in.
      if (event === "PASSWORD_RECOVERY") setRecovery(true);
    });

    return () => {
      active = false;
      unsubscribe();
    };
  }, []);

  const viewerResult = useQuery({
    ...viewerQuery(session?.user.id ?? "", session?.user.email ?? null),
    enabled: Boolean(session),
    retry: false,
  });

  const value = useMemo<SessionContextValue>(() => {
    const status: SessionStatus =
      session === undefined
        ? "loading"
        : session === null
          ? "signed_out"
          : viewerResult.isPending
            ? "loading_viewer"
            : "signed_in";

    return {
      status,
      session: session ?? null,
      viewer: viewerResult.data ?? null,
      viewerError: viewerResult.error
        ? authErrorMessage((viewerResult.error as Error).message)
        : null,
      signIn: async (email, password) => {
        await signInRequest(email, password);
        setSession((await getSession()) ?? null);
      },
      signOut: async () => {
        await signOutRequest();
        queryClient.removeQueries({ queryKey: ["viewer"] });
        setSession(null);
      },
      refreshViewer: async () => {
        await queryClient.invalidateQueries({ queryKey: ["viewer"] });
      },
    };
  }, [session, viewerResult.data, viewerResult.error, viewerResult.isPending, queryClient]);

  /**
   * An old or misconfigured recovery link can land on the site root and sign the
   * administrator in without a password, which looks like a finished sign-in.
   * Send that session to the set-password page instead of the dashboard. The
   * query and hash travel with it so a PKCE code or recovery tokens are still
   * there for the page that reads them.
   */
  useEffect(() => {
    if (!recovery) return;
    if (pathname === "/reset-password") {
      setRecovery(false);
      return;
    }
    window.location.replace(
      `/reset-password${window.location.search}${window.location.hash}`,
    );
  }, [recovery, pathname]);

  return <SessionContext.Provider value={value}>{children}</SessionContext.Provider>;
}

export function useSession(): SessionContextValue {
  const context = useContext(SessionContext);
  if (!context) throw new Error("useSession must be used inside SessionProvider");
  return context;
}
