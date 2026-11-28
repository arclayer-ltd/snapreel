#if DEBUG
import SwiftUI

// Every way buying Snapreel Pro can go (ids under pro.buy.): on sample data, with no App Store and
// no server. `DebugCatalog.all` adds them with `+ purchaseScreens`.

extension DebugCatalog {
    static var purchaseScreens: [DebugScreen] {
        let yearly = CloudConfig.yearlyProductID
        return [
            purchase("pro.buy.loading", "Paywall [prices loading]", hasPrices: false) {
                $0.debugShow(loading: true)
            },
            purchase("pro.buy.noprices", "Paywall [App Store not answering]", hasPrices: false) {
                $0.debugShow(loadFailed: true)
            },
            purchase("pro.buy.starting", "Paywall [tapped, checking first]") {
                $0.debugShow(activity: .init(productID: yearly, phase: .starting))
            },
            purchase("pro.buy.waiting", "Paywall [waiting for the App Store]") {
                $0.debugShow(activity: .init(productID: yearly, phase: .appStore))
            },
            purchase("pro.buy.slow", "Paywall [App Store taking long, stop waiting]") {
                $0.debugShow(activity: .init(productID: yearly, phase: .appStore, isSlow: true))
            },
            purchase("pro.buy.switching", "Paywall [bought, switching on]") {
                $0.debugShow(activity: .init(productID: yearly, phase: .confirming))
            },
            purchase("pro.buy.cancelled", "Paywall [cancelled]") { $0.debugShow(ending: .cancelled) },
            purchase("pro.buy.pending", "Paywall [waiting for approval]") { $0.debugShow(ending: .pending) },
            purchase("pro.buy.offline", "Paywall [failed: App Store unreachable]") {
                $0.debugShow(ending: .failed("The App Store can't be reached. Check your connection and try again. You haven't been charged."))
            },
            purchase("pro.buy.notallowed", "Paywall [failed: purchases switched off]") {
                $0.debugShow(ending: .failed(PurchaseService.PurchaseError.notAllowed.text))
            },
            purchase("pro.buy.confirming", "Paywall [paid, server not reached yet]") {
                $0.debugShow(.confirming, ending: .purchased)
            },
            purchase("pro.buy.refused", "Paywall [paid, server can't confirm]") { $0.debugShow(.refused(nil)) },
            // Pro on another Snapreel account: always which one, a way to sign in to it and a way to move it here.
            purchase("pro.buy.other", "Paywall [Pro is on another account, email]") {
                $0.debugShow(.otherAccount(Self.otherEmail))
            },
            purchase("pro.buy.other.apple", "Paywall [Pro is on another account, Sign in with Apple, no email]") {
                $0.debugShow(.otherAccount(Self.otherApple))
            },
            purchase("pro.buy.other.appleemail", "Paywall [Pro is on another account, Sign in with Apple with an email]") {
                $0.debugShow(.otherAccount(OtherAccount(email: "r•••s@icloud.com", apple: true)))
            },
            purchase("pro.buy.other.unchecked", "Paywall [Pro is on another account, server not reached]") {
                $0.debugShow(.otherAccount(.unchecked))
            },
            purchase("pro.buy.other.fixed", "Paywall [Pro is on another account, can't be moved]") {
                $0.debugShow(.otherAccount(OtherAccount(email: "s•••y@example.com", canMove: false)),
                             ending: .failed("This subscription can't be moved. Sign in to the account it's on instead."))
            },
            account("account.other", "Account [Pro is on another account, email]") {
                $0.debugShow(.otherAccount(Self.otherEmail))
            },
            account("account.other.apple", "Account [Pro is on another account, Sign in with Apple]") {
                $0.debugShow(.otherAccount(Self.otherApple))
            },
            account("account.other.unchecked", "Account [Pro is on another account, server not reached]") {
                $0.debugShow(.otherAccount(.unchecked))
            },
            DebugScreen("account.signin.other", "Sign in [to the account with Pro, email]") {
                ProDebugHost(.signedOut) { SignInSheet(reason: .otherAccount(Self.otherEmail), onDone: { _ in }) }
            },
            DebugScreen("account.signin.other.apple", "Sign in [to the account with Pro, Sign in with Apple]") {
                ProDebugHost(.signedOut) { SignInSheet(reason: .otherAccount(Self.otherApple), onDone: { _ in }) }
            },
            purchase("pro.buy.signin", "Paywall [this Apple Account has Pro, signed out]", .signedOut) {
                $0.debugShow(.signInNeeded)
            },
            purchase("pro.buy.nothing", "Paywall [nothing to restore]") { $0.debugShow(ending: .restoredNothing) },
            purchase("pro.buy.restorecancel", "Paywall [restore cancelled]") { $0.debugShow(ending: .restoreCancelled) },
            purchase("pro.buy.payment", "Paywall [renewal couldn't be charged]") { $0.debugShow(.paymentProblem) },
            purchase("pro.buy.welcome", "Paywall [bought on the way to a link]", .pro, reason: .duration(555), continues: true,
                     outcome: .purchased) { _ in },
            purchase("pro.buy.restored", "Paywall [restored]", .pro, outcome: .restored) { _ in },
            purchase("pro.buy.already", "Paywall [already yours]", .pro) {
                $0.debugShow(.subscribed, ending: .alreadyYours)
            },
            purchase("pro.buy.upgrade", "Paywall [monthly, can switch to yearly]", .pro) {
                $0.debugSetActive(CloudConfig.monthlyProductID, expiry: Date().addingTimeInterval(86_400 * 19))
            },
            purchase("pro.buy.ending", "Paywall [cancelled, ends at the end of the period]", .pro) {
                $0.debugShow(.subscribed, willRenew: false)
            },
            purchase("pro.buy.downgrade", "Paywall [changes to monthly at renewal]", .pro) {
                $0.debugShow(.subscribed, next: CloudConfig.monthlyProductID)
            },
        ]
    }

    private static let otherEmail = OtherAccount(email: "s•••y@example.com")
    private static let otherApple = OtherAccount(apple: true)

    /// Settings › Account, signed in on Free, with this Apple Account's state set once it is up.
    private static func account(_ id: String, _ title: String,
                                _ show: @escaping @MainActor (PurchaseService) -> Void) -> DebugScreen {
        DebugScreen(id, title, wait: 3.5) {
            ProDebugHost(.free, present: { show(PurchaseService.shared) }) {
                SettingsDebugHost(path: [.account])
            }
        }
    }

    private static func purchase(_ id: String, _ title: String, _ scenario: CloudFixtures.Scenario = .free,
                                 hasPrices: Bool = true, reason: PaywallReason = .settings, continues: Bool = false,
                                 outcome: PurchaseEnding = .none,
                                 _ show: @escaping @MainActor (PurchaseService) -> Void) -> DebugScreen {
        DebugScreen(id, title, wait: 3.5) {
            ProDebugHost(scenario, present: {
                let store = PurchaseService.shared
                if !hasPrices {
                    store.debugPlans = store.debugPlans?.map {
                        ProPlan(id: $0.id, period: $0.period, displayPrice: $0.displayPrice, trialDays: nil, perMonth: nil,
                                isPurchasable: false)
                    }
                }
                show(store)
            }) {
                NavigationStack {
                    PaywallView(reason: reason, outcome: outcome, continues: continues, onClose: {})
                }
            }
        }
    }
}
#endif
