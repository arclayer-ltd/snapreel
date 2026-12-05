// Errors (Sentry) and page views (PostHog) in the browser. Each starts only when its key is set at build time
// (NEXT_PUBLIC_SENTRY_DSN, NEXT_PUBLIC_POSTHOG_KEY with NEXT_PUBLIC_POSTHOG_HOST); without them neither SDK is even
// downloaded and the site runs as before. Both load after the page, so they never hold it up.
//
// PostHog keeps nothing on the visitor's device (memory persistence: no cookies, no local storage), so no cookie
// banner is needed; it records page views only (no autocapture, session replay, surveys, heatmaps or feature
// flags), with addresses scrubbed of share-link slugs, ids and query strings. Sentry: lib/telemetry/sentry-options.ts.
import { scrubUrl } from "./lib/telemetry/scrub";

const sentryDSN = process.env.NEXT_PUBLIC_SENTRY_DSN;
const postHogKey = process.env.NEXT_PUBLIC_POSTHOG_KEY;
const postHogHost = process.env.NEXT_PUBLIC_POSTHOG_HOST;

type RouterTransition = (url: string, navigationType: "push" | "replace" | "traverse") => void;
let sentryTransition: RouterTransition | undefined;

if (sentryDSN) {
  void Promise.all([import("@sentry/nextjs"), import("./lib/telemetry/sentry-options")])
    .then(([Sentry, { privacyOptions }]) => {
      Sentry.init({ dsn: sentryDSN, ...privacyOptions });
      sentryTransition = Sentry.captureRouterTransitionStart;
    })
    .catch(() => {});
}

const urlProperties = ["$current_url", "$referrer", "$initial_referrer", "$initial_current_url"];
const pathProperties = ["$pathname", "$initial_pathname"];

if (postHogKey && postHogHost) {
  void import("posthog-js")
    .then(({ default: posthog }) => {
      posthog.init(postHogKey, {
        api_host: postHogHost,
        persistence: "memory",
        person_profiles: "identified_only",
        capture_pageview: "history_change",
        capture_pageleave: false,
        autocapture: false,
        capture_dead_clicks: false,
        capture_heatmaps: false,
        capture_exceptions: false,
        capture_performance: false,
        disable_session_recording: true,
        disable_surveys: true,
        advanced_disable_flags: true,
        disable_external_dependency_loading: true,
        save_referrer: false,
        mask_all_text: true,
        mask_all_element_attributes: true,
        before_send: (event) => {
          if (!event) return null;
          const properties = event.properties ?? {};
          for (const key of urlProperties) {
            if (typeof properties[key] === "string") properties[key] = scrubUrl(properties[key]);
          }
          for (const key of pathProperties) {
            if (typeof properties[key] === "string") properties[key] = scrubUrl(`https://x${properties[key]}`).slice(9);
          }
          delete properties.$search_engine;
          delete properties.$referring_domain_full;
          return event;
        },
      });
    })
    .catch(() => {});
}

export function onRouterTransitionStart(url: string, navigationType: "push" | "replace" | "traverse") {
  sentryTransition?.(url, navigationType);
}
