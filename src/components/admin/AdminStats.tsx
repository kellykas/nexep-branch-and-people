import type { PlatformCompany } from "@/services/platform.service";

interface AdminStatsProps {
  companies: PlatformCompany[] | undefined;
}

interface Stat {
  label: string;
  value: number | null;
}

/**
 * Headline figures computed only from the platform companies directory. Each
 * number is a direct count or sum of fields that query returns; nothing is
 * estimated. While the directory loads, values show a dash.
 */
export function AdminStats({ companies }: AdminStatsProps) {
  const stats: Stat[] = companies
    ? [
        { label: "Companies", value: companies.length },
        { label: "Active", value: companies.filter((c) => c.active).length },
        { label: "Inactive", value: companies.filter((c) => !c.active).length },
        { label: "Staff accounts", value: companies.reduce((sum, c) => sum + c.staffCount, 0) },
        { label: "Branches", value: companies.reduce((sum, c) => sum + c.branchCount, 0) },
        { label: "Without an administrator", value: companies.filter((c) => !c.adminEmail).length },
      ]
    : [
        { label: "Companies", value: null },
        { label: "Active", value: null },
        { label: "Inactive", value: null },
        { label: "Staff accounts", value: null },
        { label: "Branches", value: null },
        { label: "Without an administrator", value: null },
      ];

  return (
    <div className="mb-6 grid grid-cols-2 gap-3 lg:grid-cols-3 xl:grid-cols-6">
      {stats.map((stat) => (
        <div key={stat.label} className="rounded-2xl border border-white/10 bg-[#0a3d24] px-4 py-4">
          <p className="text-xs font-medium text-[#8fe3b1]">{stat.label}</p>
          <p className="mt-2 text-2xl font-semibold tabular-nums text-white">{stat.value ?? "—"}</p>
        </div>
      ))}
    </div>
  );
}
