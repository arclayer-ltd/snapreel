import type { NextConfig } from "next";
import { withSentryConfig } from "@sentry/nextjs/config";

const nextConfig: NextConfig = {
  /* config options here */
  cacheComponents: true,
  partialPrefetching: true,
  // app/global-not-found.tsx serves addresses that match no route. A root app/not-found.tsx would do the same
  // but is sent with every page (about 16 KB each), so the global one is used instead.
  experimental: {
    globalNotFound: true,
    inlineCss: true,
  },
  turbopack: {
    rules: {
      "*.css": {
        loaders: ["@tailwindcss/turbopack"],
        as: "*.css",
      },
    },
  },
};

// Sentry wraps the build only when it is switched on (a DSN is set); then it uploads source maps when
// SENTRY_AUTH_TOKEN, SENTRY_ORG and SENTRY_PROJECT_WEB are set too, and deletes them from the deployment afterwards so
// they are never served. Without a DSN the build is exactly as before. Names: docs/telemetry/OWNER-CHECKLIST.md.
const sentryOn = Boolean(process.env.NEXT_PUBLIC_SENTRY_DSN || process.env.SENTRY_DSN);
const uploadsSourceMaps = Boolean(
  process.env.SENTRY_AUTH_TOKEN && process.env.SENTRY_ORG && process.env.SENTRY_PROJECT_WEB,
);

export default sentryOn
  ? withSentryConfig(nextConfig, {
      org: process.env.SENTRY_ORG,
      project: process.env.SENTRY_PROJECT_WEB,
      authToken: process.env.SENTRY_AUTH_TOKEN,
      silent: !process.env.CI,
      telemetry: false,
      sourcemaps: { disable: !uploadsSourceMaps, deleteSourcemapsAfterUpload: true },
      widenClientFileUpload: true,
    })
  : nextConfig;
