import Foundation
import PostHog
import Sentry

/// PostHog (usage events) and Sentry (crashes, errors and a small sample of performance), set up so that nothing
/// a person recorded, wrote or shared can leave the iPhone through them. `Telemetry` decides when they run.
///
/// Off in both, on purpose: session replay, screenshots, view hierarchies, attachments, automatic screen and
/// tap capture, surveys, push-token capture, network and file tracing (their addresses and paths can name a
/// share link or a recording), personal data (`sendDefaultPii`), and PostHog's own crash reporter (Sentry
/// reports crashes). PostHog is asked not to look up a location from the internet address.
final class TelemetrySDKs: TelemetryBackend {
    /// Share of sessions whose performance is sampled.
    static let tracesSampleRate = 0.05

    private var postHogStarted = false
    private var sentryStarted = false

    func start(_ keys: TelemetryKeys) {
        if let dsn = keys.sentryDSN, keys.hasSentry { startSentry(dsn) }
        if let key = keys.postHogKey, keys.hasPostHog { startPostHog(key, host: keys.postHogHost) }
    }

    func stop() {
        if postHogStarted {
            PostHogSDK.shared.close()
            postHogStarted = false
        }
        if sentryStarted {
            SentrySDK.close()
            sentryStarted = false
        }
    }

    func capture(_ name: String, properties: [String: String]) {
        guard postHogStarted else { return }
        PostHogSDK.shared.capture(name, properties: properties)
    }

    func identify(_ userID: String) {
        guard postHogStarted else { return }
        PostHogSDK.shared.identify(userID)
    }

    func reset() {
        guard postHogStarted else { return }
        PostHogSDK.shared.reset()
    }

    // MARK: - PostHog

    private func startPostHog(_ key: String, host: String?) {
        let config = PostHogConfig(projectToken: key, host: host ?? PostHogConfig.defaultHost)
        // Only the events in TelemetryEvent.
        config.captureApplicationLifecycleEvents = false
        config.captureScreenViews = false
        config.captureElementInteractions = false
        config.captureSwiftUIElementInteractions = false
        config.captureAutocaptureElementText = false
        config.rageClickConfig.enabled = false
        config.capturePushNotificationSubscriptions = false
        config.capturePushNotificationOpened = false
        config.enableSwizzling = false
        config.sessionReplay = false
        config.surveys = false
        config.errorTrackingConfig.autoCapture = false
        config.errorTrackingConfig.exceptionSteps.enabled = false
        // No feature flags are used: don't ask for them.
        config.preloadFeatureFlags = false
        config.sendFeatureFlagEvent = false
        // Anonymous: no person profiles unless someone is identified (Telemetry.identifiesSignedInUsers).
        config.personProfiles = .identifiedOnly
        config.setDefaultPersonProperties = false
        config.disableGeoIp = true
        PostHogSDK.shared.setup(config)
        postHogStarted = true
    }

    // MARK: - Sentry

    private func startSentry(_ dsn: String) {
        SentrySDK.start { options in
            options.dsn = dsn
            options.environment = Self.environment
            options.sendDefaultPii = false
            options.attachScreenshot = false
            options.attachViewHierarchy = false
            options.sessionReplay.sessionSampleRate = 0
            options.sessionReplay.onErrorSampleRate = 0
            options.tracesSampleRate = NSNumber(value: Self.tracesSampleRate)
            // Addresses and file paths in these could name a share link or a recording.
            options.enableNetworkTracking = false
            options.enableNetworkBreadcrumbs = false
            options.enableCaptureFailedRequests = false
            options.enableFileIOTracing = false
            options.enableDataSwizzling = false
            options.enableFileManagerSwizzling = false
            options.enableCoreDataTracing = false
            options.enablePropagateTraceparent = false
            options.tracePropagationTargets = []
            options.beforeBreadcrumb = { crumb in Self.scrubbed(crumb) }
            options.beforeSend = { event in Self.scrubbed(event) }
        }
        sentryStarted = true
    }

    /// "debug" for Xcode builds, "testflight" or "production".
    private static var environment: String {
        #if DEBUG
        return "debug"
        #else
        return Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt" ? "testflight" : "production"
        #endif
    }

    private static func scrubbed(_ crumb: Breadcrumb) -> Breadcrumb? {
        crumb.message = TelemetryScrubber.scrub(crumb.message)
        // Taps can carry a control's title; keep only that a tap happened.
        let isTap = crumb.category.hasPrefix("touch") || crumb.category.hasPrefix("ui.") && crumb.category != "ui.lifecycle"
        let scrubbedData = TelemetryScrubber.scrub(crumb.data) ?? [:]
        for key in crumb.data?.keys.map({ $0 }) ?? [] {
            crumb.setData(value: isTap ? nil : scrubbedData[key], key: key)
        }
        return crumb
    }

    private static func scrubbed(_ event: Event) -> Event? {
        event.user = nil
        event.request = nil
        event.serverName = nil
        if let message = event.message {
            event.message = SentryMessage(formatted: TelemetryScrubber.scrub(message.formatted))
        }
        for exception in event.exceptions ?? [] {
            exception.value = TelemetryScrubber.scrub(exception.value)
        }
        for crumb in event.breadcrumbs ?? [] {
            _ = scrubbed(crumb)
        }
        event.extra = TelemetryScrubber.scrub(event.extra)
        return event
    }
}
