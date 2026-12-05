import Foundation

/// Every usage event Snapreel can send to PostHog, and every property each one carries. Nothing else is sent:
/// `Telemetry.track` takes only these cases, and their properties are small fixed words and rounded numbers.
///
/// Never add a case or property that carries what a person made or typed: no recording, title, note,
/// transcript, folder or tag name, share-link slug or address, email or name. Snapreel's promise is that
/// recordings stay on the iPhone. The list is also in `docs/telemetry/OWNER-CHECKLIST.md` (App Privacy answers);
/// change both together.
enum TelemetryEvent: Equatable {
    /// Snapreel came to the front (launch or return).
    case appOpened
    /// A camera or audio recording began, or a screen broadcast started.
    case recordingStarted(RecordingKind)
    /// A recording was saved into the library. Only the kind and a length band, never the file.
    case recordingFinished(RecordingKind, seconds: Double)
    /// An edit was saved as a new recording.
    case editorSaved
    /// A share link was made for a recording. Not the link, its slug or the recording.
    case shareLinkCreated
    /// The Snapreel Pro paywall appeared, and why.
    case paywallShown(PaywallReason)
    case purchaseStarted(productID: String)
    case purchaseCompleted(productID: String)
    case purchaseFailed(productID: String, outcome: PurchaseOutcome)
    case signedIn(SignInMethod)
    case signedOut
    case accountDeleted

    /// How a purchase that didn't go through ended. Never Apple's or the server's message.
    enum PurchaseOutcome: String {
        case cancelled
        case pending
        case alreadyYours = "already_yours"
        case failed
    }

    enum SignInMethod: String {
        case apple
        case email
    }

    /// The event name as PostHog shows it.
    var name: String {
        switch self {
        case .appOpened: return "app_opened"
        case .recordingStarted: return "recording_started"
        case .recordingFinished: return "recording_finished"
        case .editorSaved: return "editor_saved"
        case .shareLinkCreated: return "share_link_created"
        case .paywallShown: return "paywall_shown"
        case .purchaseStarted: return "purchase_started"
        case .purchaseCompleted: return "purchase_completed"
        case .purchaseFailed: return "purchase_failed"
        case .signedIn: return "signed_in"
        case .signedOut: return "signed_out"
        case .accountDeleted: return "account_deleted"
        }
    }

    /// Fixed words and banded numbers only.
    var properties: [String: String] {
        switch self {
        case .appOpened, .editorSaved, .shareLinkCreated, .signedOut, .accountDeleted:
            return [:]
        case .recordingStarted(let kind):
            return ["kind": kind.rawValue]
        case .recordingFinished(let kind, let seconds):
            return ["kind": kind.rawValue, "length": Self.lengthBand(seconds)]
        case .paywallShown(let reason):
            return ["reason": Self.reasonWord(reason)]
        case .purchaseStarted(let productID), .purchaseCompleted(let productID):
            return ["plan": Self.plan(productID)]
        case .purchaseFailed(let productID, let outcome):
            return ["plan": Self.plan(productID), "outcome": outcome.rawValue]
        case .signedIn(let method):
            return ["method": method.rawValue]
        }
    }

    /// "under_1m", "1_5m", "5_15m", "15_60m" or "over_60m".
    static func lengthBand(_ seconds: Double) -> String {
        switch seconds {
        case ..<60: return "under_1m"
        case ..<300: return "1_5m"
        case ..<900: return "5_15m"
        case ..<3600: return "15_60m"
        default: return "over_60m"
        }
    }

    static func plan(_ productID: String) -> String {
        switch productID {
        case CloudConfig.yearlyProductID: return "yearly"
        case CloudConfig.monthlyProductID: return "monthly"
        default: return "other"
        }
    }

    static func reasonWord(_ reason: PaywallReason) -> String {
        switch reason {
        case .settings: return "settings"
        case .duration: return "duration"
        case .links: return "links"
        case .feature(let feature): return "feature_\(feature.rawValue)"
        }
    }
}
