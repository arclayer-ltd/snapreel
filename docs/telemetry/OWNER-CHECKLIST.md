# PostHog and Sentry: owner checklist

Usage statistics (PostHog) and crash reports (Sentry) are built into the app and the site. Each SDK stays **off** when
its key is missing, and with no keys every build and the site behave as before. Nothing in the repo holds a key.

The keys are now set in GitHub and Vercel (sections 2 and 3), so both turn on with the first TestFlight build and the
first site deploy made from this code. Still to do by you: the App Store Connect answers (section 4) before submitting
that build. Never paste a key into a file, an issue, a commit or a chat.

## 1. The accounts (done 6 Dec 2026)

PostHog and Sentry are set up, both in the **US** region (PostHog `https://us.i.posthog.com`, Sentry
`ingest.us.sentry.io`, organisation `snapreel-cx`, projects `snapreel-ios` and `snapreel-web`). The privacy policy says
the data is stored in the United States. If either ever moves region, change the PostHog or Sentry line in
`docs/legal/privacy-policy.md` (and its copy `Snapreel/Features/Legal/legal-privacy.md`) before shipping.

Keep these settings as they are:

- PostHog: **Discard client IP data** (IP anonymisation) on; session replay, surveys, heatmaps and autocapture off (the
  code turns them off anyway); data retention 1 year or less (the policy says up to 1 year).
- Sentry, each project: Security & Privacy › **Prevent Storing of IP Addresses**, **Data Scrubber** and **Use Default
  Scrubbers** on; data retention 90 days or less (the policy says up to 90 days).
- The Sentry auth token is an organisation token (CI scopes) for `snapreel-cx`. It is the only secret.

## 2. GitHub (repo arclayer-ltd/snapreel › Settings › Secrets and variables › Actions)

| Name | Kind | Value | Used by |
| --- | --- | --- | --- |
| `POSTHOG_PROJECT_KEY` | Variable | PostHog project API key, `phc_…` | TestFlight job: written into the app's Info.plist |
| `POSTHOG_HOST` | Variable | `https://us.i.posthog.com` | Same; empty means the US host |
| `SENTRY_DSN_IOS` | Variable | DSN of the Sentry `snapreel-ios` project | Same |
| `SENTRY_ORG` | Variable | `snapreel-cx` | dSYM upload |
| `SENTRY_PROJECT_IOS` | Variable | `snapreel-ios` | dSYM upload |
| `SENTRY_AUTH_TOKEN` | **Secret** | Sentry organisation token | dSYM upload |

A DSN and a PostHog project key are public by design (they ship inside the app), so they are variables; a secret of
the same name works too. They are never written into the repo. The keys go only into TestFlight builds
(`gh workflow run ios.yml -f testflight=true`); simulator, test and screenshot builds never get them. The run's
summary says "Telemetry keys in this build: PostHog Sentry" (names only). Without the token, the dSYM step says it
was skipped and the build still uploads; a failed dSYM upload never fails the build.

## 3. Vercel (project snapreel-push, team arclayer › Settings › Environment Variables)

| Name | Environments | Value | Sensitive |
| --- | --- | --- | --- |
| `NEXT_PUBLIC_POSTHOG_KEY` | All | PostHog project API key | No (it's public) |
| `NEXT_PUBLIC_POSTHOG_HOST` | All | `https://us.i.posthog.com` | No |
| `NEXT_PUBLIC_SENTRY_DSN` | All | DSN of the Sentry `snapreel-web` project (browser and server) | No |
| `SENTRY_ORG` | All | `snapreel-cx` | No |
| `SENTRY_PROJECT_WEB` | All | `snapreel-web` | No |
| `SENTRY_AUTH_TOKEN` | Production, Preview | Sentry organisation token | **Yes** |

`NEXT_PUBLIC_*` values are built into the site, so they take effect at the next deploy of this branch's code. With
`NEXT_PUBLIC_SENTRY_DSN` set, the build is wrapped by Sentry; with the token, org and project set too, source maps are
uploaded and then deleted from the deployment, so they are never served. Local builds (no token) skip the upload. A
server-only `SENTRY_DSN` also works (server errors only). The site sets no Content Security Policy today; if one is
added, allow `https://*.ingest.us.sentry.io`, `https://us.i.posthog.com` and `https://us-assets.i.posthog.com`.

## 4. App Store Connect › Snapreel › App Privacy (before submitting a build that has keys)

Keep everything that's there now. Add these five data types, each with:
**Linked to the user's identity: No**, **Used for tracking: No**.

| Data type (App Store Connect name) | Purposes to tick |
| --- | --- |
| Usage Data › **Product Interaction** | Analytics |
| Identifiers › **Device ID** | Analytics |
| Diagnostics › **Crash Data** | App Functionality, Analytics |
| Diagnostics › **Performance Data** | App Functionality, Analytics |
| Diagnostics › **Other Diagnostic Data** | App Functionality, Analytics |

"Device ID" covers the random ID PostHog makes on the iPhone (not the advertising identifier, which Snapreel never
reads). Signed-in people are not identified: `Telemetry.identifiesSignedInUsers` is `false`. If that is ever turned
on (it would send only the Supabase user id, never an email), all five become **Linked to the user's identity:
Yes** and the privacy policy must change too.

`Snapreel/Resources/PrivacyInfo.xcprivacy` already lists the same five types. The SDKs bring their own privacy
manifests for the system APIs they use.

## 5. Ship the texts

The privacy policy (`docs/legal/privacy-policy.md`, "Last updated: 6 December 2026") now has a "Usage statistics and
crash reports" section and lists PostHog and Sentry as processors, with US storage, transfers and retention. The
site shows it after the next deploy (`content-snapshot.ts` is regenerated); the app shows it from the next build.

## What is sent, for reference

App events, all in `Snapreel/Services/Telemetry/TelemetryEvent.swift`, each with only these properties:

| Event | Properties |
| --- | --- |
| `app_opened` | none |
| `recording_started` | `kind`: camera, screen or audio |
| `recording_finished` | `kind`; `length`: under_1m, 1_5m, 5_15m, 15_60m or over_60m |
| `editor_saved` | none |
| `share_link_created` | none |
| `paywall_shown` | `reason`: settings, duration, links or feature_… |
| `purchase_started`, `purchase_completed` | `plan`: monthly, yearly or other |
| `purchase_failed` | `plan`; `outcome`: cancelled, pending, already_yours or failed |
| `signed_in` | `method`: apple or email |
| `signed_out`, `account_deleted` | none |

Never sent: recordings, titles, notes, transcripts, folder or tag names, share links or their slugs, names, emails.
No session replay, screenshots, view hierarchy or automatic tap capture in either SDK. Crash reports are scrubbed of
emails, tokens, web-address paths, file paths and quoted file names before they leave the iPhone
(`TelemetryScrubber.swift`; the site uses `web/lib/telemetry/scrub.ts`). Sentry samples 5% of sessions for
performance.

The site's PostHog keeps nothing on the visitor's device (memory persistence: no cookie, no local storage), so it
needs no cookie banner; it records page views only, with share-link slugs, ids and query strings taken out of the
addresses.

The switch: **Settings › Privacy › Share anonymous usage and crash data**, on by default. It is read before either
SDK starts at launch, and turning it off stops both at once. The broadcast and Live Activity extensions send nothing.
