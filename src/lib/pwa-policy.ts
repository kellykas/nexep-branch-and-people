/** Published apps only: development and embedded previews must never own a worker. */
export function canRegisterAppWorker(input: {
  production: boolean;
  embedded: boolean;
  hostname: string;
  search: string;
  delegatedPreviewHostname?: string;
}): boolean {
  const host = input.hostname.toLowerCase();
  const lovableDomain = /\.(?:lovable\.app|gpt-eng\.com|gptengineer\.run)$/.test(host);
  const label = host.split(".")[0] ?? "";
  const preview = lovableDomain && (
    /^(?:id-preview|preview)(?:-[a-z0-9]+)?--.+$/.test(label) ||
    /^project--.+-dev$/.test(label)
  );
  const reserved = ["lovableproject.com", "lovableproject-dev.com", "beta.lovable.dev"]
    .some((domain) => host === domain || host.endsWith(`.${domain}`));
  return input.production && !input.embedded && !preview && !reserved &&
    host !== input.delegatedPreviewHostname?.toLowerCase() &&
    !new URLSearchParams(input.search).has("sw", "off");
}

/** Only session-free app shells, never public token pages, APIs or auth callbacks. */
export function isCacheableAppPath(pathname: string): boolean {
  return /^\/(?:ledger|forex|mobile-money|cash|customers|employees|expenses|reports|audit|settings|requests|staff-portal)?\/?$/.test(pathname);
}