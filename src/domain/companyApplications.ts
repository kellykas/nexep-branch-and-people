/**
 * Company subscription applications: the vocabulary and validation shared by the
 * public "start your company" page and the platform review queue.
 *
 * Pure logic only — no React and no I/O. PostgreSQL enforces the same limits in
 * submit_company_application(); these checks exist to answer without a round
 * trip and to point at the field at fault.
 */

export const MAX_COMPANY_NAME_LENGTH = 80;
export const MAX_CONTACT_NAME_LENGTH = 80;
export const MAX_EMAIL_LENGTH = 160;
export const MAX_MESSAGE_LENGTH = 1500;

const EMAIL_PATTERN = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;
const PHONE_PATTERN = /^[0-9+ ()-]{7,20}$/;

/** Typical sizes, so the review queue shows a readable answer instead of a guess. */
export const TEAM_SIZES = ["1–5 people", "6–20 people", "21–50 people", "More than 50"] as const;

export type CompanyApplicationStatus = "pending" | "approved" | "rejected";

export interface NewCompanyApplicationInput {
  companyName: string;
  contactName: string;
  email: string;
  phone: string;
  staffCount: string;
  message: string;
}

export const EMPTY_COMPANY_APPLICATION: NewCompanyApplicationInput = {
  companyName: "",
  contactName: "",
  email: "",
  phone: "",
  staffCount: TEAM_SIZES[0],
  message: "",
};

/** Trims what the applicant typed; the database stores the trimmed form too. */
export function normalizeCompanyApplication(
  input: NewCompanyApplicationInput,
): NewCompanyApplicationInput {
  return {
    companyName: input.companyName.trim(),
    contactName: input.contactName.trim(),
    email: input.email.trim().toLowerCase(),
    phone: input.phone.trim(),
    staffCount: input.staffCount.trim(),
    message: input.message.trim(),
  };
}

/** Null when the application is valid, otherwise the first field to fix. */
export function validateCompanyApplication(input: NewCompanyApplicationInput): string | null {
  if (input.companyName.length < 2) return "Enter the name of your company.";
  if (input.companyName.length > MAX_COMPANY_NAME_LENGTH)
    return "Keep the company name under 80 characters.";
  if (input.contactName.length < 2)
    return "Enter the name of the person we should reply to.";
  if (input.contactName.length > MAX_CONTACT_NAME_LENGTH)
    return "Keep that name under 80 characters.";
  if (input.email.length > MAX_EMAIL_LENGTH || !EMAIL_PATTERN.test(input.email))
    return "Enter a work email address we can reach you on.";
  if (input.phone !== "" && !PHONE_PATTERN.test(input.phone))
    return "That phone number does not look right.";
  if (input.message.length > MAX_MESSAGE_LENGTH)
    return "Keep the message under 1500 characters.";
  return null;
}

/**
 * A short name the platform administrator can adjust before creating the company.
 * Accents are folded, because the slug is used in links and exports; when the
 * result is too short or empty, the caller keeps the field blank and asks.
 */
export function suggestCompanySlug(name: string): string {
  return name
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 40)
    .replace(/-+$/g, "");
}

export const APPLICATION_STATUS_LABELS: Record<CompanyApplicationStatus, string> = {
  pending: "Waiting for review",
  approved: "Approved",
  rejected: "Declined",
};
