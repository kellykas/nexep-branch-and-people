import { canRegisterAppWorker, isCacheableAppPath } from "./pwa-policy";

async function unregisterAppWorkers() {
  const registrations = await navigator.serviceWorker.getRegistrations();
  await Promise.all(registrations.filter((registration) => {
    const worker = registration.active ?? registration.waiting ?? registration.installing;
    return worker && new URL(worker.scriptURL).pathname === "/sw.js";
  }).map((registration) => registration.unregister()));
}

/** This is the sole app-shell worker registrar. Messaging workers are untouched. */
export async function initializeOfflineApp() {
  if (!("serviceWorker" in navigator)) return;
  if (!canRegisterAppWorker({
    production: import.meta.env.PROD,
    embedded: window.self !== window.top,
    hostname: window.location.hostname.toLowerCase(),
    search: window.location.search,
  })) {
    await unregisterAppWorkers();
    return;
  }
  const registration = await navigator.serviceWorker.register("/sw.js");
  await navigator.serviceWorker.ready;
  // TanStack has no index.html fallback: prime the safe current navigation only.
  if (isCacheableAppPath(window.location.pathname)) {
    try {
      const cache = await caches.open(`workbox-runtime-${registration.scope}`);
      if (!(await cache.match(window.location.pathname))) {
        await cache.add(window.location.pathname);
      }
    } catch {
      // Installation remains usable if the current page cannot be cached.
    }
  }
}