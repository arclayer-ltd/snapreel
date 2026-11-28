import StoreKit
import XCTest
@testable import Snapreel

/// What the paywall shows for each state, and the sheets around it. No App Store.
@MainActor
final class PaywallTests: XCTestCase {
    private func stage(_ standing: PurchaseService.Standing = .none, _ ending: PurchaseEnding = .none, isPro: Bool = false,
                       serverIsPro: Bool = false, isSignedIn: Bool = true) -> PaywallView.Stage {
        PaywallView.stage(standing: standing, ending: ending, isPro: isPro, serverIsPro: serverIsPro, isSignedIn: isSignedIn)
    }

    func testEveryStateHasItsStage() {
        XCTAssertEqual(stage(), .plans)
        XCTAssertEqual(stage(.none, .cancelled), .plans)
        XCTAssertEqual(stage(.none, .pending), .plans)
        XCTAssertEqual(stage(.none, .failed("x")), .plans)
        XCTAssertEqual(stage(.none, .restoredNothing), .plans)
        XCTAssertEqual(stage(.paymentProblem), .plans)
        XCTAssertEqual(stage(.subscribed, .purchased, isPro: true, serverIsPro: true), .welcome)
        XCTAssertEqual(stage(.subscribed, .restored, isPro: true, serverIsPro: true), .welcome)
        XCTAssertEqual(stage(.subscribed, isPro: true, serverIsPro: true), .active)
        XCTAssertEqual(stage(.subscribed, .alreadyYours, isPro: true, serverIsPro: true), .active)
        XCTAssertEqual(stage(.none, .alreadyYours, isPro: true, serverIsPro: true), .active)
        XCTAssertEqual(stage(.confirming, .purchased, isPro: true), .confirming)
        XCTAssertEqual(stage(.confirming, isPro: true), .confirming)
        XCTAssertEqual(stage(.refused("x"), .purchased, isPro: true), .refused)
        XCTAssertEqual(stage(.signInNeeded, isSignedIn: false), .signInNeeded)
        XCTAssertEqual(stage(.otherAccount(OtherAccount(email: "h@x"))), .otherAccount(OtherAccount(email: "h@x")))
        XCTAssertEqual(stage(.otherAccount(.unchecked)), .otherAccount(.unchecked), "not reached: the card, not the plans")
        // Pro on the server from another Apple Account wins over this one's being somebody else's.
        XCTAssertEqual(stage(.otherAccount(OtherAccount(email: "h@x")), isPro: true, serverIsPro: true), .active)
    }

    /// "There is no other option if I forget which account has Pro" (the owner, 27 Nov 2026). Whatever the server says,
    /// or when it can't be reached, the card names the account (or says it couldn't check), and offers a sign-in to it.
    func testProOnAnotherAccountAlwaysSaysWhichAndHow() {
        let answers: [(hint: String?, signIn: String?)] = [
            ("a•••e@example.com", nil), ("a•••e@example.com", "email"), ("r•••s@icloud.com", "apple"),
            ("Sign in with Apple (Hide My Email)", nil), (nil, nil), (nil, "apple"),
        ]
        for answer in answers {
            let account = OtherAccount(hint: answer.hint, signIn: answer.signIn, canMove: true)
            let name = try? XCTUnwrap(account.name, "\(answer)")
            let text = OtherAccountCard.text(account, signedInAs: "you@example.com")
            XCTAssertTrue(text.contains(name ?? "?"), "\(answer): \(text)")
            XCTAssertTrue(text.contains("you@example.com"))
            XCTAssertFalse(text.contains("couldn't"), "\(answer)")
            XCTAssertNotEqual(OtherAccountCard.signInTitle(account), "Sign in to the other account", "\(answer)")
        }
        XCTAssertEqual(OtherAccount(hint: nil, signIn: nil, canMove: true).name, "your Sign in with Apple account")
        XCTAssertEqual(OtherAccountCard.signInTitle(OtherAccount(email: "a•••e@example.com")), "Sign in as a•••e@example.com")
        XCTAssertEqual(OtherAccountCard.signInTitle(OtherAccount(apple: true)), "Sign in with Apple")
        XCTAssertEqual(OtherAccountCard.signInTitle(OtherAccount(email: "r•••s@icloud.com", apple: true)), "Sign in with Apple")
        XCTAssertTrue(OtherAccountCard.moveMessage(OtherAccount(email: "a•••e@example.com")).contains("a•••e@example.com"))

        // Not reached: it says so, and that nothing needs buying again.
        XCTAssertNil(OtherAccount.unchecked.name)
        let offline = OtherAccountCard.text(.unchecked, signedInAs: nil)
        XCTAssertTrue(offline.contains("couldn't reach snapreel.video"))
        XCTAssertTrue(offline.contains("don't need to buy it again"))
        XCTAssertEqual(OtherAccountCard.signInTitle(.unchecked), "Sign in to the other account")

        // The sign-in sheet it opens says where to tap.
        XCTAssertTrue(SignInSheet.otherAccountSubtitle(OtherAccount(apple: true)).contains("Continue with Apple"))
        XCTAssertTrue(SignInSheet.otherAccountSubtitle(OtherAccount(email: "a•••e@example.com")).contains("a•••e@example.com"))

        // Settings › Account › Restore found it, on another account: not "nothing found".
        let restored = AccountView.restoreMessage(found: false, standing: .otherAccount(OtherAccount(email: "a•••e@example.com")))
        XCTAssertFalse(restored.contains("No subscription"))
        XCTAssertTrue(AccountView.restoreMessage(found: false, standing: .none).contains("No subscription"))
    }

    func testEmailAddressesThatCanGetACode() {
        XCTAssertTrue(SignInSheet.looksLikeEmail("maya@example.com"))
        XCTAssertTrue(SignInSheet.looksLikeEmail("a.b+c@mail.example.co.uk"))
        XCTAssertFalse(SignInSheet.looksLikeEmail(""))
        XCTAssertFalse(SignInSheet.looksLikeEmail("maya"))
        XCTAssertFalse(SignInSheet.looksLikeEmail("maya@example"))
        XCTAssertFalse(SignInSheet.looksLikeEmail("@example.com"))
        XCTAssertFalse(SignInSheet.looksLikeEmail("maya@@example.com"))
        XCTAssertFalse(SignInSheet.looksLikeEmail("maya@.example.com"))
        XCTAssertFalse(SignInSheet.looksLikeEmail("maya@example..com"))
        XCTAssertFalse(SignInSheet.looksLikeEmail("ma ya@example.com"))
        XCTAssertFalse(SignInSheet.looksLikeEmail(String(repeating: "a", count: 65) + "@example.com"))
        XCTAssertFalse(SignInSheet.looksLikeEmail("a@" + String(repeating: "b", count: 300) + ".com"),
                       "tester t26 got a 312-character address through")
    }

    func testServerFaultsSayWhatHappened() {
        let fault = CloudError.server(status: 500, message: "Something went wrong.").message
        XCTAssertFalse(fault.contains("Something went wrong"))
        XCTAssertTrue(fault.contains("500"))
        XCTAssertTrue(fault.contains("isn't your connection"))
        XCTAssertEqual(CloudError.server(status: 400, message: "Bad title.").message, "Bad title.")
        XCTAssertEqual(CloudError.server(status: 0, message: nil).message,
                       "snapreel.video didn't answer properly. Try again in a moment.")
    }

    func testARestoreThatDidntFinishSaysWhy() {
        XCTAssertNil(PurchaseService.restoreProblem(StoreKitError.userCancelled))
        XCTAssertTrue(PurchaseService.restoreProblem(StoreKitError.networkError(URLError(.notConnectedToInternet)))?
            .contains("offline") == true)
        XCTAssertFalse(PurchaseService.restoreProblem(StoreKitError.unknown)?.contains("connection") ?? true,
                       "not the connection's fault")
    }

    func testWhatTheServersAnswersMean() {
        func error(_ status: Int, _ code: String?, hint: String? = nil, canMove: Bool? = nil,
                   signIn: String? = nil) -> PurchaseServerError {
            LivePurchaseBackend.error(status: status, code: code, message: "m", hint: hint, canMove: canMove, signIn: signIn)
        }
        XCTAssertEqual(error(401, "unauthorized"), .signedOut)
        XCTAssertEqual(error(403, "other_account", hint: "a•••e@example.com", canMove: true),
                       .otherAccount(OtherAccount(email: "a•••e@example.com")))
        // The live server (27 Nov 2026) sends no `signIn`: no address means Sign in with Apple, with or without Hide My Email.
        XCTAssertEqual(error(403, "other_account", canMove: true), .otherAccount(OtherAccount(apple: true)))
        XCTAssertEqual(error(403, "other_account", hint: "Sign in with Apple (Hide My Email)", canMove: true),
                       .otherAccount(OtherAccount(apple: true)))
        XCTAssertEqual(error(403, "other_account", hint: "r•••s@icloud.com", canMove: true, signIn: "apple"),
                       .otherAccount(OtherAccount(email: "r•••s@icloud.com", apple: true)))
        XCTAssertEqual(error(403, "other_account", hint: "a•••e@example.com", canMove: false, signIn: "email"),
                       .otherAccount(OtherAccount(email: "a•••e@example.com", canMove: false)))
        // A server that doesn't say is asked when the person wants to move it; it keeps its own rules.
        XCTAssertEqual(error(403, "other_account", hint: "a•••e@example.com"), .otherAccount(OtherAccount(email: "a•••e@example.com")))
        XCTAssertEqual(error(409, "already_pro"), .alreadyPro("m"))
        XCTAssertEqual(error(400, "invalid_signature"), .refused("m"))
        // Anything unclear is tried again.
        for status in [0, 400, 403, 404, 408, 413, 429, 500, 502, 503, 504] {
            XCTAssertEqual(error(status, nil), .unavailable, "\(status)")
        }
    }

    // MARK: - Sheets

    private func topSheets() -> [UIViewController] {
        var found: [UIViewController] = []
        var top = ShareSheetPresenter.keyWindow?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed {
            if next is ProHostingController { found.append(next) }
            top = next
        }
        return found
    }

    private func wait(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private func waitFor(_ seconds: Double = 8, _ condition: @MainActor () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            await wait(0.1)
        }
        return condition()
    }

    private func closeAll() async {
        ShareSheetPresenter.keyWindow?.rootViewController?.dismiss(animated: false)
        _ = await waitFor { self.topSheets().isEmpty }
        await wait(0.5)
    }

    /// A double tap on "Try 1 week free" while signed out put up two sign-in sheets.
    func testADoubleTapShowsOneSignInSheet() async throws {
        try XCTSkipIf(AuthService.shared.isSignedIn)
        await closeAll()
        var answers: [Bool] = []
        ProPresenter.signIn(reason: .subscribe) { answers.append($0) }
        ProPresenter.signIn(reason: .subscribe) { answers.append($0) }
        let up = await waitFor { self.topSheets().count == 1 }
        XCTAssertTrue(up)
        await wait(2)
        XCTAssertEqual(topSheets().count, 1)
        topSheets().first?.dismiss(animated: true)
        let answered = await waitFor { answers.count == 1 }
        XCTAssertTrue(answered)
        await wait(1)
        XCTAssertEqual(answers, [false], "answered once, when the sheet had gone")
        XCTAssertTrue(topSheets().isEmpty)
        await closeAll()
    }

    func testThePaywallOpensOnceAndOpensAgain() async throws {
        await closeAll()
        ProPresenter.paywall(.settings)
        ProPresenter.paywall(.links)
        let up = await waitFor { self.topSheets().count == 1 }
        XCTAssertTrue(up)
        await wait(2)
        XCTAssertEqual(topSheets().count, 1)
        topSheets().first?.dismiss(animated: true)
        let gone = await waitFor { self.topSheets().isEmpty }
        XCTAssertTrue(gone)
        ProPresenter.paywall(.settings)
        let again = await waitFor { self.topSheets().count == 1 }
        XCTAssertTrue(again, "closing it doesn't stop the next")
        await closeAll()
    }

    /// Sign-in over the paywall: its completion runs on a still screen, with only the paywall left.
    func testSignInOverThePaywallLeavesThePaywall() async throws {
        try XCTSkipIf(AuthService.shared.isSignedIn)
        await closeAll()
        ProPresenter.paywall(.settings)
        let paywall = await waitFor { self.topSheets().count == 1 }
        XCTAssertTrue(paywall)
        await wait(1)
        var sheetsAtCompletion: Int?
        var still = false
        ProPresenter.signIn(reason: .subscribe) { _ in
            sheetsAtCompletion = self.topSheets().count
            let top = ShareSheetPresenter.topViewController()
            still = top?.transitionCoordinator == nil && top?.isBeingDismissed == false
        }
        let both = await waitFor { self.topSheets().count == 2 }
        XCTAssertTrue(both)
        await wait(1)
        topSheets().last?.dismiss(animated: true)
        let done = await waitFor { sheetsAtCompletion != nil }
        XCTAssertTrue(done)
        XCTAssertEqual(sheetsAtCompletion, 1)
        XCTAssertTrue(still, "nothing is still going away when Apple's sheet comes up")
        await closeAll()
    }
}
