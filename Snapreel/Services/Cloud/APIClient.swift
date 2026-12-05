import Foundation
import os

/// What can go wrong talking to snapreel.video or Supabase, in words the screens can show.
enum CloudError: Error, Equatable {
    /// The Supabase values in `CloudConfig` are still placeholders.
    case notConfigured
    /// Not signed in, or the session ended.
    case signedOut
    /// No connection: iOS says this iPhone has no network at all.
    case offline
    /// A connection, but the request died on its way and no answer came back (a dropped or refused connection, a
    /// failed secure connection, a time-out…). `code` is the NSURLError code (or the other domain's), for reports.
    case unreachable(code: Int)
    /// 402: a plan limit.
    case limit(CloudLimitReason)
    /// Sign-in refused (wrong or expired code…), with a message to show.
    case auth(String)
    /// 404 or 410: the link was deleted or expired.
    case notFound
    /// 409: the server doesn't have all of the upload's files.
    case incomplete([String])
    /// Any other HTTP error.
    case server(status: Int, message: String?)
    /// A response that doesn't match the contract.
    case unreadable

    var message: String {
        switch self {
        case .notConfigured: return "Share links aren't switched on in this version of Snapreel yet."
        case .signedOut: return "Sign in to share links."
        case .offline: return "You're offline. Check your connection and try again."
        case .unreachable(let code):
            // Not "offline": the phone has a connection, but the request never got through. The code goes in the text
            // so a screenshot or recording says what happened.
            let tag = code == 0 ? "" : " (network error \(code))"
            return "Snapreel couldn't get through to snapreel.video. Your connection may be slow or blocking it. Try again, or switch between Wi-Fi and mobile data.\(tag)"
        case .limit(.links): return "You've used all \(CloudConfig.freeLinkLimit) free links."
        case .limit(.duration): return "This recording is longer than your plan allows."
        case .limit(.proFeature): return "That's part of Snapreel Pro."
        case .auth(let text): return text
        case .notFound: return "This link no longer exists."
        case .incomplete: return "The upload isn't complete yet."
        case .server(let status, let text):
            // A server fault's own words ("Something went wrong.") don't help; say what's known and what to do.
            if status >= 500 {
                return "snapreel.video is having a problem right now (error \(status)). It isn't your connection. Try again in a few minutes."
            }
            if let text, !text.isEmpty { return text }
            return status > 0
                ? "snapreel.video didn't accept that (error \(status)). Try again in a moment."
                : "snapreel.video didn't answer properly. Try again in a moment."
        case .unreadable: return "snapreel.video sent something Snapreel couldn't read. Try again in a moment."
        }
    }

    /// No answer came back at all, offline or not: worth waiting for the connection rather than giving up.
    var isNoAnswer: Bool {
        switch self {
        case .offline, .unreachable: return true
        default: return false
        }
    }

    /// A failure that happened before any HTTP answer, in words the screens can show. Only "no network at all" is
    /// `.offline`; everything else that stopped the request on its way is `.unreachable` with its code. (Build 203
    /// said "snapreel.video didn't answer properly" for these, which looked like a server fault: the server never saw
    /// the request.)
    static func from(network error: Error) -> CloudError {
        if let cloud = error as? CloudError { return cloud }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff:
                return .offline
            default: break
            }
        }
        return .unreachable(code: ns.code)
    }
}

/// When a request that got no answer at all is sent again by itself, before anyone sees an error.
///
/// The owner's carrier (5 Dec 2026, build 203) drops the first request of a Copy link every time: no log on Vercel or
/// Supabase, about 9 s of "Asking snapreel.video for a link…", then an error; Try again worked in 1.5 s. So a request
/// that failed on its way is sent again on a fresh connection, after a short pause, when sending it twice is harmless.
enum TransportRetry {
    /// Pauses before the second and third tries.
    static let pauses: [TimeInterval] = [0.6, 1.8]
    /// No new try once this long has gone since the first began: someone is watching a spinner.
    static let budget: TimeInterval = 40

    /// Sending it twice changes nothing more than sending it once.
    /// - GET, PUT, PATCH and DELETE by their nature;
    /// - POST /videos: the server looks the recording's `local_id` up first and returns the same link (and a unique
    ///   index on owner + local_id turns a second insert at the same moment into that same answer);
    /// - POST /videos/{id}/progress, /devices (an upsert), /purchases/verify (by transaction), /auth/handoff (a fresh
    ///   one-time link; the unused one expires).
    /// Not account/delete, blocks or comment approval: no one is waiting on a spinner for those, and a lost answer is
    /// better said than guessed at.
    static func isRepeatable(method: String, path: String) -> Bool {
        switch method.uppercased() {
        case "GET", "HEAD", "PUT", "PATCH", "DELETE": return true
        case "POST":
            let parts = path.split(separator: "/").map(String.init)
            if parts == ["videos"] || parts == ["devices"] || parts == ["purchases", "verify"] || parts == ["auth", "handoff"] {
                return true
            }
            return parts.count == 3 && parts[0] == "videos" && parts[2] == "progress"
        default: return false
        }
    }

    /// Worth another try: the request may simply have met a bad connection. Not when iOS says there is no network,
    /// when the request was cancelled, or when it could never work (a bad address).
    static func isWorthRetrying(_ error: Error) -> Bool {
        if error is CloudError || error is CancellationError { return false }
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return true }
        switch ns.code {
        case NSURLErrorCancelled, NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed,
             NSURLErrorInternationalRoamingOff, NSURLErrorBadURL, NSURLErrorUnsupportedURL,
             NSURLErrorCallIsActive, NSURLErrorAppTransportSecurityRequiresSecureConnection:
            return false
        default:
            return true
        }
    }

    /// How long to pause before trying again after `failures` failed tries (1 after the first), or nil to give up and
    /// show the error.
    static func pause(afterFailures failures: Int, elapsed: TimeInterval, error: Error, method: String,
                      path: String) -> TimeInterval? {
        guard failures >= 1, failures <= pauses.count, elapsed < budget,
              isRepeatable(method: method, path: path), isWorthRetrying(error) else { return nil }
        return pauses[failures - 1]
    }

    /// The error's code, for the message and the log: the NSURLError code, or the other domain's own.
    static func code(of error: Error) -> Int { (error as NSError).code }

    /// "NSURLErrorDomain -1200 (kCFErrorDomainCFNetwork -9816)": the error and what is underneath, for the log.
    static func describe(_ error: Error) -> String {
        let ns = error as NSError
        var text = "\(ns.domain) \(ns.code)"
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            text += " (\(underlying.domain) \(underlying.code))"
        }
        if let stream = ns.userInfo["_kCFStreamErrorCodeKey"] as? Int { text += " stream \(stream)" }
        return text
    }
}

/// A request that met no answer: what it was and how it ended. Logged, and handed to `APIClient.onTransportFailure`
/// (where usage reporting can count them once it is merged; nothing here depends on it).
struct TransportFailure: Equatable {
    var method: String
    /// The API path, never a query or token ("videos", "videos/{id}/progress" with the id left in).
    var path: String
    var code: Int
    var detail: String
    /// Which try failed: 1 for the first.
    var attempt: Int
    /// A later try got an answer.
    var recovered: Bool
}

/// Every owner endpoint in docs/pro/API.md, with the Bearer token from `AuthService`. A 401
/// refreshes the token and tries once more. In DEBUG fixture screens a `stub` answers instead
/// of the network.
@MainActor
final class APIClient {
    static let shared = APIClient()

    private var session = APIClient.makeSession()
    /// When the session last got an answer. A connection left idle (Snapreel in the background while a recording is
    /// made) can be dead without iOS knowing; a request sent on it gets no answer, so after a pause a fresh session
    /// opens a fresh connection instead.
    private var lastAnswer: Date?
    /// Longer than this without an answer and the next request starts on a fresh session.
    static let idleLimit: TimeInterval = 30

    /// Every request that got no answer (logged too). For usage reporting once that is merged, for example
    /// `APIClient.shared.onTransportFailure = { Telemetry.track(.networkFailure(code: $0.code, recovered: $0.recovered)) }`.
    var onTransportFailure: ((TransportFailure) -> Void)?
    /// The pause between tries (tests make it instant).
    var pause: (TimeInterval) async -> Void = { seconds in
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
    /// Tests: sessions made since launch.
    private(set) var sessionsMade = 1
    private let log = Logger(subsystem: "co.arclayer.snapreel", category: "api")

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 25
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    /// Lets requests under way on the old session finish, and sends new ones on new connections.
    private func freshSession() {
        session.finishTasksAndInvalidate()
        session = Self.makeSession()
        sessionsMade += 1
        lastAnswer = nil
    }

    #if DEBUG
    /// Answers requests in debug fixture screens; nothing reaches the network while set.
    var stub: CloudStub?
    /// Tests: answers snapreel.video requests instead of the network (after the token is found, unlike `stub`).
    var debugTransport: ((URLRequest) async throws -> (Data, HTTPURLResponse))?
    #endif

    // MARK: Account

    func me() async throws -> CloudMe {
        try await send("GET", "me")
    }

    func updateMe(_ change: UpdateMeRequest) async throws -> CloudMe {
        try await send("PATCH", "me", body: change)
    }

    func deleteAccount() async throws {
        try await sendEmpty("POST", "account/delete")
    }

    /// A one-time link that opens the web dashboard signed in as this account.
    func webSignInLink() async throws -> URL {
        let response: WebSignInLinkResponse = try await send("POST", "auth/handoff")
        return response.url
    }

    // MARK: Videos

    func createVideo(_ request: CreateVideoRequest) async throws -> CreateVideoResponse {
        try await send("POST", "videos", body: request)
    }

    func videos() async throws -> [VideoSummary] {
        try await send("GET", "videos")
    }

    func video(_ id: String) async throws -> VideoDetail {
        try await send("GET", "videos/\(id)")
    }

    @discardableResult
    func updateVideo(_ id: String, _ change: UpdateVideoRequest) async throws -> VideoDetail {
        try await send("PATCH", "videos/\(id)", body: change)
    }

    /// All files are up: the link can be watched. The server checks the video is stored, with this size.
    func finishUpload(_ id: String, size: Int64) async throws -> VideoDetail {
        try await updateVideo(id, UpdateVideoRequest(status: .ready, sizeBytes: size > 0 ? size : nil))
    }

    /// How far an upload is, for the watch page. Nothing depends on it, so failures are ignored (a server from before
    /// this call answers 404).
    func reportUpload(_ id: String, sent: Int64, total: Int64) async {
        try? await sendEmpty("POST", "videos/\(id)/progress", body: UploadProgressRequest(uploadedBytes: sent, totalBytes: total))
    }

    /// Stops sharing: the server deletes the files and keeps nothing.
    func deleteVideo(_ id: String) async throws {
        try await sendEmpty("DELETE", "videos/\(id)")
    }

    func insights(_ id: String) async throws -> CloudInsights {
        try await send("GET", "videos/\(id)/insights")
    }

    func activity(_ id: String) async throws -> CloudActivity {
        try await send("GET", "videos/\(id)/activity")
    }

    // MARK: Moderation

    func deleteComment(_ id: String) async throws {
        try await sendEmpty("DELETE", "comments/\(id)")
    }

    /// Publishes a comment the word filter held, so viewers can see it.
    func approveComment(_ id: String) async throws -> CloudComment {
        try await send("POST", "comments/\(id)/approve")
    }

    /// Blocks the viewer who wrote `commentID` (or sent `reactionID`) from all your videos.
    func block(commentID: String? = nil, reactionID: String? = nil) async throws {
        try await sendEmpty("POST", "blocks", body: BlockRequest(commentId: commentID, reactionId: reactionID))
    }

    // MARK: Devices and purchases

    func registerDevice(token: String, environment: String) async throws {
        try await sendEmpty("POST", "devices",
                            body: RegisterDeviceRequest(token: token, environment: environment, appVersion: AppInfo.version))
    }

    func unregisterDevice(token: String) async throws {
        try await sendEmpty("DELETE", "devices/\(token)")
    }

    /// The same, for a session that has already been signed out here: with its own token, never refreshed.
    func unregisterDevice(token: String, bearer: String) async throws {
        _ = try await perform("DELETE", "devices/\(token)", body: Optional<Nothing>.none, bearer: bearer)
    }

    func verifyPurchase(signedTransaction: String) async throws -> CloudPlan {
        let response: VerifyPurchaseResponse = try await send("POST", "purchases/verify",
                                                              body: VerifyPurchaseRequest(signedTransaction: signedTransaction))
        return response.plan
    }

    // MARK: - Transport

    private struct Nothing: Encodable {}

    private func send<Response: Decodable>(_ method: String, _ path: String) async throws -> Response {
        try await send(method, path, body: Optional<Nothing>.none)
    }

    private func send<Response: Decodable, Body: Encodable>(_ method: String, _ path: String,
                                                           body: Body?) async throws -> Response {
        let data = try await perform(method, path, body: body)
        do {
            return try CloudJSON.decoder.decode(Response.self, from: data)
        } catch {
            throw CloudError.unreadable
        }
    }

    private func sendEmpty(_ method: String, _ path: String) async throws {
        _ = try await perform(method, path, body: Optional<Nothing>.none)
    }

    private func sendEmpty<Body: Encodable>(_ method: String, _ path: String, body: Body) async throws {
        _ = try await perform(method, path, body: body)
    }

    /// Sends the request with the session's token. A 401 that says why (`SessionEnd.fromAPI`) signs out at once; a
    /// plain 401 refreshes the token and tries once more, and signs out when the fresh token is refused too. With
    /// `bearer`, that token is used as it is and nothing is refreshed or signed out.
    private func perform<Body: Encodable>(_ method: String, _ path: String, body: Body?,
                                          bearer: String? = nil) async throws -> Data {
        #if DEBUG
        if let stub { return try stub.answer(method, path) }
        #endif
        guard CloudConfig.isConfigured else { throw CloudError.notConfigured }
        let auth = AuthService.shared
        var ending = auth.session
        var token: String
        if let bearer { token = bearer } else { token = try await auth.validAccessToken() }
        let bodyData = try body.map { try CloudJSON.encoder.encode($0) }
        for attempt in 0..<2 {
            var request = URLRequest(url: CloudConfig.apiBaseURL.appendingPathComponent(path))
            request.httpMethod = method
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            if let bodyData {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = bodyData
            }
            let (data, response) = try await exchange(request, method: method, path: path)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if let end = SessionEnd.fromAPI(status: status, body: data) {
                if bearer == nil { auth.endSession(end, of: ending) }
                throw CloudError.signedOut
            }
            switch status {
            case 200..<300:
                return data
            case 401 where bearer != nil:
                throw CloudError.signedOut
            case 401 where attempt == 0:
                // Throws `.signedOut` (and has signed out) when Supabase says the session is gone.
                token = try await auth.refresh().accessToken
                ending = auth.session
                continue
            case 401:
                // A token that was just refreshed is refused too: the account or its sign-in is gone here.
                auth.endSession(.ended, of: ending)
                throw CloudError.signedOut
            case 402:
                let details = try? CloudJSON.decoder.decode(APIErrorBody.self, from: data)
                throw CloudError.limit(details?.reason ?? .proFeature)
            case 404, 410:
                throw CloudError.notFound
            default:
                let details = try? CloudJSON.decoder.decode(APIErrorBody.self, from: data)
                if status == 409, details?.error == "upload_incomplete" {
                    throw CloudError.incomplete(details?.missing ?? ["video.mp4"])
                }
                throw CloudError.server(status: status, message: details?.message)
            }
        }
        throw CloudError.signedOut
    }

    /// Sends one request and returns whatever answer comes back. A request that gets no answer at all is sent again
    /// on a fresh connection, after a short pause, when that is harmless (`TransportRetry`); otherwise, or when the
    /// tries run out, it throws `.offline` or `.unreachable(code)`.
    private func exchange(_ request: URLRequest, method: String, path: String) async throws -> (Data, URLResponse) {
        let began = Date()
        var failures = 0
        while true {
            if let lastAnswer, Date().timeIntervalSince(lastAnswer) > Self.idleLimit { freshSession() }
            do {
                let answer = try await sendOnce(request)
                lastAnswer = Date()
                if failures > 0 {
                    log.notice("\(method, privacy: .public) \(path, privacy: .public) answered on try \(failures + 1)")
                    onTransportFailure?(TransportFailure(method: method, path: path, code: 0, detail: "answered",
                                                         attempt: failures + 1, recovered: true))
                }
                return answer
            } catch {
                failures += 1
                let code = TransportRetry.code(of: error)
                let detail = TransportRetry.describe(error)
                let elapsed = Date().timeIntervalSince(began)
                let pause = TransportRetry.pause(afterFailures: failures, elapsed: elapsed, error: error,
                                                 method: method, path: path)
                log.error("\(method, privacy: .public) \(path, privacy: .public) got no answer on try \(failures) after \(elapsed, format: .fixed(precision: 1), privacy: .public) s: \(detail, privacy: .public)\(pause == nil ? "" : ", trying again", privacy: .public)")
                onTransportFailure?(TransportFailure(method: method, path: path, code: code, detail: detail,
                                                     attempt: failures, recovered: false))
                guard let pause, !Task.isCancelled else { throw CloudError.from(network: error) }
                // The connection it went on may be the problem: the next try opens a new one.
                freshSession()
                await self.pause(pause)
            }
        }
    }

    private func sendOnce(_ request: URLRequest) async throws -> (Data, URLResponse) {
        #if DEBUG
        if let debugTransport {
            let answer = try await debugTransport(request)
            return (answer.0, answer.1)
        }
        #endif
        return try await session.data(for: request)
    }
}
