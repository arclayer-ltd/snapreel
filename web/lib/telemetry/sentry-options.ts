// Sentry settings shared by the browser, the Node server and the edge runtime. Sentry starts only when a DSN is
// set (NEXT_PUBLIC_SENTRY_DSN, or SENTRY_DSN on the server); without one nothing is loaded or sent.
//
// No personal data (sendDefaultPii false, no user, no IP), no session replay, no request bodies, cookies or
// headers; addresses keep only a scrubbed path. A small share of requests is traced for performance.
import type { Breadcrumb, ErrorEvent, Event } from "@sentry/nextjs";
import { scrubText, scrubUrl, scrubValue } from "./scrub";

export const tracesSampleRate = 0.05;

export function sentryEnvironment(): string {
  return process.env.NEXT_PUBLIC_VERCEL_ENV ?? process.env.VERCEL_ENV ?? process.env.NODE_ENV ?? "production";
}

function scrubEvent<E extends Event>(event: E): E {
  delete event.user;
  delete event.server_name;
  if (event.request) {
    event.request = { url: event.request.url ? scrubUrl(event.request.url) : undefined, method: event.request.method };
  }
  if (event.message) event.message = scrubText(event.message);
  if (event.transaction) event.transaction = scrubText(event.transaction);
  for (const exception of event.exception?.values ?? []) {
    if (exception.value) exception.value = scrubText(exception.value);
  }
  if (event.breadcrumbs) event.breadcrumbs = event.breadcrumbs.map(scrubBreadcrumb);
  if (event.extra) event.extra = scrubValue(event.extra);
  if (event.tags) event.tags = scrubValue(event.tags);
  return event;
}

export function scrubBreadcrumb(crumb: Breadcrumb): Breadcrumb {
  // Clicks and typing name what was on the page: keep only that one happened.
  if (crumb.category?.startsWith("ui.")) return { ...crumb, message: undefined, data: undefined };
  const data = crumb.data ? { ...crumb.data } : undefined;
  if (data) {
    for (const key of ["url", "from", "to"]) {
      if (typeof data[key] === "string") data[key] = scrubUrl(data[key] as string);
    }
  }
  return { ...crumb, message: crumb.message ? scrubText(crumb.message) : undefined, data: data && scrubValue(data) };
}

export const privacyOptions = {
  sendDefaultPii: false,
  tracesSampleRate,
  environment: sentryEnvironment(),
  beforeSend: (event: ErrorEvent) => scrubEvent(event),
  beforeSendTransaction: <E extends Event>(event: E) => scrubEvent(event),
  beforeBreadcrumb: (crumb: Breadcrumb) => scrubBreadcrumb(crumb),
};
