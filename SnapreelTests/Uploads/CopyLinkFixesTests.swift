import XCTest
@testable import Snapreel

/// Copy link on build 203 (owner, 5 Dec 2026, iPhone X on a Bangladeshi carrier): the first try always failed with
/// "didn't answer properly", two bars each went to 100%, and the Ready card vanished. These cover the rules behind
/// the fixes: what a failed request is called, when it goes again by itself, and the one percentage.
final class CopyLinkFixesTests: XCTestCase {
    // MARK: - What a request that got no answer is called

    func testNoNetworkIsOffline() {
        XCTAssertEqual(CloudError.from(network: URLError(.notConnectedToInternet)), .offline)
        XCTAssertEqual(CloudError.from(network: URLError(.dataNotAllowed)), .offline)
        XCTAssertEqual(CloudError.from(network: URLError(.internationalRoamingOff)), .offline)
    }

    func testAFailedRequestOnAWorkingConnectionKeepsItsCode() {
        XCTAssertEqual(CloudError.from(network: URLError(.secureConnectionFailed)), .unreachable(code: -1200))
        XCTAssertEqual(CloudError.from(network: URLError(.networkConnectionLost)), .unreachable(code: -1005))
        XCTAssertEqual(CloudError.from(network: URLError(.timedOut)), .unreachable(code: -1001))
        XCTAssertEqual(CloudError.from(network: URLError(.cannotParseResponse)), .unreachable(code: -1017))
        XCTAssertEqual(CloudError.from(network: NSError(domain: NSPOSIXErrorDomain, code: 54)), .unreachable(code: 54))
        // A CloudError passes through.
        XCTAssertEqual(CloudError.from(network: CloudError.notFound), .notFound)
    }

    func testTheMessageSaysWhatHappenedAndTheCode() {
        let message = CloudError.unreachable(code: -1200).message
        XCTAssertTrue(message.hasPrefix("Snapreel couldn't get through to snapreel.video."), message)
        XCTAssertTrue(message.hasSuffix("(network error -1200)"), message)
        XCTAssertFalse(message.contains("offline"))
        XCTAssertFalse(CloudError.unreachable(code: 0).message.contains("network error"))
        XCTAssertTrue(CloudError.unreachable(code: -1005).isNoAnswer)
        XCTAssertTrue(CloudError.offline.isNoAnswer)
        XCTAssertFalse(CloudError.server(status: 0, message: nil).isNoAnswer)
        XCTAssertFalse(CloudError.notFound.isNoAnswer)
    }

    // MARK: - When a request goes again by itself

    func testOnlyRequestsThatAreHarmlessTwiceGoAgain() {
        for method in ["GET", "HEAD", "PUT", "PATCH", "DELETE", "get"] {
            XCTAssertTrue(TransportRetry.isRepeatable(method: method, path: "videos/abc"), method)
        }
        XCTAssertTrue(TransportRetry.isRepeatable(method: "POST", path: "videos"))
        XCTAssertTrue(TransportRetry.isRepeatable(method: "POST", path: "videos/abc/progress"))
        XCTAssertTrue(TransportRetry.isRepeatable(method: "POST", path: "devices"))
        XCTAssertTrue(TransportRetry.isRepeatable(method: "POST", path: "purchases/verify"))
        XCTAssertTrue(TransportRetry.isRepeatable(method: "POST", path: "auth/handoff"))
        XCTAssertFalse(TransportRetry.isRepeatable(method: "POST", path: "account/delete"))
        XCTAssertFalse(TransportRetry.isRepeatable(method: "POST", path: "blocks"))
        XCTAssertFalse(TransportRetry.isRepeatable(method: "POST", path: "comments/abc/approve"))
        XCTAssertFalse(TransportRetry.isRepeatable(method: "POST", path: "videos/abc/finish"))
    }

    func testOnlyFailuresABadConnectionCausesGoAgain() {
        XCTAssertTrue(TransportRetry.isWorthRetrying(URLError(.secureConnectionFailed)))
        XCTAssertTrue(TransportRetry.isWorthRetrying(URLError(.networkConnectionLost)))
        XCTAssertTrue(TransportRetry.isWorthRetrying(URLError(.timedOut)))
        XCTAssertTrue(TransportRetry.isWorthRetrying(URLError(.cannotConnectToHost)))
        XCTAssertTrue(TransportRetry.isWorthRetrying(NSError(domain: NSPOSIXErrorDomain, code: 54)))
        XCTAssertFalse(TransportRetry.isWorthRetrying(URLError(.notConnectedToInternet)))
        XCTAssertFalse(TransportRetry.isWorthRetrying(URLError(.cancelled)))
        XCTAssertFalse(TransportRetry.isWorthRetrying(URLError(.badURL)))
        XCTAssertFalse(TransportRetry.isWorthRetrying(CancellationError()))
        XCTAssertFalse(TransportRetry.isWorthRetrying(CloudError.notFound))
    }

    func testTwoMoreTriesWithShortPausesThenTheError() {
        let error = URLError(.secureConnectionFailed)
        func pause(_ failures: Int, _ elapsed: TimeInterval = 1, method: String = "POST", path: String = "videos") -> TimeInterval? {
            TransportRetry.pause(afterFailures: failures, elapsed: elapsed, error: error, method: method, path: path)
        }
        XCTAssertEqual(pause(1), 0.6)
        XCTAssertEqual(pause(2), 1.8)
        XCTAssertNil(pause(3))
        XCTAssertNil(pause(0))
        // Someone has watched a spinner long enough.
        XCTAssertNil(pause(1, TransportRetry.budget))
        XCTAssertNil(pause(1, method: "POST", path: "account/delete"))
        XCTAssertNil(TransportRetry.pause(afterFailures: 1, elapsed: 1, error: URLError(.notConnectedToInternet),
                                          method: "GET", path: "me"))
    }

    func testTheLogSaysTheCodeAndWhatIsUnderneath() {
        let underlying = NSError(domain: "kCFErrorDomainCFNetwork", code: -9816)
        let error = NSError(domain: NSURLErrorDomain, code: -1200, userInfo: [NSUnderlyingErrorKey: underlying])
        XCTAssertEqual(TransportRetry.code(of: error), -1200)
        XCTAssertEqual(TransportRetry.describe(error), "NSURLErrorDomain -1200 (kCFErrorDomainCFNetwork -9816)")
    }

    // MARK: - One percentage from Copy link to Ready

    func testTheEstimateOnlyGrowsOnceShown() {
        // Not shown yet (under 10% made): it follows the encoder.
        XCTAssertEqual(UploadJob.nextEstimate(previous: 50_000_000, previousFraction: 0.05, new: 30_000_000, fraction: 0.08), 30_000_000)
        // Shown: it doesn't shrink, so the percentage doesn't go back.
        XCTAssertEqual(UploadJob.nextEstimate(previous: 50_000_000, previousFraction: 0.2, new: 40_000_000, fraction: 0.3), 50_000_000)
        XCTAssertEqual(UploadJob.nextEstimate(previous: 50_000_000, previousFraction: 0.2, new: 60_000_000, fraction: 0.3), 60_000_000)
        // The copy started over: so does the estimate.
        XCTAssertEqual(UploadJob.nextEstimate(previous: 50_000_000, previousFraction: 0.5, new: 20_000_000, fraction: 0.1), 20_000_000)
        XCTAssertEqual(UploadJob.nextEstimate(previous: nil, previousFraction: nil, new: 20_000_000, fraction: 0.4), 20_000_000)
    }

    func testTheTitleTheBarAndTheBytesAgree() {
        let progress = UploadProgress(prepared: 0.4, sentBytes: 12_000_000, totalBytes: 48_000_000, isEstimate: true)
        XCTAssertEqual(UploadText.fraction(progress), 0.25)
        XCTAssertEqual(UploadText.title(progress), "Uploading 25%")
        XCTAssertEqual(UploadText.detail(progress), "12 MB of about 48 MB sent")
    }

    func testNothingSays100PercentBeforeReady() {
        let progress = UploadProgress(prepared: nil, sentBytes: 48_000_000, totalBytes: 48_000_000)
        XCTAssertEqual(UploadText.fraction(progress), 0.99)
        XCTAssertEqual(UploadText.title(progress), "Uploading 99%")
        // Rounded down: 99.6% is not yet 100%.
        XCTAssertEqual(UploadText.percent(0.996), "99%")
        XCTAssertEqual(UploadText.percent(1), "100%")
        XCTAssertEqual(UploadText.percentNumber(-0.2), 0)
    }

    func testNoSizeYetIsAPlainUploading() {
        let progress = UploadProgress(prepared: 0.05, sentBytes: 224_000, totalBytes: 0, isEstimate: true)
        XCTAssertNil(UploadText.fraction(progress))
        XCTAssertEqual(UploadText.title(progress), "Uploading")
        XCTAssertEqual(UploadText.title(nil), "Uploading")
        XCTAssertNil(UploadText.detail(nil))
    }

    func testPausedSaysWhereAndNoTimeLeft() {
        var progress = UploadProgress(prepared: 0.5, sentBytes: 10_000_000, totalBytes: 40_000_000, isEstimate: true)
        progress.preparingSecondsLeft = 120
        XCTAssertEqual(UploadText.detail(progress), "10 MB of about 40 MB sent · About 2 min left")
        progress.isPaused = true
        XCTAssertEqual(UploadText.title(progress), "Paused at 25%")
        XCTAssertEqual(UploadText.detail(progress), "10 MB of about 40 MB sent")
    }

    func testTimeLeftIsTheLongerOfMakingAndSending() {
        var progress = UploadProgress(prepared: 0.5, sentBytes: 10_000_000, totalBytes: 40_000_000, rate: 100_000)
        // Sending the rest: 300 s; making the rest: 60 s.
        progress.preparingSecondsLeft = 60
        XCTAssertEqual(progress.overallSecondsLeft, 300)
        progress.preparingSecondsLeft = 900
        XCTAssertEqual(progress.overallSecondsLeft, 900)
        progress.rate = nil
        progress.preparingSecondsLeft = nil
        XCTAssertNil(progress.overallSecondsLeft)
    }

    func testTheLinkSpinnerSaysItIsStillTrying() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(UploadText.creating(since: start, now: start.addingTimeInterval(2)), "Asking snapreel.video for a link…")
        XCTAssertEqual(UploadText.creating(since: nil, now: start), "Asking snapreel.video for a link…")
        XCTAssertTrue(UploadText.creating(since: start, now: start.addingTimeInterval(6)).hasPrefix("Still trying"))
    }
}

/// `APIClient` sending a request again on a fresh connection, with snapreel.video answered by the test.
@MainActor
final class TransportRetryFlowTests: XCTestCase {
    private let auth = AuthService.shared
    private var calls: [String] = []
    private var failures: [TransportFailure] = []
    private var pauses: [TimeInterval] = []

    override func setUp() async throws {
        try XCTSkipUnless(CloudConfig.isConfigured)
        calls = []
        failures = []
        pauses = []
        auth.debugStore(AuthSession(accessToken: "access-1", refreshToken: "refresh-1",
                                    expiresAt: Date().addingTimeInterval(3_600),
                                    userID: "8d3f6a52-1c4e-4b7a-9f20-5e6d7c8b9a01", email: "tester@example.com"))
        APIClient.shared.pause = { [unowned self] seconds in self.pauses.append(seconds) }
        APIClient.shared.onTransportFailure = { [unowned self] failure in self.failures.append(failure) }
    }

    override func tearDown() async throws {
        APIClient.shared.debugTransport = nil
        APIClient.shared.onTransportFailure = nil
        APIClient.shared.pause = { seconds in try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
        auth.debugTransport = nil
        auth.clearLocal(keepsUploads: true)
    }

    /// The first `failing` requests fail with `error`; the rest are answered 200 `{}`.
    private func answer(failing: Int, with error: Error) {
        APIClient.shared.debugTransport = { [unowned self] request in
            self.calls.append("\(request.httpMethod ?? "") \(request.url?.lastPathComponent ?? "")")
            if self.calls.count <= failing { throw error }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (Data("{}".utf8), response)
        }
    }

    func testAFirstTryLostOnTheWayGoesAgainOnAFreshConnection() async throws {
        answer(failing: 1, with: URLError(.secureConnectionFailed))
        let sessions = APIClient.shared.sessionsMade
        try await APIClient.shared.deleteVideo("abc")
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(pauses, [0.6])
        XCTAssertGreaterThan(APIClient.shared.sessionsMade, sessions)
        XCTAssertEqual(failures.map(\.code), [-1200, 0])
        XCTAssertEqual(failures.map(\.recovered), [false, true])
    }

    func testThreeFailuresShowTheErrorWithItsCode() async {
        answer(failing: 10, with: URLError(.networkConnectionLost))
        do {
            try await APIClient.shared.deleteVideo("abc")
            XCTFail("it should have failed")
        } catch {
            XCTAssertEqual(error as? CloudError, .unreachable(code: -1005))
        }
        XCTAssertEqual(calls.count, 3)
        XCTAssertEqual(pauses, [0.6, 1.8])
    }

    func testDeletingTheAccountIsNotSentTwice() async {
        answer(failing: 1, with: URLError(.networkConnectionLost))
        do {
            try await APIClient.shared.deleteAccount()
            XCTFail("it should have failed")
        } catch {
            XCTAssertEqual(error as? CloudError, .unreachable(code: -1005))
        }
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(pauses, [])
    }

    func testOfflineIsSaidAtOnce() async {
        answer(failing: 10, with: URLError(.notConnectedToInternet))
        do {
            try await APIClient.shared.deleteVideo("abc")
            XCTFail("it should have failed")
        } catch {
            XCTAssertEqual(error as? CloudError, .offline)
        }
        XCTAssertEqual(calls.count, 1)
    }

    func testARefreshLostOnTheWayGoesAgain() async throws {
        auth.debugStore(AuthSession(accessToken: "access-1", refreshToken: "refresh-1",
                                    expiresAt: Date().addingTimeInterval(-60),
                                    userID: "8d3f6a52-1c4e-4b7a-9f20-5e6d7c8b9a01", email: "tester@example.com"))
        var refreshes = 0
        auth.debugTransport = { request in
            refreshes += 1
            if refreshes == 1 { throw URLError(.secureConnectionFailed) }
            let body = #"{"access_token":"access-2","refresh_token":"refresh-2","expires_in":3600,"token_type":"bearer","user":{"id":"8d3f6a52-1c4e-4b7a-9f20-5e6d7c8b9a01","email":"tester@example.com"}}"#
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (Data(body.utf8), response)
        }
        let session = try await auth.refresh()
        XCTAssertEqual(session.accessToken, "access-2")
        XCTAssertEqual(refreshes, 2)
        XCTAssertTrue(auth.isSignedIn)
    }
}
