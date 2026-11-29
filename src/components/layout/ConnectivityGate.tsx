import { useEffect, useState, type ReactNode } from "react";
import { WifiOff, RefreshCw } from "lucide-react";
import { Button } from "@/components/ui/button";
import { useLanguage } from "@/hooks/use-language";
import { initializeOfflineApp } from "@/lib/pwa";

/** No offline mutations or persisted financial data: reconnect before rendering controls. */
export function ConnectivityGate({ children }: { children: ReactNode }) {
  const [online, setOnline] = useState(true);
  const { t } = useLanguage();
  useEffect(() => {
    const update = () => setOnline(navigator.onLine);
    update();
    window.addEventListener("online", update);
    window.addEventListener("offline", update);
    void initializeOfflineApp().catch(() => undefined);
    return () => {
      window.removeEventListener("online", update);
      window.removeEventListener("offline", update);
    };
  }, []);

  if (online) return children;
  return (
    <main className="flex min-h-dvh flex-col items-center justify-center gap-4 bg-background px-6 text-center">
      <img src="/icons/icon-192.png" width="64" height="64" alt="" />
      <h1 className="text-2xl font-semibold text-foreground">FinDesk</h1>
      <WifiOff className="h-6 w-6 text-muted-foreground" aria-hidden="true" />
      <h2 className="text-lg font-medium text-foreground">{t("You're offline")}</h2>
      <p className="max-w-sm text-sm text-muted-foreground">{t("Reconnect to access your workspace. No transactions have been submitted.")}</p>
      <Button variant="outline" onClick={() => { if (navigator.onLine) window.location.reload(); }}>
        <RefreshCw aria-hidden="true" />{t("Check connection")}
      </Button>
    </main>
  );
}