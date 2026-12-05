import Foundation

/// The keys Snapreel's usage analytics (PostHog) and crash reports (Sentry) need, read from the app's
/// Info.plist. The repo never holds them: the TestFlight job in `.github/workflows/ios.yml` writes them into
/// `Snapreel-Info.plist` from GitHub secrets just before it archives. Without them both stay off and nothing
/// is sent (every simulator, test and screenshot build).
struct TelemetryKeys: Equatable {
    var postHogKey: String?
    var postHogHost: String?
    var sentryDSN: String?

    static let postHogKeyName = "SnapreelPostHogKey"
    static let postHogHostName = "SnapreelPostHogHost"
    static let sentryDSNName = "SnapreelSentryDSN"

    /// No keys: both SDKs stay off. (Not `.none`, which an optional parameter would read as nil.)
    static let empty = TelemetryKeys()

    init(postHogKey: String? = nil, postHogHost: String? = nil, sentryDSN: String? = nil) {
        self.postHogKey = Self.clean(postHogKey)
        self.postHogHost = Self.clean(postHogHost)
        self.sentryDSN = Self.clean(sentryDSN)
    }

    init(info: [String: Any]) {
        self.init(postHogKey: info[Self.postHogKeyName] as? String,
                  postHogHost: info[Self.postHogHostName] as? String,
                  sentryDSN: info[Self.sentryDSNName] as? String)
    }

    static var fromBundle: TelemetryKeys { TelemetryKeys(info: Bundle.main.infoDictionary ?? [:]) }

    /// A PostHog project key looks like `phc_…`.
    var hasPostHog: Bool { postHogKey?.hasPrefix("phc_") ?? false }
    /// A Sentry DSN is an https address.
    var hasSentry: Bool { sentryDSN?.hasPrefix("https://") ?? false }
    var hasAny: Bool { hasPostHog || hasSentry }

    /// Empty, or a build setting that was never filled in (`$(NAME)`), counts as no key.
    private static func clean(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
              !value.hasPrefix("$(") else { return nil }
        return value
    }
}

/// What actually talks to PostHog and Sentry (`TelemetrySDKs`). Tests put a recorder in its place.
protocol TelemetryBackend: AnyObject {
    func start(_ keys: TelemetryKeys)
    func stop()
    func capture(_ name: String, properties: [String: String])
    func identify(_ userID: String)
    func reset()
}

/// Anonymous usage analytics and crash reports, behind the Settings switch "Share anonymous usage and crash
/// data" (on unless the person turns it off).
///
/// - Nothing starts unless the switch is on **and** the build has keys (`TelemetryKeys`). The switch is read
///   from UserDefaults before either SDK starts, at launch.
/// - Turning the switch off stops both SDKs at once; turning it on starts them again.
/// - Events are only the cases of `TelemetryEvent`. Crash reports are scrubbed (`TelemetryScrubber`).
/// - People are anonymous: a random ID PostHog makes on this iPhone. `identifiesSignedInUsers` stays false, so
///   the App Privacy answers can say "not linked to you". If it's ever turned on, only the Supabase user id is
///   sent, never an email, and the App Privacy answers must change (see the owner checklist).
final class Telemetry: @unchecked Sendable {
    static let shared = Telemetry(keys: .fromBundle, defaults: AppGroup.defaults, backend: TelemetrySDKs())

    /// The Settings switch's UserDefaults key, in the App Group's defaults like the other preferences.
    static let consentKey = "privacy.shareUsageData"
    static let identifiesSignedInUsers = false

    private let keys: TelemetryKeys
    private let defaults: UserDefaults
    private let backend: TelemetryBackend
    private let lock = NSLock()
    private var running = false
    /// False for screenshot fixtures and unit tests: `start(allowed:)` says.
    private var allowed = false

    init(keys: TelemetryKeys, defaults: UserDefaults, backend: TelemetryBackend) {
        self.keys = keys
        self.defaults = defaults
        self.backend = backend
    }

    /// The person's answer; on until they turn it off.
    var isConsentGiven: Bool {
        defaults.object(forKey: Self.consentKey) as? Bool ?? true
    }

    var isRunning: Bool { lock.withLock { running } }

    /// At launch, before anything is tracked. `allowed` is false for debug screens and unit tests.
    func start(allowed: Bool = true) {
        lock.withLock {
            self.allowed = allowed
            startIfPossible()
        }
    }

    /// The Settings switch.
    func setConsent(_ on: Bool) {
        lock.withLock {
            defaults.set(on, forKey: Self.consentKey)
            if on {
                startIfPossible()
            } else if running {
                running = false
                backend.stop()
            }
        }
    }

    func track(_ event: TelemetryEvent) {
        lock.withLock {
            guard running, keys.hasPostHog else { return }
            backend.capture(event.name, properties: event.properties)
        }
        if case .signedOut = event { forgetUser() }
        if case .accountDeleted = event { forgetUser() }
    }

    /// After signing in. Does nothing while `identifiesSignedInUsers` is false.
    func signedIn(userID: String) {
        guard Self.identifiesSignedInUsers else { return }
        lock.withLock {
            guard running, keys.hasPostHog else { return }
            backend.identify(userID.lowercased())
        }
    }

    /// A new random ID, so what happens next isn't joined to the account that just left.
    private func forgetUser() {
        lock.withLock {
            guard running, keys.hasPostHog else { return }
            backend.reset()
        }
    }

    /// Call with `lock` held.
    private func startIfPossible() {
        guard allowed, !running, isConsentGiven, keys.hasAny else { return }
        running = true
        backend.start(keys)
    }
}

extension Telemetry {
    static func track(_ event: TelemetryEvent) { shared.track(event) }

    /// True when the app runs as the host of the unit tests.
    static var isRunningTests: Bool { NSClassFromString("XCTestCase") != nil }
}
