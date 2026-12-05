// Sentry in the edge runtime. Imported by instrumentation.ts only when a DSN is set.
import * as Sentry from "@sentry/nextjs";
import { privacyOptions } from "./lib/telemetry/sentry-options";

Sentry.init({
  dsn: process.env.SENTRY_DSN || process.env.NEXT_PUBLIC_SENTRY_DSN,
  ...privacyOptions,
});
