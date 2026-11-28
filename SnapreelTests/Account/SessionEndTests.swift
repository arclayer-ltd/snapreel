import XCTest
@testable import Snapreel

/// A session whose account was deleted on the server (28 Nov 2026, build 200): the app kept showing it signed in
/// and asked Supabase for a new token every few seconds, each answered 400 `refresh_token_not_found`, and Delete
/// account failed. These cover what Snapreel does now: a definitive answer signs out once, other failures keep the
/// session and back off, and deleting an account that is already gone finishes.
final class SessionEndTests: XCTestCase {
    // MARK: - Reading Supabase's and snapreel.video's answers

    func testDefinitiveRefreshAnswersEndTheSession() {
        XCTAssertEqual(SessionEnd.fromRefresh(status: 400, code: "refresh_token_not_found",
                                              message: "Invalid Refresh Token: Refresh Token Not Found"), .ended)
        XCTAssertEqual(SessionEnd.fromRefresh(status: 400, code: "refresh_token_already_used", message: nil), .ended)
        XCTAssertEqual(SessionEnd.fromRefresh(status: 403, code: "session_not_found", message: nil), .ended)
        XCTAssertEqual(SessionEnd.fromRefresh(status: 400, code: "session_expired", message: nil), .ended)
        XCTAssertEqual(SessionEnd.fromRefresh(status: 400, code: "user_banned", message: nil), .ended)
        XCTAssertEqual(SessionEnd.fromRefresh(status: 403, code: "user_not_found", message: nil), .accountGone)
        // Older GoTrue: {"error": "invalid_grant", "error_description": "Invalid Refresh Token: …"}.
        XCTAssertEqual(SessionEnd.fromRefresh(status: 400, code: "invalid_grant", message: nil), .ended)
        XCTAssertEqual(SessionEnd.fromRefresh(status: 400, code: nil, message: "Invalid Refresh Token: Already Used"), .ended)
    }

    func testPassingTroubleKeepsTheSession() {
        XCTAssertNil(SessionEnd.fromRefresh(status: 0, code: nil, message: nil))
        XCTAssertNil(SessionEnd.fromRefresh(status: 500, code: "unexpected_failure", message: nil))
        XCTAssertNil(SessionEnd.fromRefresh(status: 503, code: nil, message: "Invalid Refresh Token"))
        XCTAssertNil(SessionEnd.fromRefresh(status: 429, code: "over_request_rate_limit", message: nil))
        XCTAssertNil(SessionEnd.fromRefresh(status: 408, code: nil, message: nil))
        XCTAssertNil(SessionEnd.fromRefresh(status: 400, code: "validation_failed", message: "Something else"))
    }

    func testAPISaysWhyOnlyWhenItKnows() {
        let deleted = Data(#"{"error":"unauthorized","message":"Your session has ended.","signedOut":"account_deleted"}"#.utf8)
        let ended = Data(#"{"error":"unauthorized","signedOut":"session_ended"}"#.utf8)
        let plain = Data(#"{"error":"unauthorized","message":"Your session has ended. Sign in again."}"#.utf8)
        XCTAssertEqual(SessionEnd.fromAPI(status: 401, body: deleted), .accountGone)
        XCTAssertEqual(SessionEnd.fromAPI(status: 401, body: ended), .ended)
        XCTAssertNil(SessionEnd.fromAPI(status: 401, body: plain))
        XCTAssertNil(SessionEnd.fromAPI(status: 401, body: Data("<html>".utf8)))
        XCTAssertNil(SessionEnd.fromAPI(status: 200, body: deleted))
        XCTAssertNil(SessionEnd.fromAPI(status: 403, body: Data(#"{"error":"other_account"}"#.utf8)))
    }

    func testBackoffGrowsAndStopsAtFiveMinutes() {
        var backoff = RefreshBackoff()
        let start = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertNil(backoff.wait(at: start))
        var waits: [TimeInterval] = []
        var now = start
        for _ in 0..<9 {
            backoff.failed(at: now)
            waits.append(backoff.wait(at: now) ?? 0)
            now = now.addingTimeInterval(1_000)
        }
        XCTAssertEqual(waits, [2, 5, 15, 30, 60, 120, 300, 300, 300])
        XCTAssertNil(backoff.wait(at: now))
        backoff.reset()
        XCTAssertEqual(backoff.failures, 0)
        XCTAssertNil(backoff.wait(at: start))
    }
}

/// `AuthService`, `APIClient` and Delete account with Supabase and snapreel.video answered by the test.
@MainActor
final class SessionEndFlowTests: XCTestCase {
    private let auth = AuthService.shared
    private var refreshes = 0
    private var apiCalls = 0
    private var clock = Date()

    private static let userID = "8d3f6a52-1c4e-4b7a-9f20-5e6d7c8b9a01"

    override func setUp() async throws {
        try XCTSkipUnless(CloudConfig.isConfigured)
        refreshes = 0
        apiCalls = 0
        clock = Date()
        auth.now = { [unowned self] in self.clock }
        // A token left from another run would be unregistered first and counted.
        PushService.shared.forgetRegistration()
    }

    override func tearDown() async throws {
        auth.debugTransport = nil
        APIClient.shared.debugTransport = nil
        auth.now = { Date() }
        auth.clearLocal(keepsUploads: true)
    }

    // MARK: Helpers

    private func signIn(expiresIn seconds: TimeInterval = 3_600) {
        auth.debugStore(AuthSession(accessToken: "access-1", refreshToken: "refresh-1",
                                    expiresAt: Date().addingTimeInterval(seconds),
                                    userID: Self.userID, email: "tester@example.com"))
    }

    private static func response(_ request: URLRequest, _ status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
    }

    /// Supabase Auth answers every refresh with `status` and `body`, or fails with `failure`.
    private func supabase(_ status: Int, _ body: String, failure: Error? = nil, delay: Double = 0) {
        auth.debugTransport = { [unowned self] request in
            if request.url?.query?.contains("grant_type=refresh_token") == true { self.refreshes += 1 }
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            if let failure { throw failure }
            return (Data(body.utf8), Self.response(request, status))
        }
    }

    /// snapreel.video answers every request with `status` and `body`, or fails with `failure`.
    private func api(_ status: Int, _ body: String = "{}", failure: Error? = nil) {
        APIClient.shared.debugTransport = { [unowned self] request in
            self.apiCalls += 1
            if let failure { throw failure }
            return (Data(body.utf8), Self.response(request, status))
        }
    }

    private static let notFound = #"{"code":400,"error_code":"refresh_token_not_found","msg":"Invalid Refresh Token: Refresh Token Not Found"}"#
    private static let fresh = #"{"access_token":"access-2","refresh_token":"refresh-2","expires_in":3600,"token_type":"bearer","user":{"id":"8d3f6a52-1c4e-4b7a-9f20-5e6d7c8b9a01","email":"tester@example.com"}}"#
    private static let offline = URLError(.notConnectedToInternet)

    private func assertSignedOut(_ why: SessionEnd, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(auth.isSignedIn, file: file, line: line)
        XCTAssertNil(auth.me, file: file, line: line)
        XCTAssertEqual(auth.ended, why, file: file, line: line)
        XCTAssertNil(Keychain.data(for: "session"), "the session is still in the Keychain", file: file, line: line)
    }

    private func error(of work: () async throws -> Void) async -> CloudError? {
        do {
            try await work()
            return nil
        } catch {
            return error as? CloudError
        }
    }

    // MARK: Refreshing

    func testRefreshTokenNotFoundSignsOutOnceAndStopsAsking() async {
        signIn(expiresIn: -60)
        supabase(400, Self.notFound)
        let first = await error { _ = try await self.auth.refresh() }
        XCTAssertEqual(first, .signedOut)
        assertSignedOut(.ended)
        XCTAssertEqual(refreshes, 1)

        // Every later caller (screens, uploads, the purchase retry) gets `.signedOut` with no request.
        for _ in 0..<5 {
            let again = await error { _ = try await self.auth.validAccessToken() }
            XCTAssertEqual(again, .signedOut)
        }
        XCTAssertEqual(refreshes, 1)
    }

    func testOfflineKeepsTheSessionAndBacksOff() async {
        signIn(expiresIn: -60)
        supabase(0, "", failure: Self.offline)
        let first = await error { _ = try await self.auth.refresh() }
        XCTAssertEqual(first, .offline)
        XCTAssertTrue(auth.isSignedIn)
        XCTAssertNil(auth.ended)

        // Asked again at once: the same answer, without a request.
        let soon = await error { _ = try await self.auth.refresh() }
        XCTAssertEqual(soon, .offline)
        XCTAssertEqual(refreshes, 1)

        // After the wait it asks again; back online, it works and the backoff starts over.
        clock = clock.addingTimeInterval(3)
        supabase(200, Self.fresh)
        let next = try? await auth.refresh()
        XCTAssertEqual(next?.accessToken, "access-2")
        XCTAssertEqual(refreshes, 2)
        XCTAssertTrue(auth.isSignedIn)
    }

    func testServerFaultsKeepTheSession() async {
        signIn(expiresIn: -60)
        supabase(503, #"{"code":503,"msg":"Service Unavailable"}"#)
        let failure = await error { _ = try await self.auth.refresh() }
        XCTAssertEqual(failure, .server(status: 503, message: nil))
        XCTAssertTrue(auth.isSignedIn)
        XCTAssertNil(auth.ended)

        supabase(429, #"{"code":429,"error_code":"over_request_rate_limit"}"#)
        clock = clock.addingTimeInterval(10)
        _ = await error { _ = try await self.auth.refresh() }
        XCTAssertTrue(auth.isSignedIn)
    }

    func testCallersAtTheSameTimeShareOneRefresh() async {
        signIn(expiresIn: -60)
        supabase(200, Self.fresh, delay: 0.3)
        let tokens = await withTaskGroup(of: String?.self) { group -> [String?] in
            for _ in 0..<6 { group.addTask { try? await self.auth.validAccessToken() } }
            var all: [String?] = []
            for await token in group { all.append(token) }
            return all
        }
        XCTAssertEqual(tokens, Array(repeating: "access-2", count: 6))
        XCTAssertEqual(refreshes, 1)
    }

    // MARK: snapreel.video

    func testAPIThatSaysTheAccountIsGoneSignsOutWithoutRefreshing() async {
        signIn()
        supabase(200, Self.fresh)
        api(401, #"{"error":"unauthorized","message":"Your session has ended. Sign in again.","signedOut":"account_deleted"}"#)
        let failure = await error { _ = try await APIClient.shared.me() }
        XCTAssertEqual(failure, .signedOut)
        assertSignedOut(.accountGone)
        XCTAssertEqual(refreshes, 0)
        XCTAssertEqual(apiCalls, 1)
    }

    func testA401AfterAFreshTokenSignsOut() async {
        signIn()
        supabase(200, Self.fresh)
        api(401, #"{"error":"unauthorized","message":"Your session has ended. Sign in again."}"#)
        let failure = await error { _ = try await APIClient.shared.me() }
        XCTAssertEqual(failure, .signedOut)
        assertSignedOut(.ended)
        XCTAssertEqual(refreshes, 1)
        XCTAssertEqual(apiCalls, 2)
    }

    func testA401WhileSupabaseIsUnreachableKeepsTheSession() async {
        signIn()
        supabase(0, "", failure: Self.offline)
        api(401, #"{"error":"unauthorized"}"#)
        let failure = await error { _ = try await APIClient.shared.me() }
        XCTAssertEqual(failure, .offline)
        XCTAssertTrue(auth.isSignedIn)
    }

    func testServerFaultsFromTheAPIKeepTheSession() async {
        signIn()
        api(502, #"{"error":"server_error"}"#)
        let failure = await error { _ = try await APIClient.shared.me() }
        XCTAssertEqual(failure, .server(status: 502, message: nil))
        XCTAssertTrue(auth.isSignedIn)
        XCTAssertEqual(refreshes, 0)
    }

    // MARK: Delete account and sign out

    func testDeletingAnAccountThatIsAlreadyGoneFinishes() async throws {
        // What the owner had: the token ran out long ago and Supabase no longer knows the session.
        signIn(expiresIn: -86_400)
        supabase(400, Self.notFound)
        api(204, "")
        let outcome = try await auth.deleteAccount()
        XCTAssertEqual(outcome, .signedOut)
        XCTAssertFalse(auth.isSignedIn)
        XCTAssertNil(Keychain.data(for: "session"))
        XCTAssertEqual(apiCalls, 0)
    }

    func testDeletingWhenTheServerSaysTheAccountIsGoneCountsAsDeleted() async throws {
        signIn()
        api(401, #"{"error":"unauthorized","signedOut":"account_deleted"}"#)
        let outcome = try await auth.deleteAccount()
        XCTAssertEqual(outcome, .deleted)
        XCTAssertFalse(auth.isSignedIn)
    }

    func testDeletingDeletes() async throws {
        signIn()
        api(204, "")
        let outcome = try await auth.deleteAccount()
        XCTAssertEqual(outcome, .deleted)
        XCTAssertFalse(auth.isSignedIn)
        XCTAssertEqual(apiCalls, 1)
    }

    func testDeletingOfflineFailsAndChangesNothing() async {
        signIn()
        api(0, failure: Self.offline)
        let failure = await error { _ = try await self.auth.deleteAccount() }
        XCTAssertEqual(failure, .offline)
        XCTAssertTrue(auth.isSignedIn)
    }

    func testSigningOutWorksWithoutAConnection() async {
        signIn()
        supabase(0, "", failure: Self.offline)
        api(0, failure: Self.offline)
        await auth.signOut()
        XCTAssertFalse(auth.isSignedIn)
        XCTAssertNil(auth.ended)
        XCTAssertNil(Keychain.data(for: "session"))
    }

    func testSigningInAgainClearsTheNotice() async {
        signIn(expiresIn: -60)
        supabase(400, Self.notFound)
        _ = await error { _ = try await self.auth.refresh() }
        XCTAssertEqual(auth.ended, .ended)
        signIn()
        XCTAssertNil(auth.ended)
        XCTAssertTrue(auth.isSignedIn)
    }
}
