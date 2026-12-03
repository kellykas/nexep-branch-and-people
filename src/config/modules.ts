/**
 * Single source of truth for application modules: navigation, page headers
 * and the phased roadmap. Add a module here before creating its route.
 */
import type { LucideIcon } from "lucide-react";
import {
  LayoutDashboard,
  BookOpen,
  Smartphone,
  Wallet,
  Users,
  MessagesSquare,
  IdCard,
  Building2,
  Receipt,
  FileBarChart,
  ShieldCheck,
  Settings,
  Globe,
} from "lucide-react";
import { can, type Permission, type Role } from "@/domain/roles";

export interface AppModule {
  path:
    | "/"
    | "/mobile-money"
    | "/cash"
    | "/customers"
    | "/requests"
    | "/employees"
    | "/ledger"
    | "/expenses"
    | "/reports"
    | "/audit"
    | "/settings"
    | "/admin";
  title: string;
  description: string;
  icon: LucideIcon;
  group: "Overview" | "Operations" | "Administration" | "Oversight";
  permission: Permission;
  /**
   * Platform modules belong to the team running FinDesk, not to a company.
   * No company role opens them; see `isModuleVisible`.
   */
  platformOnly?: boolean;
  /** Development phase in which the module becomes functional. */
  phase: number;
  plannedFeatures: string[];
}

/**
 * Whether a viewer may open a module. Platform modules are outside every
 * company's permission matrix, so only platform staff see them.
 */
export function isModuleVisible(
  module: AppModule,
  viewer: { roles: Role[]; platformStaff: boolean },
): boolean {
  if (module.platformOnly) return viewer.platformStaff;
  return can(viewer.roles, module.permission);
}

export const MODULES: AppModule[] = [
  {
    path: "/",
    title: "Dashboard",
    description: "Company-wide cash, float and performance overview.",
    icon: LayoutDashboard,
    group: "Overview",
    permission: "dashboard.view",
    phase: 3,
    plannedFeatures: [],
  },
  {
    path: "/mobile-money",
    title: "Mobile Money",
    description: "Manual recording of MTN and Airtel agency transactions.",
    icon: Smartphone,
    group: "Operations",
    permission: "momo.transact",
    phase: 5,
    plannedFeatures: [],
  },
  {
    path: "/cash",
    title: "Cash & Float",
    description: "Tills, safes, float top-ups, transfers and reconciliation.",
    icon: Wallet,
    group: "Operations",
    permission: "cash.manage",
    phase: 6,
    plannedFeatures: [
      "Teller tills and branch safes",
      "Opening and closing balances",
      "Float top-ups and inter-branch transfers",
      "Shortages, surpluses and reconciliation",
      "Approval workflows",
    ],
  },
  {
    path: "/customers",
    title: "Customers",
    description: "Customer records, identification and history.",
    icon: Users,
    group: "Operations",
    permission: "customers.view",
    phase: 4,
    plannedFeatures: ["Transaction history"],
  },
  {
    path: "/requests",
    title: "Customer Requests",
    description: "Service requests from the public form, answered in one thread.",
    icon: MessagesSquare,
    group: "Operations",
    permission: "requests.manage",
    phase: 8,
    plannedFeatures: [],
  },
  {
    path: "/employees",
    title: "Employees",
    description: "Staff profiles, roles and branch assignments.",
    icon: IdCard,
    group: "Administration",
    permission: "employees.manage",
    phase: 2,
    plannedFeatures: [
      "Employee profiles and account status",
      "Role and permission assignment",
      "Single or multi-branch assignments",
      "Activity history",
    ],
  },
  {
    path: "/expenses",
    title: "Expenses & Finance",
    description: "Expenses, approvals, income and profit & loss.",
    icon: Receipt,
    group: "Administration",
    permission: "expenses.manage",
    phase: 8,
    plannedFeatures: [
      "Expense approvals before posting",
      "Income and commission analysis",
      "Profit and loss statement",
    ],
  },
  {
    path: "/ledger",
    title: "Ledger",
    description: "Chart of accounts, trial balance and posted journal entries.",
    icon: BookOpen,
    group: "Oversight",
    permission: "reports.view",
    phase: 3,
    plannedFeatures: [],
  },
  {
    path: "/reports",
    title: "Reports",
    description: "Ledger-reconciled operational and financial reports.",
    icon: FileBarChart,
    group: "Oversight",
    permission: "reports.view",
    phase: 8,
    plannedFeatures: [],
  },
  {
    path: "/audit",
    title: "Audit Trail",
    description: "Immutable record of sensitive actions.",
    icon: ShieldCheck,
    group: "Oversight",
    permission: "audit.view",
    phase: 3,
    plannedFeatures: [
      "Who, what, when and which branch",
      "Approval details",
      "Previous and new values",
      "Read-only access for auditors",
    ],
  },
  {
    path: "/admin",
    title: "Super admin",
    description: "Companies, subscription requests, subscriptions and the activity log.",
    icon: Globe,
    group: "Administration",
    permission: "settings.manage",
    platformOnly: true,
    phase: 10,
    plannedFeatures: [],
  },
  {
    path: "/settings",
    title: "Settings",
    description: "Company profile, currencies and permissions.",
    icon: Settings,
    group: "Administration",
    permission: "settings.manage",
    phase: 2,
    plannedFeatures: ["Logo upload", "Configurable currency list"],
  },
];

export function getModule(path: AppModule["path"]): AppModule {
  const m = MODULES.find((x) => x.path === path);
  if (!m) throw new Error(`Unknown module ${path}`);
  return m;
}
