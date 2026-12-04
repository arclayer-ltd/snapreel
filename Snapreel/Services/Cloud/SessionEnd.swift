import Foundation

/// Why a session can't go on, so Snapreel signs out on this iPhone instead of asking again and again.
enum SessionEnd: String, Equatable {
    /// The sign-in is gone on the server: signed out everywhere, revoked, or the account deleted (Supabase
    /// answers a refresh the same way for all three).
    case ended
    /// snapreel.video says the account itself no longer exists.
    case accountGone

    /// Supabase Auth's answer to `POST /token?grant_type=refresh_token` that was not a success. A definitive
    /// "this session or user doesn't exist" ends the session; anything else (no connection, 5xx, 429, a
    /// proxy's page) is worth another try later and returns nil.
    static func fromRefresh(status: Int, code: String?, message: String?) -> SessionEnd? {
        if status == 0 || status == 408 || status == 429 || status >= 500 { return nil }
        let code = (code ?? "").lowercased()
        if code == "user_not_found" { return .accountGone }
        if endedCodes.contains(code) { return .ended }
        // Older GoTrue: 400 {"error": "invalid_grant", "error_description": "Invalid Refresh Token: …"}.
        let text = (message ?? "").lowercased()
        if text.contains("invalid refresh token") || text.contains("refresh token not found") { return .ended }
        return nil
    }

    /// Supabase Auth codes that mean the refresh token can never work again.
    static let endedCodes: Set<String> = [
        "refresh_token_not_found", "refresh_token_already_used", "session_not_found", "session_expired",
        "user_banned", "invalid_grant",
    ]

    /// snapreel.video's 401 (or 403) body when it knows why the token was refused: `{error: "unauthorized",
    /// signedOut: "account_deleted" | "session_ended"}`. A plain 401 returns nil: the token may just be old,
    /// so it is refreshed once first.
    static func fromAPI(status: Int, body: Data) -> SessionEnd? {
        guard status == 401 || status == 403 else { return nil }
        struct Body: Decodable { var signedOut: String? }
        switch (try? JSONDecoder().decode(Body.self, from: body))?.signedOut {
        case "account_deleted": return .accountGone
        case "session_ended": return .ended
        default: return nil
        }
    }
}

/// How long to leave Supabase Auth alone after a refresh failed for a reason that may pass (offline, 5xx): 2 s,
/// then 5, 15, 30, 60, 120 and at most 5 minutes. Every caller in the meantime gets the last error at once,
/// so a screen, an upload and a purchase retry can't hammer the server between them.
struct RefreshBackoff: Equatable {
    static let delays: [TimeInterval] = [2, 5, 15, 30, 60, 120, 300]

    private(set) var failures = 0
    private(set) var until: Date?

    mutating func failed(at now: Date) {
        until = now.addingTimeInterval(Self.delays[min(failures, Self.delays.count - 1)])
        failures += 1
    }

    mutating func reset() {
        failures = 0
        until = nil
    }

    /// Seconds still to wait at `now`, or nil when a refresh may go out.
    func wait(at now: Date) -> TimeInterval? {
        guard let until, until > now else { return nil }
        return until.timeIntervalSince(now)
    }
}
