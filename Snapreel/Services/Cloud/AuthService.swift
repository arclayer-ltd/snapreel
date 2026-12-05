import CryptoKit
import Foundation
import SwiftUI

/// The signed-in session: Supabase Auth (GoTrue) tokens, kept in the Keychain.
struct AuthSession: Codable, Hashable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var userID: String
    var email: String?

    /// The user's id as a UUID, for StoreKit's `appAccountToken`.
    var userUUID: UUID? { UUID(uuidString: userID) }
}

/// Signing in and staying signed in, by talking to GoTrue directly with URLSession (no SDK):
/// a 6-digit email code, or Sign in with Apple through its identity token. Every call sends
/// the publishable key as `apikey`. Owner calls to snapreel.video get the access token from
/// `validAccessToken()`, which refreshes it a minute before it runs out.
@MainActor
final class AuthService: ObservableObject {
    static let shared = AuthService()

    @Published private(set) var session: AuthSession?
    /// Who you are, your plan and usage (`GET /api/me`), kept so the screens know your plan offline.
    @Published private(set) var me: CloudMe?
    /// Why the last session ended by itself (Supabase or snapreel.video said it no longer exists), so the Account
    /// screen can say so. Nil after signing in or out yourself.
    @Published private(set) var ended: SessionEnd?

    var isSignedIn: Bool { session != nil }

    /// Pro by the server's word, or by an App Store entitlement on this iPhone that the server
    /// hasn't confirmed yet (for example while offline after buying).
    var isPro: Bool { me?.isPro == true || PurchaseService.shared.hasLocalEntitlement }

    var email: String? { me?.user.email ?? session?.email }

    /// "Sam Lee", or the part of the email before the @.
    var displayName: String {
        if let name = me?.user.displayName?.trimmingCharacters(in: .whitespaces), !name.isEmpty { return name }
        if let email, let local = email.split(separator: "@").first { return String(local) }
        return "Your account"
    }

    private var refreshTask: Task<AuthSession, Error>?
    private var backoff = RefreshBackoff()
    private var lastRefreshError: Error?
    /// The time, for the refresh backoff (tests move it on).
    var now: () -> Date = { Date() }

    private static let sessionKey = "session"
    private static let meKey = "me"

    private init() {
        if let data = Keychain.data(for: Self.sessionKey) {
            session = try? CloudJSON.decoder.decode(AuthSession.self, from: data)
        }
        if session != nil, let data = Keychain.data(for: Self.meKey) {
            me = try? CloudJSON.decoder.decode(CloudMe.self, from: data)
        }
    }

    // MARK: - Email code

    /// Sends a 6-digit code to `email` (creates the account the first time).
    func sendCode(to email: String) async throws {
        struct Body: Encodable {
            var email: String
            var create_user = true
        }
        _ = try await gotrue("otp", body: Body(email: email))
    }

    /// Checks the code and signs in.
    func verify(email: String, code: String) async throws {
        struct Body: Encodable {
            var type = "email"
            var email: String
            var token: String
        }
        let data = try await gotrue("verify", body: Body(email: email, token: code))
        try await finishSignIn(with: data, fullName: nil)
        Telemetry.track(.signedIn(.email))
    }

    // MARK: - Sign in with Apple

    /// Exchanges Apple's identity token for a session. `rawNonce` is the value whose SHA256
    /// went into the Apple request. Apple sends the name only the first time, so it is saved
    /// to the profile then.
    func signInWithApple(identityToken: String, rawNonce: String, fullName: PersonNameComponents?) async throws {
        struct Body: Encodable {
            var provider = "apple"
            var id_token: String
            var nonce: String
        }
        let data = try await gotrue("token", query: "grant_type=id_token",
                                    body: Body(id_token: identityToken, nonce: rawNonce))
        try await finishSignIn(with: data, fullName: fullName)
        Telemetry.track(.signedIn(.apple))
    }

    /// A random nonce for Sign in with Apple.
    static func makeNonce(length: Int = 32) -> String {
        let characters = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in characters[Int.random(in: 0..<characters.count, using: &generator)] })
    }

    /// Hex SHA256, as Apple expects in `ASAuthorizationAppleIDRequest.nonce`.
    static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Tokens

    /// A current access token, refreshed first when it runs out within `seconds` (a minute unless an upload needs it
    /// to stay good longer). When refreshing fails but the token is still good, the token is used.
    func validAccessToken(for seconds: TimeInterval = 60) async throws -> String {
        guard let current = session else { throw CloudError.signedOut }
        let left = current.expiresAt.timeIntervalSinceNow
        if left > seconds { return current.accessToken }
        do {
            return try await refresh().accessToken
        } catch {
            if left > 60, (error as? CloudError) != .signedOut { return current.accessToken }
            throw error
        }
    }

    /// Refreshes the session once, however many callers ask at the same time. A definitive "this session or user
    /// no longer exists" signs out here (`endSession`) and throws `.signedOut`; it is never asked again. Anything
    /// else (offline, a server fault) keeps the session and waits a little longer each time (`RefreshBackoff`):
    /// callers in the meantime get the same error without a request.
    @discardableResult
    func refresh() async throws -> AuthSession {
        if let refreshTask { return try await refreshTask.value }
        guard let current = session else { throw CloudError.signedOut }
        if backoff.wait(at: now()) != nil { throw lastRefreshError ?? CloudError.offline }
        let task = Task { @MainActor () throws -> AuthSession in
            struct Body: Encodable { var refresh_token: String }
            do {
                let (status, data) = try await self.gotrueResponse("token", query: "grant_type=refresh_token",
                                                                   body: Body(refresh_token: current.refreshToken))
                guard (200..<300).contains(status) else {
                    let details = try? JSONDecoder().decode(GoTrueError.self, from: data)
                    let message = details?.msg ?? details?.error_description ?? details?.message
                    if let end = SessionEnd.fromRefresh(status: status, code: details?.error_code ?? details?.error,
                                                        message: message) {
                        self.endSession(end, of: current)
                        throw CloudError.signedOut
                    }
                    throw CloudError.server(status: status, message: nil)
                }
                let next = try Self.session(from: data, fallbackEmail: current.email)
                // Signed out, or into another account, while it was on its way.
                guard self.session?.refreshToken == current.refreshToken else { throw CloudError.signedOut }
                self.store(next)
                self.backoff.reset()
                self.lastRefreshError = nil
                return next
            } catch CloudError.signedOut {
                throw CloudError.signedOut
            } catch {
                self.backoff.failed(at: self.now())
                self.lastRefreshError = error
                throw error
            }
        }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    /// The session can't go on (`SessionEnd`): forget it here, with the cached plan and this iPhone's push
    /// registration. Recordings always stay. An account that is gone takes its links and uploads with it; a
    /// sign-in that merely ended keeps them for when the same person signs in again. Only `ending` is cleared:
    /// a newer sign-in made meanwhile stays.
    func endSession(_ end: SessionEnd, of ending: AuthSession? = nil) {
        guard let current = session else { return }
        if let ending, ending.refreshToken != current.refreshToken { return }
        PushService.shared.forgetRegistration()
        clearLocal(keepsUploads: end == .ended)
        ended = end
    }

    // MARK: - Signing out

    /// Forgets the session here at once, then tells the server (best effort, in the background): signing out
    /// works without a connection. Recordings stay.
    func signOut() async {
        let ending = session
        if ending != nil { Telemetry.track(.signedOut) }
        let pushToken = PushService.shared.forgetRegistration()
        // Uploads wait and links stay with their recordings until someone else signs in (`finishSignIn`).
        clearLocal(keepsUploads: true)
        guard let ending, CloudConfig.isConfigured else { return }
        Task { @MainActor in await self.tellServerSignedOut(ending, pushToken: pushToken) }
    }

    /// Stops pushes to this iPhone for `ending` and ends it on Supabase, with a token refreshed for the purpose
    /// when it ran out. Nothing is stored and failures are ignored.
    private func tellServerSignedOut(_ ending: AuthSession, pushToken: String?) async {
        var token: String? = ending.accessToken
        if ending.expiresAt.timeIntervalSince(now()) < 60 {
            struct Body: Encodable { var refresh_token: String }
            token = nil
            if let answer = try? await gotrueResponse("token", query: "grant_type=refresh_token",
                                                      body: Body(refresh_token: ending.refreshToken)),
               (200..<300).contains(answer.0) {
                token = (try? Self.session(from: answer.1, fallbackEmail: nil))?.accessToken
            }
        }
        guard let token else { return }
        if let pushToken { try? await APIClient.shared.unregisterDevice(token: pushToken, bearer: token) }
        struct Nothing: Encodable {}
        _ = try? await gotrueResponse("logout", body: Nothing(), bearer: token, timeout: 10)
    }

    /// Forgets the session, the cached profile and this iPhone's copy of your links. Used
    /// after signing out and after deleting the account. A session that ended by itself keeps its uploads, which carry
    /// on when the same person signs in again.
    func clearLocal(keepsUploads: Bool = false) {
        Keychain.remove(Self.sessionKey)
        Keychain.remove(Self.meKey)
        session = nil
        me = nil
        ended = nil
        backoff.reset()
        lastRefreshError = nil
        // Kept for the same person: uploads carry on and links show on their recordings when they sign in again.
        guard !keepsUploads else { return }
        Uploader.shared.cancelAll()
        AppEnvironment.shared.library.removeAllLinks()
        UserDefaults.standard.removeObject(forKey: Self.lastUserKey)
    }

    // MARK: - Deleting the account

    enum Deletion: Equatable {
        /// Deleted now, or snapreel.video said it was already gone.
        case deleted
        /// The sign-in had already ended, so the server couldn't be asked; signed out here.
        case signedOut
    }

    /// Deletes the account on snapreel.video, then everything about it on this iPhone. When the account or its
    /// sign-in is already gone that is the end of it too, not an error: this iPhone is signed out either way.
    /// Throws only when snapreel.video couldn't be reached or failed, and then nothing changes here.
    func deleteAccount() async throws -> Deletion {
        guard session != nil else { return finishDeleting(.signedOut) }
        await PushService.shared.unregister()
        do {
            try await APIClient.shared.deleteAccount()
            return finishDeleting(.deleted)
        } catch CloudError.signedOut {
            return finishDeleting(ended == .accountGone ? .deleted : .signedOut)
        }
    }

    private func finishDeleting(_ outcome: Deletion) -> Deletion {
        Telemetry.track(outcome == .deleted ? .accountDeleted : .signedOut)
        PushService.shared.forgetRegistration()
        clearLocal()
        return outcome
    }

    // MARK: - Profile and plan

    private var meTask: (user: String, task: Task<Void, Never>)?

    /// Reloads `me` from the server; quiet on failure. Callers at the same time share one request. The plan can
    /// change anywhere (the web, another iPhone, Apple), so screens that show it ask again when they appear.
    func refreshMe() async {
        guard let asked = session?.userID else { return }
        if let meTask, meTask.user == asked { return await meTask.task.value }
        let task = Task { @MainActor in
            guard let latest = try? await APIClient.shared.me() else { return }
            // Signed out, or into another account, while it was asked.
            guard self.session?.userID.lowercased() == asked.lowercased(),
                  latest.user.id.lowercased() == asked.lowercased() else { return }
            self.setMe(latest)
        }
        meTask = (asked, task)
        await task.value
        if meTask?.task == task { meTask = nil }
    }

    func setMe(_ latest: CloudMe) {
        me = latest
        #if DEBUG
        // Fixture screens keep nothing in the Keychain.
        if APIClient.shared.stub != nil { return }
        #endif
        if let data = try? CloudJSON.encoder.encode(latest) { Keychain.set(data, for: Self.meKey) }
    }

    /// Applies a plan the server returned (after a purchase was verified).
    func apply(plan: CloudPlan) {
        guard var current = me else { return }
        current.plan = plan
        if plan.tier == .pro {
            current.usage.linkLimit = nil
            current.usage.maxDurationS = CloudConfig.proMaxDuration
            current.usage.quality = "1080p"
        }
        setMe(current)
    }

    // MARK: - Private

    private func finishSignIn(with data: Data, fullName: PersonNameComponents?) async throws {
        let next = try Self.session(from: data, fallbackEmail: nil)
        let previous = UserDefaults.standard.string(forKey: Self.lastUserKey)
        store(next)
        // Only the Supabase user id, and only if Telemetry.identifiesSignedInUsers is turned on (it is off).
        Telemetry.shared.signedIn(userID: next.userID)
        ended = nil
        backoff.reset()
        lastRefreshError = nil
        // Someone else's links and uploads, kept since they signed out, go.
        if let previous, previous.lowercased() != next.userID.lowercased() {
            AppEnvironment.shared.library.removeAllLinks()
        }
        Uploader.shared.cancelJobs(notOwnedBy: next.userID)
        Haptics.success()
        await refreshMe()
        if let fullName, me?.user.displayName?.isEmpty ?? true {
            let name = PersonNameComponentsFormatter.localizedString(from: fullName, style: .default)
                .trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, let updated = try? await APIClient.shared.updateMe(UpdateMeRequest(displayName: name)) {
                setMe(updated)
            }
        }
        CloudServices.didSignIn()
    }

    /// Who signed in last on this iPhone, also after signing out.
    private static let lastUserKey = "cloud.lastUserID"

    private func store(_ next: AuthSession) {
        session = next
        UserDefaults.standard.set(next.userID, forKey: Self.lastUserKey)
        if let data = try? CloudJSON.encoder.encode(next) { Keychain.set(data, for: Self.sessionKey) }
    }

    private struct GoTrueSession: Decodable {
        struct User: Decodable {
            var id: String
            var email: String?
        }

        var access_token: String
        var refresh_token: String
        var expires_in: Double?
        var expires_at: Double?
        var user: User?
    }

    private static func session(from data: Data, fallbackEmail: String?) throws -> AuthSession {
        guard let decoded = try? JSONDecoder().decode(GoTrueSession.self, from: data) else {
            throw CloudError.unreadable
        }
        let expiry: Date
        if let at = decoded.expires_at {
            expiry = Date(timeIntervalSince1970: at)
        } else {
            expiry = Date().addingTimeInterval(decoded.expires_in ?? 3_600)
        }
        let userID = decoded.user?.id ?? Self.subject(of: decoded.access_token) ?? ""
        return AuthSession(accessToken: decoded.access_token, refreshToken: decoded.refresh_token,
                           expiresAt: expiry, userID: userID, email: decoded.user?.email ?? fallbackEmail)
    }

    /// The `sub` claim of a JWT, when a refresh response leaves out the user.
    private static func subject(of jwt: String) -> String? {
        let parts = jwt.split(separator: ".")
        guard parts.count > 1 else { return nil }
        var base64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["sub"] as? String
    }

    private struct GoTrueError: Decodable {
        var error: String?
        var error_description: String?
        var error_code: String?
        var msg: String?
        var message: String?
    }

    /// POSTs `body` to `<SUPABASE_URL>/auth/v1/<path>` and returns the status and body, whatever the status.
    /// Throws only when there is no answer (`.offline` and the like) or no configuration.
    private func gotrueResponse<Body: Encodable>(_ path: String, query: String? = nil, body: Body,
                                                 bearer: String? = nil,
                                                 timeout: TimeInterval = 20) async throws -> (Int, Data) {
        guard CloudConfig.isConfigured, let base = CloudConfig.authURL else { throw CloudError.notConfigured }
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        components?.percentEncodedQuery = query
        guard let url = components?.url else { throw CloudError.notConfigured }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(CloudConfig.publishableKey, forHTTPHeaderField: "apikey")
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONEncoder().encode(body)
        // A refresh runs before most API calls after Snapreel has been idle, so it meets the same stale connection
        // as they do (build 203). It is sent again on a new connection when it failed fast with no answer at all.
        // Supabase accepts the same refresh token again for 10 s, so a refresh that did arrive is not lost; a slow
        // failure (a time-out) is not repeated, since a token reused after those 10 s ends the session.
        let repeatable = path == "token" && query == "grant_type=refresh_token"
        let began = Date()
        var failures = 0
        var session = URLSession.shared
        defer { if session !== URLSession.shared { session.finishTasksAndInvalidate() } }
        while true {
            do {
                #if DEBUG
                if let debugTransport {
                    let (data, response) = try await debugTransport(request)
                    return (response.statusCode, data)
                }
                #endif
                let (data, response) = try await session.data(for: request)
                return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
            } catch {
                failures += 1
                let elapsed = Date().timeIntervalSince(began)
                guard repeatable, failures <= TransportRetry.pauses.count, elapsed < Self.refreshRetryWindow,
                      TransportRetry.isWorthRetrying(error), !Task.isCancelled else {
                    throw CloudError.from(network: error)
                }
                if session !== URLSession.shared { session.finishTasksAndInvalidate() }
                session = URLSession(configuration: .ephemeral)
                await APIClient.shared.pause(TransportRetry.pauses[failures - 1])
            }
        }
    }

    /// POSTs `body` to `<SUPABASE_URL>/auth/v1/<path>` and returns the response body; a refusal becomes a
    /// `CloudError` the sign-in screens can show.
    private func gotrue<Body: Encodable>(_ path: String, query: String? = nil, body: Body) async throws -> Data {
        let (status, data) = try await gotrueResponse(path, query: query, body: body)
        guard (200..<300).contains(status) else {
            let details = try? JSONDecoder().decode(GoTrueError.self, from: data)
            let code = details?.error_code ?? details?.error ?? ""
            if status == 429 { throw CloudError.auth("Too many tries. Wait a minute, then try again.") }
            if code.contains("otp") || code == "invalid_grant" || status == 403 {
                throw CloudError.auth(path == "verify"
                                      ? "That code didn't work. Check it, or send a new one."
                                      : "Your sign-in has expired. Sign in again.")
            }
            if code.contains("email") || status == 422 {
                throw CloudError.auth("Check the email address and try again.")
            }
            throw CloudError.server(status: status,
                                    message: details?.msg ?? details?.error_description ?? details?.message)
        }
        return data
    }

    // MARK: - Debug

    #if DEBUG
    /// Tests: answers Supabase Auth requests instead of the network.
    var debugTransport: ((URLRequest) async throws -> (Data, HTTPURLResponse))?

    /// A refresh that failed within this long of starting is sent again (see `gotrueResponse`): the last try still
    /// starts well inside Supabase's 10 s reuse window for the old refresh token.
    static let refreshRetryWindow: TimeInterval = 5

    /// Tests: signs in as `next` the way a real sign-in stores it (Keychain included), without the network.
    func debugStore(_ next: AuthSession) {
        store(next)
        ended = nil
        backoff.reset()
        lastRefreshError = nil
    }

    /// Fixture screens: pretend to be signed in as `me` (nothing is stored or sent). Signed out, `ended` says
    /// why the session ended by itself.
    func debugInstall(me fixture: CloudMe?, ended why: SessionEnd? = nil) {
        ended = fixture == nil ? why : nil
        if let fixture {
            session = AuthSession(accessToken: "debug", refreshToken: "debug",
                                  expiresAt: Date().addingTimeInterval(86_400),
                                  userID: fixture.user.id, email: fixture.user.email)
            me = fixture
        } else {
            session = nil
            me = nil
        }
    }
    #endif
}
