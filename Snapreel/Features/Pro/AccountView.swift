import SwiftUI

/// Settings › Account: who you're signed in as, your plan, your links, Manage subscription,
/// Sign out and Delete account. Signed out, it explains what an account is for.
struct AccountView: View {
    var initiallyDeleting: DeleteAccountSheet.Step? = nil

    @EnvironmentObject private var library: Library
    @ObservedObject private var auth = AuthService.shared
    @ObservedObject private var store = PurchaseService.shared
    @State private var confirmsSignOut = false
    @State private var deleteStep: DeleteAccountSheet.Step?
    @State private var restoreMessage: String?
    @State private var isRestoring = false
    @State private var isOpeningDashboard = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                if auth.isSignedIn {
                    profileCard
                    planCard
                    if let other = otherAccount {
                        OtherAccountCard(account: other, problem: moveProblem)
                    }
                    linksGroup
                    subscriptionGroup
                    accountGroup
                } else {
                    if let ended = auth.ended { endedNotice(ended) }
                    signedOutCard
                }
            }
            .padding(.horizontal, Space.gutter)
            .padding(.top, Space.s)
            .padding(.bottom, Space.xxl)
        }
        // Sign out can sit at the bottom edge; a tap there is a tap, not the start of the home gesture.
        .defersSystemGestures(on: .bottom)
        .background(Color.srCanvas.ignoresSafeArea())
        .navigationTitle("Account")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Sign out of Snapreel?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) {
                Task { await auth.signOut() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(signOutMessage)
        }
        .sheet(item: $deleteStep) { step in
            DeleteAccountSheet(initialStep: step, onClose: { deleteStep = nil })
                .environmentObject(library)
        }
        .onAppear {
            if let initiallyDeleting, deleteStep == nil { deleteStep = initiallyDeleting }
        }
        .task {
            await auth.refreshMe()
            await store.refreshEntitlements()
        }
    }

    /// Says so when an upload is still going: it waits until this account signs in again.
    private var signOutMessage: String {
        let base = "Your recordings stay on this iPhone and your links keep working. Sign in again to see their views and comments."
        let going = Uploader.shared.jobs.values.filter(\.isActive).count
        guard going > 0 else { return base }
        let uploads = going == 1 ? "1 upload is still going. It stops" : "\(going) uploads are still going. They stop"
        return "\(uploads) now and carry on when you sign in again with this account. " + base
    }

    // MARK: Signed out

    /// Says why Snapreel signed out by itself: the server said the sign-in or the account no longer exists.
    private func endedNotice(_ end: SessionEnd) -> some View {
        HStack(alignment: .top, spacing: Space.s) {
            Image(systemName: "person.crop.circle.badge.exclamationmark")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Color.srRedText)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("You've been signed out")
                    .font(.srHeadline)
                    .foregroundStyle(Color.srText)
                Text(end == .accountGone
                     ? "That account no longer exists on snapreel.video. Your recordings are still on this iPhone."
                     : "Your sign-in ended on snapreel.video, for example because the account was deleted or signed out everywhere. Your recordings are still on this iPhone.")
                    .font(.srSubheadline)
                    .foregroundStyle(Color.srTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .srCard()
        .accessibilityElement(children: .combine)
    }

    private var signedOutCard: some View {
        VStack(spacing: Space.m) {
            ProMark(size: 64)
            Text("Share recordings as links")
                .font(.srTitle)
                .foregroundStyle(Color.srText)
                .multilineTextAlignment(.center)
            Text("With a free account, Copy link uploads a recording to snapreel.video so anyone can watch it in a browser. You'll see who watched and what they said. Everything else in Snapreel works without an account.")
                .font(.srSubheadline)
                .foregroundStyle(Color.srTextSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("Sign in or create an account") {
                ProPresenter.signIn(reason: .account)
            }
            .buttonStyle(.srPrimary)
            Button("See Snapreel Pro") { ProPresenter.paywall(.settings) }
                .buttonStyle(.srTertiary)
        }
        .padding(Space.l)
        .frame(maxWidth: .infinity)
        .srCard()
    }

    // MARK: Signed in

    private var profileCard: some View {
        HStack(spacing: Space.m) {
            AccountAvatar(name: auth.displayName, size: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(auth.displayName)
                    .font(.srTitle3)
                    .foregroundStyle(Color.srText)
                    .lineLimit(1)
                if let email = auth.email {
                    Text(verbatim: email)
                        .font(.srSubheadline)
                        .foregroundStyle(Color.srTextSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(Space.m)
        .srCard()
        .accessibilityElement(children: .combine)
    }

    private var planCard: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.xs) {
                Text(auth.isPro ? "Snapreel Pro" : "Free plan")
                    .font(.srHeadline)
                    .foregroundStyle(Color.srText)
                if auth.isPro { ProBadge() }
                Spacer()
            }
            if auth.isPro {
                Text(proDetail)
                    .font(.srSubheadline)
                    .foregroundStyle(Color.srTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                let used = auth.me?.usage.activeLinks ?? library.links.count
                let limit = auth.me?.usage.linkLimit ?? CloudConfig.freeLinkLimit
                Text("\(used) of \(limit) links · videos up to 5 minutes · 720p")
                    .font(.srSubheadline)
                    .foregroundStyle(Color.srTextSecondary)
                LinkProgressBar(fraction: Double(used) / Double(max(1, limit)), label: "Links used",
                                valueText: "\(used) of \(limit)")
                Button("Get Snapreel Pro") { ProPresenter.paywall(.settings) }
                    .buttonStyle(.srPrimaryCompact)
                    .padding(.top, Space.xxs)
            }
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .srCard()
    }

    private var proDetail: String {
        let product = store.activeProductID ?? auth.me?.plan.productId
        let name = product == CloudConfig.monthlyProductID ? "Monthly" : "Yearly"
        var line = "\(name) · unlimited links up to 2 hours · 1080p"
        if let expiry = store.activeExpiry ?? auth.me?.plan.expiresAt {
            line += "\n\(store.willRenew == false ? "Ends" : "Renews") on \(ProText.longDate(expiry))"
        }
        return line
    }

    private var linksGroup: some View {
        SettingsGroup(title: "Your links") {
            SettingsLinkRow(page: .sharedLinks, systemImage: "link", title: "Shared links",
                            value: library.links.isEmpty ? "None" : "\(library.links.count)")
            SettingsDivider()
            SettingsActionRow(systemImage: "safari.fill",
                              title: isOpeningDashboard ? "Opening the web dashboard…" : "Open the web dashboard") {
                openDashboard()
            }
        }
    }

    private var subscriptionGroup: some View {
        SettingsGroup(title: "Subscription", footnote: restoreMessage) {
            SettingsActionRow(systemImage: "creditcard.fill", title: "Manage subscription") {
                store.manageSubscriptions()
            }
            SettingsDivider()
            SettingsActionRow(systemImage: "arrow.clockwise", title: isRestoring ? "Restoring…" : "Restore purchases") {
                restore()
            }
        }
    }

    private var accountGroup: some View {
        SettingsGroup(footnote: "Deleting your account removes your links and everything on snapreel.video. Recordings on this iPhone stay.") {
            SettingsActionRow(systemImage: "rectangle.portrait.and.arrow.right", title: "Sign out") {
                confirmsSignOut = true
            }
            SettingsDivider()
            Button {
                Haptics.warning()
                deleteStep = .confirm
            } label: {
                ListRow(systemImage: "trash.fill", title: "Delete account", showsChevron: false, titleColor: .srRedText)
                    .padding(.horizontal, Space.m)
                    .padding(.vertical, 3)
            }
            .buttonStyle(SettingsRowStyle())
        }
    }

    private func openDashboard() {
        guard !isOpeningDashboard else { return }
        isOpeningDashboard = true
        Task { @MainActor in
            let url = await Self.dashboardLink()
            isOpeningDashboard = false
            ShareLinks.openInSafari(url)
        }
    }

    /// The dashboard signed in, through a one-time link from snapreel.video. Plain `/app` (which asks to sign in) when
    /// the link doesn't come within a few seconds, or isn't snapreel.video's.
    static func dashboardLink(within seconds: Double = 6) async -> URL {
        let link = Task { try? await APIClient.shared.webSignInLink() }
        let timer = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            link.cancel()
        }
        defer { timer.cancel() }
        guard let url = await link.value, url.scheme == "https", url.host == CloudConfig.siteURL.host else {
            return CloudConfig.dashboardURL
        }
        return url
    }

    private func restore() {
        guard !isRestoring else { return }
        isRestoring = true
        Task { @MainActor in
            do {
                let found = try await store.restore()
                restoreMessage = Self.restoreMessage(found: found || auth.me?.isPro == true, standing: store.standing)
            } catch {
                restoreMessage = PurchaseService.restoreProblem(error) ?? "Restore was cancelled, so nothing changed."
            }
            isRestoring = false
        }
    }

    /// This Apple Account's Pro, when it is on a different Snapreel account and this one isn't on Pro some other way.
    private var otherAccount: OtherAccount? {
        guard auth.me?.isPro != true, case .otherAccount(let other) = store.standing else { return nil }
        return other
    }

    private var moveProblem: String? {
        if case .failed(let message) = store.ending { return message }
        return nil
    }

    /// What Restore found. A subscription on another Snapreel account is found too: the card above says whose.
    static func restoreMessage(found: Bool, standing: PurchaseService.Standing) -> String {
        if found { return "Snapreel Pro was restored." }
        switch standing {
        case .otherAccount: return "Found it, on another Snapreel account. Sign in to that account or move Pro here, above."
        case .confirming: return "Found it. Snapreel is switching Pro on and keeps trying by itself."
        case .refused: return "Found it, but snapreel.video couldn't confirm it. Update Snapreel and try again."
        case .paymentProblem: return "Apple couldn't charge your last renewal, so Pro is off. Update your payment details with Apple."
        case .none, .subscribed, .signInNeeded: return "No subscription was found for this Apple Account."
        }
    }
}

/// Initials on brand red.
struct AccountAvatar: View {
    let name: String
    var size: CGFloat = 40

    var body: some View {
        Text(initials)
            .font(.system(size: size * 0.38, weight: .bold, design: .rounded))
            .foregroundStyle(Color.white)
            .frame(width: size, height: size)
            .background(Circle().fill(LinearGradient(colors: [Color.srRedGlow, Color.srRedDeep],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing)))
            .accessibilityHidden(true)
    }

    private var initials: String {
        let words = name.split(separator: " ").prefix(2)
        let letters = words.compactMap(\.first).map { String($0).uppercased() }.joined()
        return letters.isEmpty ? "S" : letters
    }
}

// MARK: - Delete account

/// Says exactly what deleting the account removes and what stays, how to cancel the App Store
/// subscription (deleting the account doesn't), then deletes with a tick and a tap.
struct DeleteAccountSheet: View {
    enum Step: String, Identifiable {
        case confirm
        case deleting
        case done
        /// The sign-in had already ended (often because the account was deleted elsewhere): signed out here.
        case ended
        case failed

        var id: String { rawValue }
    }

    let onClose: @MainActor () -> Void

    @EnvironmentObject private var library: Library
    @ObservedObject private var auth = AuthService.shared
    @State private var step: Step
    @State private var understood: Bool
    @State private var failure: String?

    init(initialStep: Step = .confirm, onClose: @escaping @MainActor () -> Void) {
        self.onClose = onClose
        _step = State(initialValue: initialStep)
        _understood = State(initialValue: initialStep != .confirm)
    }

    var body: some View {
        ZStack {
            Color.srCanvas.ignoresSafeArea()
            switch step {
            case .confirm, .failed: confirm
            case .deleting: deleting
            case .done: done
            case .ended: ended
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(step == .deleting ? .hidden : .visible)
        .interactiveDismissDisabled(step == .deleting)
    }

    private var linkCount: Int { library.links.count }

    private var confirm: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.l) {
                VStack(spacing: Space.s) {
                    ZStack {
                        Circle().fill(Color.srRedSoft)
                        Image(systemName: "person.crop.circle.badge.xmark")
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(Color.srRed)
                    }
                    .frame(width: 72, height: 72)
                    Text("Delete your account?")
                        .font(.srDisplay)
                        .foregroundStyle(Color.srText)
                    Text("This can't be undone. Snapreel deletes everything below straight away.")
                        .font(.srSubheadline)
                        .foregroundStyle(Color.srTextSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 0) {
                    sectionTitle("Deleted from snapreel.video")
                    item("link", linkCount == 1
                         ? "Your share link stops working, and its video is deleted"
                         : "Your \(linkCount == 0 ? "" : "\(linkCount) ")share links stop working, and their videos are deleted")
                    item("text.bubble", "Every view, comment and reaction on them, and your block list")
                    item("person.text.rectangle", "Your profile, email address and sign-in. If you used Sign in with Apple, Snapreel's access to it is revoked")
                    item("bell.slash", "Alerts about viewers and comments on this iPhone", isLast: true)
                }
                .srCard()

                VStack(alignment: .leading, spacing: 0) {
                    sectionTitle("Stays on this iPhone")
                    item("iphone", "Your recordings, notes, reactions and transcripts. Delete them in Settings › Storage if you want.",
                         tint: .srTextSecondary, isLast: true)
                }
                .srCard()

                VStack(alignment: .leading, spacing: Space.s) {
                    Label("Your subscription isn't cancelled", systemImage: "creditcard.fill")
                        .font(.srHeadline)
                        .foregroundStyle(Color.srText)
                    Text("Apple bills Snapreel Pro, so deleting your account doesn't stop it. Cancel it in the Settings app › your name › Subscriptions › Snapreel, or with the button below, before you delete.")
                        .font(.srSubheadline)
                        .foregroundStyle(Color.srTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Manage subscription") { PurchaseService.shared.manageSubscriptions() }
                        .buttonStyle(.srSecondaryCompact)
                }
                .padding(Space.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Radius.l, style: .continuous).fill(Color.srRedSoft))

                if let failure {
                    Label(failure, systemImage: "exclamationmark.circle.fill")
                        .font(.srSubheadline)
                        .foregroundStyle(Color.srRedText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button {
                    Haptics.selection()
                    understood.toggle()
                } label: {
                    HStack(alignment: .top, spacing: Space.s) {
                        Image(systemName: understood ? "checkmark.square.fill" : "square")
                            .font(.system(size: 22))
                            .foregroundStyle(understood ? Color.srRed : Color.srTextTertiary)
                        Text("I understand my account and links are deleted for good")
                            .font(.srSubheadline)
                            .foregroundStyle(Color.srText)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(understood ? .isSelected : [])

                VStack(spacing: Space.s) {
                    Button("Delete account") { delete() }
                        .buttonStyle(.srPrimary)
                        .disabled(!understood)
                    Button("Keep my account") { onClose() }
                        .buttonStyle(.srSecondary)
                }
            }
            .padding(.horizontal, Space.gutter)
            .padding(.top, Space.xl)
            .padding(.bottom, Space.xxl)
        }
    }

    private var deleting: some View {
        VStack(spacing: Space.m) {
            ProgressView()
                .controlSize(.large)
            Text("Deleting your account…")
                .font(.srHeadline)
                .foregroundStyle(Color.srText)
            Text("Removing your links and everything on snapreel.video.")
                .font(.srSubheadline)
                .foregroundStyle(Color.srTextSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(Space.xxl)
    }

    private var done: some View {
        finished(title: "Account deleted",
                 text: "Your links and everything on snapreel.video are gone. Your recordings are still here, and you can keep using Snapreel without an account.")
    }

    private var ended: some View {
        finished(title: "You're signed out",
                 text: "This account's sign-in had already ended on snapreel.video, most often because the account was already deleted. Snapreel signed you out and removed its links from this iPhone. Your recordings are still here. If the account still exists, sign in to it and delete it again.")
    }

    private func finished(title: String, text: String) -> some View {
        VStack(spacing: Space.m) {
            ZStack {
                Circle().fill(Color.srRedSoft)
                Image(systemName: "checkmark")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(Color.srRed)
            }
            .frame(width: 72, height: 72)
            Text(title)
                .font(.srDisplay)
                .foregroundStyle(Color.srText)
                .multilineTextAlignment(.center)
            Text(text)
                .font(.srSubheadline)
                .foregroundStyle(Color.srTextSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("Done") { onClose() }
                .buttonStyle(.srPrimary)
                .padding(.top, Space.s)
        }
        .padding(.horizontal, Space.gutter)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.srCaption)
            .kerning(0.6)
            .foregroundStyle(Color.srTextTertiary)
            .padding(.horizontal, Space.m)
            .padding(.top, Space.m)
            .padding(.bottom, Space.xxs)
    }

    private func item(_ systemImage: String, _ text: String, tint: Color = .srRedText, isLast: Bool = false) -> some View {
        HStack(alignment: .top, spacing: Space.s) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 24)
            Text(text)
                .font(.srSubheadline)
                .foregroundStyle(Color.srText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.xs)
        .padding(.bottom, isLast ? Space.s : 0)
    }

    private func delete() {
        // A second tap of a double tap: the first is already deleting.
        guard step == .confirm || step == .failed, understood else { return }
        failure = nil
        withAnimation(Motion.standard) { step = .deleting }
        Task { @MainActor in
            do {
                // An account or sign-in that is already gone finishes too: this iPhone is signed out either way.
                let outcome = try await auth.deleteAccount()
                Haptics.success()
                withAnimation(Motion.standard) { step = outcome == .deleted ? .done : .ended }
            } catch {
                let reason = (error as? CloudError)?.message ?? CloudError.offline.message
                failure = "Your account wasn't deleted. \(reason)"
                withAnimation(Motion.standard) { step = .failed }
            }
        }
    }
}
