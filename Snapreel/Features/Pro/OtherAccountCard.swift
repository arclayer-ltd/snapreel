import SwiftUI

/// "Pro is on another account": this Apple Account pays for Snapreel Pro, but on a different Snapreel
/// account from the one signed in. Wherever it shows (the paywall, after buying or restoring, and
/// Settings › Account) the person gets the same three things: which account has it, a button that signs
/// in to that account, and a button that moves Pro here. Moving is safe: only the Apple Account that pays
/// can present the subscription's signed transaction, and the server keeps its own rules for it.
struct OtherAccountCard: View {
    let account: OtherAccount
    /// What came of the last try (a move that didn't go through), in words.
    var problem: String?

    @ObservedObject private var store = PurchaseService.shared
    @ObservedObject private var auth = AuthService.shared
    @State private var asksAboutMoving = false
    @State private var asksAboutSwitching = false
    @State private var isChecking = false

    init(account: OtherAccount, problem: String? = nil) {
        self.account = account
        self.problem = problem
    }

    private var isBusy: Bool { store.activity != nil || store.isMoving || isChecking }

    var body: some View {
        VStack(spacing: Space.s) {
            ZStack {
                Circle().fill(Color.srRedSoft)
                Image(systemName: "person.2.fill")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(Color.srRed)
            }
            .frame(width: 64, height: 64)
            .accessibilityHidden(true)
            Text("Pro is on another account")
                .font(.srTitle)
                .foregroundStyle(Color.srText)
                .multilineTextAlignment(.center)
            Text(Self.text(account, signedInAs: auth.email))
                .font(.srSubheadline)
                .foregroundStyle(Color.srTextSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: Space.s) {
                if let problem {
                    Label(problem, systemImage: "exclamationmark.circle.fill")
                        .font(.srFootnote)
                        .foregroundStyle(Color.srRedText)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Space.s)
                        .background(RoundedRectangle(cornerRadius: Radius.m, style: .continuous).fill(Color.srRedSoft))
                }
                if !account.checked {
                    Button {
                        checkAgain()
                    } label: {
                        HStack(spacing: Space.xs) {
                            if isChecking { ProgressView().tint(.white) }
                            Text(isChecking ? "Checking…" : "Try again")
                        }
                    }
                    .buttonStyle(.srPrimary)
                    .disabled(isBusy)
                }
                if account.checked {
                    Button(Self.signInTitle(account)) { asksAboutSwitching = true }
                        .buttonStyle(.srPrimary)
                        .disabled(isBusy)
                } else {
                    Button(Self.signInTitle(account)) { asksAboutSwitching = true }
                        .buttonStyle(.srSecondary)
                        .disabled(isBusy)
                }
                Button {
                    asksAboutMoving = true
                } label: {
                    HStack(spacing: Space.xs) {
                        if store.isMoving { ProgressView() }
                        Text(store.isMoving ? "Moving…" : "Use Pro on this account instead")
                    }
                }
                .buttonStyle(.srSecondary)
                .disabled(isBusy)
            }
            .padding(.top, Space.xs)
        }
        .padding(Space.l)
        .frame(maxWidth: .infinity)
        .srCard()
        .confirmationDialog("Move Snapreel Pro to this account?", isPresented: $asksAboutMoving, titleVisibility: .visible) {
            Button("Move Pro here") { Task { @MainActor in await store.moveHere() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(Self.moveMessage(account))
        }
        .confirmationDialog(Self.switchTitle(account), isPresented: $asksAboutSwitching, titleVisibility: .visible) {
            Button("Sign out and switch") { ProPresenter.switchAccount(to: account) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You'll sign out of \(auth.email ?? "this account") first. Your recordings stay on this iPhone, and links already shared keep working. Uploads that haven't finished stop.")
        }
    }

    private func checkAgain() {
        isChecking = true
        Task { @MainActor in
            await store.confirmNow()
            isChecking = false
        }
    }

    // MARK: Words

    /// Which account has it, and that nothing needs buying again.
    static func text(_ account: OtherAccount, signedInAs email: String?) -> String {
        let here = email.map { " You're signed in as \($0)." } ?? ""
        guard let name = account.name else {
            return "This Apple Account already pays for Snapreel Pro on another Snapreel account. Snapreel couldn't reach snapreel.video to check which one.\(here) You don't need to buy it again."
        }
        let apple = account.apple && account.email != nil ? " That account uses Sign in with Apple." : ""
        return "This Apple Account already pays for Snapreel Pro on \(name).\(apple)\(here) You don't need to buy it again."
    }

    /// One tap to the account that has it.
    static func signInTitle(_ account: OtherAccount) -> String {
        if account.checked, account.apple { return "Sign in with Apple" }
        if let email = account.email { return "Sign in as \(email)" }
        return "Sign in to the other account"
    }

    static func switchTitle(_ account: OtherAccount) -> String {
        if let email = account.email { return "Sign in as \(email)?" }
        return account.name == nil ? "Sign in to the other account?" : "Sign in with Apple instead?"
    }

    static func moveMessage(_ account: OtherAccount) -> String {
        let from = account.name.map { "Pro switches off on \($0)" } ?? "Pro switches off on the other account"
        return "\(from), and its links go back to the Free limits. Your Apple subscription stays the same, and you aren't charged."
    }
}
