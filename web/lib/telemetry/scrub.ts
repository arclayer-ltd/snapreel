// Takes what could identify a person or a recording out of what the site sends to PostHog (page views) and
// Sentry (errors): emails, sign-in tokens and secrets, query strings, and the slugs and ids in addresses such as
// /v/{slug} (a share link) or /api/videos/{id}. The same rules as the app's TelemetryScrubber.swift.

/** /v/k3J9xQ2a → /v/[slug]; /app/v/6f96… → /app/v/[id]; /api/devices/{token} → /api/devices/[token]. */
export function scrubPath(path: string): string {
  return path
    .replace(/\/(api\/public\/)?v\/[^/?#]+/g, (_m, api: string | undefined) => `/${api ?? ""}v/[slug]`)
    .replace(/\/app\/v\/\[slug\]/g, "/app/v/[id]")
    .replace(/\/(videos|comments)\/[^/?#]+/g, "/$1/[id]")
    .replace(/\/devices\/[^/?#]+/g, "/devices/[token]")
    .replace(/\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}(?=[/?#]|$)/gi, "/[id]");
}

/** An address with its path scrubbed and its query string and fragment dropped. Not an address: scrubbed text. */
export function scrubUrl(value: string): string {
  try {
    const url = new URL(value);
    return `${url.origin}${scrubPath(url.pathname)}`;
  } catch {
    return scrubText(value);
  }
}

const rules: [RegExp, string][] = [
  [/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/g, "<email>"],
  [/eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)?/g, "<token>"],
  [/(bearer|token|apikey|api_key|password|secret)(["'=: ]+)[^\s"'&,;]+/gi, "$1$2<redacted>"],
  [/\b(https?|wss?):\/\/[^\s"'<>]+/gi, ""], // replaced by scrubUrl below
  [/\b[A-Fa-f0-9]{32,}\b/g, "<hex>"],
  [/\b[A-Za-z0-9+/_-]{40,}={0,2}/g, "<secret>"],
];

/** Free text (an error message, a breadcrumb). Addresses keep only their origin and a scrubbed path. */
export function scrubText(text: string): string {
  let result = text;
  for (const [pattern, replacement] of rules) {
    result =
      replacement === ""
        ? result.replace(pattern, (match) => {
            try {
              const url = new URL(match);
              return `${url.origin}${scrubPath(url.pathname)}`;
            } catch {
              return "<url>";
            }
          })
        : result.replace(pattern, replacement);
  }
  return result;
}

/** Every string in a value, through arrays and plain objects. */
export function scrubValue<T>(value: T, depth = 0): T {
  if (typeof value === "string") return scrubText(value) as T;
  if (depth > 6 || value === null || typeof value !== "object") return value;
  if (Array.isArray(value)) return value.map((item) => scrubValue(item, depth + 1)) as T;
  const out: Record<string, unknown> = {};
  for (const [key, item] of Object.entries(value as Record<string, unknown>)) {
    out[key] = scrubValue(item, depth + 1);
  }
  return out as T;
}
