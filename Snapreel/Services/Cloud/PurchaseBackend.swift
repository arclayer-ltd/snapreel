import Combine
import Foundation

/// What the server says about a purchase it was sent, when it isn't a plain yes.
enum PurchaseServerError: Error, Equatable {
    /// Not signed in, or the session has ended.
    case signedOut
    /// No connection.
    case offline
    /// The subscription is on another Snapreel account: which one, and whether it can be moved here.
    case otherAccount(OtherAccount)
    /// This account already has Pro from another subscription, so this one can't be moved to it.
    case alreadyPro(String?)
    /// It didn't accept the transaction, and would say the same next time.
    case refused(String?)
    /// It had a problem of its own. Worth trying again.
    case unavailable
}

/// The Snapreel account that has this Apple Account's subscription, when it isn't the signed-in one.
/// Whatever is known about it, the person is told which account it is (or that it couldn't be checked),
/// and offered a way to sign in to it and a way to move Pro here.
struct OtherAccount: Equatable {
    /// Its masked address ("r•••s@icloud.com"), when it has a real one.
    var email: String?
    /// It signs in with Apple.
    var apple: Bool
    /// The server would move the subscription here when asked.
    var canMove: Bool
    /// The server said whose it is. False when it couldn't be reached: the App Store's record says the
    /// subscription was bought while signed in to another Snapreel account, and nothing more is known.
    var checked: Bool

    init(email: String? = nil, apple: Bool = false, canMove: Bool = true, checked: Bool = true) {
        self.email = email
        self.apple = apple
        self.canMove = canMove
        self.checked = checked
    }

    /// Bought for another account, by the App Store's word; the server couldn't be asked which one.
    static let unchecked = OtherAccount(checked: false)

    /// From the server's 403 `other_account`. `hint` is the masked address, Hide My Email in words, or nil when
    /// the account has no address (Sign in with Apple without one). `signIn` ("apple" or "email") comes from
    /// servers since 28 Nov 2026; before that it is worked out from the hint. A server that doesn't say whether
    /// it can be moved is asked anyway when the person wants to: it keeps its own rules.
    init(hint: String?, signIn: String?, canMove: Bool?) {
        let address = hint.flatMap { $0.contains("@") ? $0 : nil }
        self.init(email: address, apple: signIn.map { $0 == "apple" } ?? (address == nil),
                  canMove: canMove ?? true, checked: true)
    }

    /// The account in words: "r•••s@icloud.com", "your Sign in with Apple account", or nil when not known.
    var name: String? {
        if let email { return email }
        return checked && apple ? "your Sign in with Apple account" : nil
    }
}

/// The Snapreel account and server, as `PurchaseService` needs them. Tests use their own.
@MainActor
protocol PurchaseBackend: AnyObject {
    /// The signed-in account, which a purchase is made for (StoreKit's `appAccountToken`).
    var userID: UUID? { get }
    /// Whether the server's last answer had this account on Pro.
    var serverIsPro: Bool { get }
    /// Emits after the signed-in account has changed.
    var accountChanges: AnyPublisher<Void, Never> { get }

    /// `POST /api/purchases/verify`. Throws `PurchaseServerError`.
    func verify(signedTransaction: String, move: Bool) async throws -> CloudPlan
    /// Shows `plan` everywhere straight away.
    func apply(_ plan: CloudPlan)
    /// Asks the server for the account's plan again; quiet on failure.
    func refreshPlan() async
    /// The App Store's word on this account changed: screens showing the plan redraw.
    func entitlementChanged()
}

/// The real account (`AuthService`) and server (snapreel.video).
@MainActor
final class LivePurchaseBackend: PurchaseBackend {
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 20
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    var userID: UUID? { AuthService.shared.session?.userUUID }
    var serverIsPro: Bool { AuthService.shared.me?.isPro == true }

    lazy var accountChanges: AnyPublisher<Void, Never> = AuthService.shared.$session
        .map { $0?.userID }
        .removeDuplicates()
        .dropFirst()
        // @Published emits before the value is set.
        .receive(on: DispatchQueue.main)
        .map { _ in () }
        .eraseToAnyPublisher()

    func apply(_ plan: CloudPlan) {
        if AuthService.shared.me == nil {
            Task { await self.refreshPlan() }
        } else {
            AuthService.shared.apply(plan: plan)
        }
    }

    func refreshPlan() async {
        await AuthService.shared.refreshMe()
    }

    func entitlementChanged() {
        // `AuthService.isPro` reads the entitlement, but most screens only watch `AuthService`.
        AuthService.shared.objectWillChange.send()
    }

    private struct Request: Encodable {
        var signedTransaction: String
        var move: Bool?
    }

    private struct Failure: Decodable {
        var error: String?
        var message: String?
        var hint: String?
        var canMove: Bool?
        var signIn: String?
    }

    func verify(signedTransaction: String, move: Bool) async throws -> CloudPlan {
        #if DEBUG
        if APIClient.shared.stub != nil { throw PurchaseServerError.offline }
        #endif
        guard CloudConfig.isConfigured else { throw PurchaseServerError.unavailable }
        let body = try CloudJSON.encoder.encode(Request(signedTransaction: signedTransaction, move: move ? true : nil))
        var token = try await accessToken()
        for attempt in 0..<2 {
            var request = URLRequest(url: CloudConfig.apiBaseURL.appendingPathComponent("purchases/verify"))
            request.httpMethod = "POST"
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.httpBody = body
            let (data, response): (Data, URLResponse)
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                throw PurchaseServerError.offline
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            // The account or its sign-in is gone (snapreel.video says so, or a just-refreshed token is refused too).
            if let end = SessionEnd.fromAPI(status: status, body: data) ?? (status == 401 && attempt > 0 ? .ended : nil) {
                AuthService.shared.endSession(end)
                throw PurchaseServerError.signedOut
            }
            if (200..<300).contains(status) {
                guard let answer = try? CloudJSON.decoder.decode(VerifyPurchaseResponse.self, from: data) else {
                    throw PurchaseServerError.unavailable
                }
                return answer.plan
            }
            if status == 401, attempt == 0 {
                token = try await accessToken(refreshing: true)
                continue
            }
            let failure = try? CloudJSON.decoder.decode(Failure.self, from: data)
            throw Self.error(status: status, code: failure?.error, message: failure?.message,
                             hint: failure?.hint, canMove: failure?.canMove, signIn: failure?.signIn)
        }
        throw PurchaseServerError.signedOut
    }

    /// What an HTTP answer means for the purchase. Anything unclear is worth another try:
    /// giving up on a paid transaction is the one thing that must not happen by mistake.
    static func error(status: Int, code: String?, message: String?, hint: String?, canMove: Bool?,
                      signIn: String? = nil) -> PurchaseServerError {
        switch (status, code) {
        case (401, _): return .signedOut
        case (403, "other_account"): return .otherAccount(OtherAccount(hint: hint, signIn: signIn, canMove: canMove))
        case (409, "already_pro"): return .alreadyPro(message)
        case (400, "invalid_signature"), (400, "wrong_app"), (400, "unknown_product"), (400, "bad_request"):
            return .refused(message)
        default: return .unavailable
        }
    }

    private func accessToken(refreshing: Bool = false) async throws -> String {
        do {
            return refreshing ? try await AuthService.shared.refresh().accessToken
                : try await AuthService.shared.validAccessToken()
        } catch CloudError.signedOut {
            throw PurchaseServerError.signedOut
        } catch CloudError.auth {
            throw PurchaseServerError.signedOut
        } catch let error as CloudError where error.isNoAnswer {
            throw PurchaseServerError.offline
        } catch {
            throw PurchaseServerError.unavailable
        }
    }
}
