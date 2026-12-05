import XCTest
@testable import Snapreel

/// Usage analytics (PostHog) and crash reports (Sentry) stay off unless the Settings switch "Share anonymous
/// usage and crash data" is on and the build has keys; the switch stops both at once; events carry only fixed
/// words; crash-report text loses emails, tokens, link slugs and file paths.
final class TelemetryTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName = ""
    private let keys = TelemetryKeys(postHogKey: "phc_test", postHogHost: "https://us.i.posthog.com",
                                     sentryDSN: "https://public@o0.ingest.us.sentry.io/0")

    override func setUp() {
        super.setUp()
        suiteName = "TelemetryTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    private func make(keys: TelemetryKeys? = nil) -> (Telemetry, RecordingBackend) {
        let backend = RecordingBackend()
        return (Telemetry(keys: keys ?? self.keys, defaults: defaults, backend: backend), backend)
    }

    // MARK: - The switch

    func testSwitchOffMeansNothingStartsOrIsSent() {
        defaults.set(false, forKey: Telemetry.consentKey)
        let (telemetry, backend) = make()
        telemetry.start()
        telemetry.track(.appOpened)
        telemetry.track(.recordingStarted(.camera))
        XCTAssertFalse(telemetry.isConsentGiven)
        XCTAssertFalse(telemetry.isRunning)
        XCTAssertEqual(backend.starts, 0)
        XCTAssertTrue(backend.captured.isEmpty)
    }

    func testSwitchIsOnUntilTurnedOff() {
        let (telemetry, backend) = make()
        XCTAssertTrue(telemetry.isConsentGiven)
        telemetry.start()
        telemetry.track(.appOpened)
        XCTAssertTrue(telemetry.isRunning)
        XCTAssertEqual(backend.starts, 1)
        XCTAssertEqual(backend.captured.map(\.name), ["app_opened"])
    }

    func testTurningTheSwitchOffStopsBothAtOnceAndOnStartsThemAgain() {
        let (telemetry, backend) = make()
        telemetry.start()
        telemetry.setConsent(false)
        XCTAssertEqual(defaults.object(forKey: Telemetry.consentKey) as? Bool, false)
        XCTAssertFalse(telemetry.isRunning)
        XCTAssertEqual(backend.stops, 1)
        telemetry.track(.editorSaved)
        XCTAssertTrue(backend.captured.isEmpty)

        telemetry.setConsent(true)
        XCTAssertTrue(telemetry.isRunning)
        XCTAssertEqual(backend.starts, 2)
        telemetry.track(.editorSaved)
        XCTAssertEqual(backend.captured.map(\.name), ["editor_saved"])
    }

    func testTheSwitchIsReadBeforeAnythingStarts() {
        // Turned off in an earlier run: the next launch never starts the SDKs, not even briefly.
        let (first, _) = make()
        first.setConsent(false)
        let (telemetry, backend) = make()
        telemetry.start()
        XCTAssertEqual(backend.starts, 0)
        XCTAssertEqual(backend.stops, 0)
    }

    func testNoKeysMeansNothingStarts() {
        let (telemetry, backend) = make(keys: .empty)
        telemetry.start()
        telemetry.setConsent(true)
        telemetry.track(.appOpened)
        XCTAssertFalse(telemetry.isRunning)
        XCTAssertEqual(backend.starts, 0)
        XCTAssertTrue(backend.captured.isEmpty)
    }

    func testScreenshotFixturesAndTestsNeverStart() {
        let (telemetry, backend) = make()
        telemetry.start(allowed: false)
        telemetry.setConsent(true)
        telemetry.track(.appOpened)
        XCTAssertFalse(telemetry.isRunning)
        XCTAssertEqual(backend.starts, 0)
        // The app's own instance, in this test host: no keys and not allowed.
        XCTAssertFalse(Telemetry.shared.isRunning)
        XCTAssertTrue(Telemetry.isRunningTests)
    }

    func testCrashReportsOnlyBuildSendsNoEvents() {
        let (telemetry, backend) = make(keys: TelemetryKeys(sentryDSN: "https://public@o0.ingest.us.sentry.io/0"))
        telemetry.start()
        telemetry.track(.appOpened)
        XCTAssertTrue(telemetry.isRunning)
        XCTAssertTrue(backend.captured.isEmpty)
    }

    func testPeopleStayAnonymous() {
        let (telemetry, backend) = make()
        telemetry.start()
        telemetry.signedIn(userID: "6F9619FF-8B86-D011-B42D-00C04FC964FF")
        XCTAssertFalse(Telemetry.identifiesSignedInUsers)
        XCTAssertTrue(backend.identified.isEmpty)
        // Signing out or deleting the account starts a new random ID.
        telemetry.track(.signedOut)
        telemetry.track(.accountDeleted)
        XCTAssertEqual(backend.resets, 2)
    }

    // MARK: - Keys

    func testMissingOrUnfilledKeysCountAsNone() {
        XCTAssertFalse(TelemetryKeys(info: [:]).hasAny)
        XCTAssertFalse(TelemetryKeys(info: [TelemetryKeys.postHogKeyName: "", TelemetryKeys.sentryDSNName: "  "]).hasAny)
        XCTAssertFalse(TelemetryKeys(info: [TelemetryKeys.postHogKeyName: "$(POSTHOG_PROJECT_KEY)",
                                            TelemetryKeys.sentryDSNName: "$(SENTRY_DSN_IOS)"]).hasAny)
        XCTAssertFalse(TelemetryKeys(postHogKey: "not-a-key").hasPostHog)
        XCTAssertFalse(TelemetryKeys(sentryDSN: "http://insecure@example.com/1").hasSentry)
        let filled = TelemetryKeys(info: [TelemetryKeys.postHogKeyName: "phc_abc",
                                          TelemetryKeys.postHogHostName: "https://us.i.posthog.com",
                                          TelemetryKeys.sentryDSNName: "https://key@o1.ingest.de.sentry.io/2"])
        XCTAssertTrue(filled.hasPostHog)
        XCTAssertTrue(filled.hasSentry)
        XCTAssertEqual(filled.postHogHost, "https://us.i.posthog.com")
    }

    func testThisBuildHasNoKeys() {
        // Keys are written into the Info.plist only by the TestFlight job; the repo never holds them.
        XCTAssertFalse(TelemetryKeys.fromBundle.hasAny)
    }

    // MARK: - Events

    func testEventsCarryOnlyFixedWords() {
        XCTAssertEqual(TelemetryEvent.recordingFinished(.screen, seconds: 412).properties,
                       ["kind": "screen", "length": "5_15m"])
        XCTAssertEqual(TelemetryEvent.recordingStarted(.audio).properties, ["kind": "audio"])
        XCTAssertEqual(TelemetryEvent.paywallShown(.duration(731)).properties, ["reason": "duration"])
        XCTAssertEqual(TelemetryEvent.paywallShown(.feature(.password)).properties, ["reason": "feature_password"])
        XCTAssertEqual(TelemetryEvent.purchaseStarted(productID: CloudConfig.yearlyProductID).properties,
                       ["plan": "yearly"])
        XCTAssertEqual(TelemetryEvent.purchaseFailed(productID: CloudConfig.monthlyProductID, outcome: .alreadyYours)
                        .properties, ["plan": "monthly", "outcome": "already_yours"])
        XCTAssertEqual(TelemetryEvent.purchaseCompleted(productID: "something.else").properties, ["plan": "other"])
        XCTAssertEqual(TelemetryEvent.signedIn(.apple).properties, ["method": "apple"])
        XCTAssertEqual(TelemetryEvent.shareLinkCreated.properties, [:])
    }

    func testEventNames() {
        let names: [(TelemetryEvent, String)] = [
            (.appOpened, "app_opened"), (.recordingStarted(.camera), "recording_started"),
            (.recordingFinished(.camera, seconds: 1), "recording_finished"), (.editorSaved, "editor_saved"),
            (.shareLinkCreated, "share_link_created"), (.paywallShown(.links), "paywall_shown"),
            (.purchaseStarted(productID: "p"), "purchase_started"), (.purchaseCompleted(productID: "p"), "purchase_completed"),
            (.purchaseFailed(productID: "p", outcome: .cancelled), "purchase_failed"), (.signedIn(.email), "signed_in"),
            (.signedOut, "signed_out"), (.accountDeleted, "account_deleted"),
        ]
        for (event, name) in names { XCTAssertEqual(event.name, name) }
    }

    func testLengthBands() {
        XCTAssertEqual(TelemetryEvent.lengthBand(12), "under_1m")
        XCTAssertEqual(TelemetryEvent.lengthBand(60), "1_5m")
        XCTAssertEqual(TelemetryEvent.lengthBand(899), "5_15m")
        XCTAssertEqual(TelemetryEvent.lengthBand(1800), "15_60m")
        XCTAssertEqual(TelemetryEvent.lengthBand(7200), "over_60m")
    }

    // MARK: - Crash-report text

    func testScrubberRemovesWhatCouldIdentifySomeone() {
        XCTAssertEqual(TelemetryScrubber.scrub("Sign-in failed for maya.r+test@example.co.uk"),
                       "Sign-in failed for <email>")
        XCTAssertEqual(TelemetryScrubber.scrub("GET https://snapreel.video/v/k3J9xQ2a?t=12 failed"),
                       "GET https://snapreel.video/<path> failed")
        XCTAssertEqual(TelemetryScrubber.scrub("Authorization: Bearer abc.def-ghi"), "Authorization: Bearer <redacted>")
        XCTAssertEqual(TelemetryScrubber.scrub("token=eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.c2lnbmF0dXJl"),
                       "token=<redacted>")
        XCTAssertEqual(TelemetryScrubber.scrub("x-access eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.c2lnbmF0dXJl"),
                       "x-access <token>")
        XCTAssertEqual(TelemetryScrubber.scrub("Couldn't open /private/var/mobile/Containers/Data/Application/AB/Documents/Board meeting.mov"),
                       "Couldn't open <file>")
        XCTAssertEqual(TelemetryScrubber.scrub("The file “Board meeting.mov” couldn’t be opened."),
                       "The file “<name>” couldn’t be opened.")
        XCTAssertEqual(TelemetryScrubber.scrub("file:///var/mobile/Media/Quarterly plan.mov"), "<file>")
        XCTAssertEqual(TelemetryScrubber.scrub("hash 9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"),
                       "hash <hex>")
        XCTAssertEqual(TelemetryScrubber.scrub("The operation couldn’t be completed. (AVFoundationErrorDomain error -11800.)"),
                       "The operation couldn’t be completed. (AVFoundationErrorDomain error -11800.)")
    }

    func testScrubberWalksNestedData() {
        let data: [String: Any] = ["url": "https://abc.supabase.co/storage/v1/object/videos/u1/v1.mp4",
                                   "nested": ["who": "a@b.co", "count": 3], "list": ["x@y.io", 1]]
        let scrubbed = TelemetryScrubber.scrub(data)
        XCTAssertEqual(scrubbed?["url"] as? String, "https://abc.supabase.co/<path>")
        let nested = scrubbed?["nested"] as? [String: Any]
        XCTAssertEqual(nested?["who"] as? String, "<email>")
        XCTAssertEqual(nested?["count"] as? Int, 3)
        XCTAssertEqual((scrubbed?["list"] as? [Any])?.first as? String, "<email>")
    }
}

/// Stands in for PostHog and Sentry.
private final class RecordingBackend: TelemetryBackend {
    var starts = 0
    var stops = 0
    var resets = 0
    var captured: [(name: String, properties: [String: String])] = []
    var identified: [String] = []

    func start(_ keys: TelemetryKeys) { starts += 1 }
    func stop() { stops += 1 }
    func capture(_ name: String, properties: [String: String]) { captured.append((name, properties)) }
    func identify(_ userID: String) { identified.append(userID) }
    func reset() { resets += 1 }
}
