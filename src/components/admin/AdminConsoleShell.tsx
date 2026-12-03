import type { ReactNode } from "react";
import { BrandMark } from "@/components/auth/BrandMark";
import { LanguageToggle } from "@/components/layout/LanguageToggle";
import { useSession } from "@/hooks/use-session";
import { cn } from "@/lib/utils";

export type AdminSection = "requests" | "companies" | "subscriptions" | "activity";

interface AdminConsoleShellProps {
  section: AdminSection;
  onSectionChange: (section: AdminSection) => void;
  pendingRequests: number;
  companyCount: number;
  title: string;
  description: string;
  children: ReactNode;
}

const SECTIONS: { id: AdminSection; label: string; group: string }[] = [
  { id: "requests", label: "Subscription requests", group: "Operations" },
  { id: "companies", label: "Companies", group: "Operations" },
  { id: "subscriptions", label: "Subscriptions", group: "Finance" },
  { id: "activity", label: "Activity log", group: "Administration" },
];

const GROUPS = ["Operations", "Finance", "Administration"] as const;

/**
 * Dedicated Admin Console chrome for /admin: a dark green sidebar that lists
 * only the platform sections, and a page header. The company data and panels
 * are passed in, so this stays presentation-only.
 */
export function AdminConsoleShell({
  section,
  onSectionChange,
  pendingRequests,
  companyCount,
  title,
  description,
  children,
}: AdminConsoleShellProps) {
  const { viewer, signOut } = useSession();
  const name = viewer?.displayName?.trim() || viewer?.email || "Platform staff";

  function badgeFor(id: AdminSection): number {
    if (id === "requests") return pendingRequests;
    if (id === "companies") return companyCount;
    return 0;
  }

  return (
    <div className="flex min-h-screen bg-[#0b1f16] text-[#e8f5ee]">
      <aside className="flex w-64 shrink-0 flex-col border-r border-white/10 bg-[#0a3d24]">
        <div className="flex flex-col items-center gap-2 px-5 pb-4 pt-6">
          <BrandMark />
          <p className="text-[11px] font-semibold uppercase tracking-[0.2em] text-[#8fe3b1]">
            Admin Console
          </p>
        </div>

        <nav className="flex min-h-0 flex-1 flex-col overflow-y-auto px-3 pb-2">
          {GROUPS.map((group) => (
            <div key={group} className="mb-3">
              <p className="mb-1 px-3 pt-2 text-[10px] font-semibold uppercase tracking-[0.14em] text-[#8fe3b1]/70">
                {group}
              </p>
              <div className="space-y-0.5">
                {SECTIONS.filter((item) => item.group === group).map((item) => {
                  const badge = badgeFor(item.id);
                  const active = section === item.id;
                  return (
                    <button
                      key={item.id}
                      type="button"
                      onClick={() => onSectionChange(item.id)}
                      aria-current={active ? "page" : undefined}
                      className={cn(
                        "flex w-full cursor-pointer items-center gap-2.5 rounded-xl px-3 py-2.5 text-start text-sm font-medium transition-colors",
                        active
                          ? "bg-[#1f7a4a] text-white"
                          : "text-[#d6efe0] hover:bg-white/10 hover:text-white",
                      )}
                    >
                      <span className="truncate">{item.label}</span>
                      {badge > 0 && (
                        <span className="ms-auto rounded-full bg-[#f5b400] px-2 py-0.5 text-[11px] font-semibold text-[#1b1b1b]">
                          {badge}
                        </span>
                      )}
                    </button>
                  );
                })}
              </div>
            </div>
          ))}
        </nav>

        <div className="space-y-3 border-t border-white/10 p-3">
          <div className="flex items-center gap-2.5 px-2 py-1">
            <div className="flex h-9 w-9 items-center justify-center rounded-full bg-[#1f7a4a] text-sm font-semibold">
              {name[0]?.toUpperCase() ?? "A"}
            </div>
            <div className="min-w-0 leading-tight">
              <div className="truncate text-sm font-semibold">{name}</div>
              <div className="truncate text-[11px] text-[#8fe3b1]">Super Admin</div>
            </div>
          </div>
          <div className="grid grid-cols-2 gap-2">
            <button
              type="button"
              onClick={() => void signOut()}
              className="cursor-pointer rounded-xl bg-white/10 px-3 py-2 text-xs font-medium text-white hover:bg-white/20"
            >
              Logout
            </button>
            <LanguageToggle />
          </div>
        </div>
      </aside>

      <div className="flex min-w-0 flex-1 flex-col bg-[#0f2a1d]">
        <header className="flex flex-col gap-1 border-b border-white/10 px-8 py-5">
          <h1 className="text-2xl font-semibold tracking-tight text-white">{title}</h1>
          <p className="text-sm text-[#b8dcc8]">{description}</p>
        </header>
        <main className="min-w-0 flex-1 p-8">{children}</main>
      </div>
    </div>
  );
}
