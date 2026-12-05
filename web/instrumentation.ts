// Sentry on the server (Node and edge), only when a DSN is set: SENTRY_DSN, or NEXT_PUBLIC_SENTRY_DSN. Without one
// nothing is imported or sent and the site runs as before. Settings: lib/telemetry/sentry-options.ts.
import type { Instrumentation } from "next";

const dsn = process.env.SENTRY_DSN || process.env.NEXT_PUBLIC_SENTRY_DSN;

export async function register() {
  if (!dsn) return;
  if (process.env.NEXT_RUNTIME === "nodejs") await import("./sentry.server.config");
  if (process.env.NEXT_RUNTIME === "edge") await import("./sentry.edge.config");
}

export const onRequestError: Instrumentation.onRequestError = async (...args) => {
  if (!dsn) return;
  const Sentry = await import("@sentry/nextjs");
  Sentry.captureRequestError(...args);
};
