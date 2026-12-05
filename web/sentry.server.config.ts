// Sentry in the Node.js server runtime. Imported by instrumentation.ts only when a DSN is set.
import * as Sentry from "@sentry/nextjs";
import { privacyOptions } from "./lib/telemetry/sentry-options";

Sentry.init({
  dsn: process.env.SENTRY_DSN || process.env.NEXT_PUBLIC_SENTRY_DSN,
  ...privacyOptions,
  // Never attach local variable values to stack frames: they can hold emails, tokens and titles.
  includeLocalVariables: false,
});
