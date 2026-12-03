/**
 * Company subscriptions set by platform staff. No billing happens here: the plan
 * and status are records the platform owner chooses, and each change is audited.
 */

export const SUBSCRIPTION_PLANS = ["trial", "standard", "professional", "enterprise"] as const;
export type SubscriptionPlan = (typeof SUBSCRIPTION_PLANS)[number];

export const SUBSCRIPTION_STATUSES = [
  "trialing",
  "active",
  "past_due",
  "suspended",
  "cancelled",
] as const;
export type SubscriptionStatus = (typeof SUBSCRIPTION_STATUSES)[number];

export const PLAN_LABELS: Record<SubscriptionPlan, string> = {
  trial: "Trial",
  standard: "Standard",
  professional: "Professional",
  enterprise: "Enterprise",
};

export const STATUS_LABELS: Record<SubscriptionStatus, string> = {
  trialing: "Trialing",
  active: "Active",
  past_due: "Past due",
  suspended: "Suspended",
  cancelled: "Cancelled",
};

/** A suspended or cancelled company should not look healthy in the list. */
export function isSubscriptionAttention(status: SubscriptionStatus): boolean {
  return status === "past_due" || status === "suspended" || status === "cancelled";
}

export function isSubscriptionPlan(value: unknown): value is SubscriptionPlan {
  return typeof value === "string" && (SUBSCRIPTION_PLANS as readonly string[]).includes(value);
}

export function isSubscriptionStatus(value: unknown): value is SubscriptionStatus {
  return typeof value === "string" && (SUBSCRIPTION_STATUSES as readonly string[]).includes(value);
}

export const MAX_SUBSCRIPTION_NOTE_LENGTH = 500;

/** Returns a message for the first problem with a plan/status change, or null. */
export function validateSubscriptionChange(input: {
  plan: unknown;
  status: unknown;
  note: unknown;
}): string | null {
  if (!isSubscriptionPlan(input.plan)) return "Choose a plan from the list.";
  if (!isSubscriptionStatus(input.status)) return "Choose a status from the list.";
  if (typeof input.note === "string" && input.note.length > MAX_SUBSCRIPTION_NOTE_LENGTH) {
    return `Keep the note under ${MAX_SUBSCRIPTION_NOTE_LENGTH} characters.`;
  }
  return null;
}
