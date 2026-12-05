import SwiftUI

// Small pieces shared by the Snapreel Pro screens: the PRO badge, the "Shared · 12 views"
// badge, the upsell card and the link-state line.

/// "PRO" in a small red capsule.
struct ProBadge: View {
    var compact = false

    var body: some View {
        Text("PRO")
            .font(.system(size: compact ? 9 : 11, weight: .heavy, design: .rounded))
            .kerning(0.6)
            .foregroundStyle(Color.white)
            .padding(.horizontal, compact ? 5 : 7)
            .padding(.vertical, compact ? 2 : 3)
            .background(Capsule().fill(LinearGradient(colors: [Color.srRedGlow, Color.srRedDeep],
                                                      startPoint: .topLeading, endPoint: .bottomTrailing)))
            .accessibilityLabel("Snapreel Pro")
    }
}

/// The red app mark on a soft tile, for sheet headers.
struct ProMark: View {
    var size: CGFloat = 56

    var body: some View {
        Image("BrandMark")
            .resizable()
            .scaledToFit()
            .frame(width: size * 0.62, height: size * 0.62)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(Color.srInk))
            .overlay(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
            .shadow(color: Color.srRed.opacity(0.28), radius: 14, y: 6)
            .accessibilityHidden(true)
    }
}

/// "Shared · 12 views" on cards and in the player, or the upload's progress while it runs.
struct SharedBadge: View {
    let link: CloudLink
    let state: LinkState
    /// On the recorder and player (stage colours).
    var onStage = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .bold))
            Text(verbatim: label)
                .lineLimit(1)
        }
        .font(.srCaption)
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(background))
        .accessibilityElement(children: .combine)
    }

    private var label: String {
        switch state {
        case .creating: return "Making link"
        case .preparing: return "Uploading"
        case .uploading(let value): return "Uploading \(UploadText.percent(value))"
        case .waitingForNetwork(let value): return "Waiting · \(UploadText.percent(value))"
        case .finishing: return "Finishing upload"
        case .failed: return "Upload stopped"
        case .ready, .notShared: return link.sharedLabel
        }
    }

    private var icon: String {
        switch state {
        case .failed: return "exclamationmark.triangle.fill"
        case .waitingForNetwork: return "wifi.slash"
        case .uploading, .creating, .preparing, .finishing: return "arrow.up.circle.fill"
        case .ready, .notShared: return "link"
        }
    }

    private var tint: Color {
        if case .failed = state { return onStage ? .srStageRed : .srRedText }
        return onStage ? .srStageRed : .srRedText
    }

    private var background: Color {
        onStage ? Color.srRed.opacity(0.14) : Color.srRedSoft
    }
}

/// A soft card that explains a Pro feature, with "See Snapreel Pro".
struct ProUpsellCard: View {
    let title: String
    let message: String
    var onStage = false
    let action: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.xs) {
                ProBadge()
                Text(title)
                    .font(.srHeadline)
                    .foregroundStyle(onStage ? Color.srStageText : Color.srText)
            }
            Text(message)
                .font(.srSubheadline)
                .foregroundStyle(onStage ? Color.srStageTextSecondary : Color.srTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                Haptics.tap()
                action()
            } label: {
                Text("See Snapreel Pro")
            }
            .buttonStyle(.srPrimaryCompact)
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Radius.l, style: .continuous)
                .fill(LinearGradient(colors: [Color.srRed.opacity(0.14), Color.srRed.opacity(0.04)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
        )
        .overlay(RoundedRectangle(cornerRadius: Radius.l, style: .continuous)
            .strokeBorder(Color.srRed.opacity(0.22), lineWidth: 1))
    }
}

/// A progress bar in brand red.
struct LinkProgressBar: View {
    let fraction: Double
    var onStage = false
    var label = "Upload progress"
    /// Read out instead of a percentage ("3 of 25").
    var valueText: String? = nil
    /// Off in the share-link sheet: there a stalled animation left the bar half full under "100%" (build 203).
    var animated = true

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(onStage ? Color.srStageText.opacity(0.12) : Color.srFill)
                Capsule().fill(Color.srRed)
                    .frame(width: max(8, proxy.size.width * CGFloat(min(1, max(0, fraction)))))
            }
        }
        .frame(height: 6)
        .animation(animated ? Motion.standard : nil, value: fraction)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(valueText ?? "\(UploadText.percentNumber(fraction)) percent")
    }
}

/// What an upload's numbers say, the same in the share-link sheet and the uploads list.
enum UploadText {
    /// While the link is being made. After a few seconds it says it is still trying: on a bad connection the request
    /// goes again by itself (`TransportRetry`), and a bare spinner for 10 s looks stuck.
    static func creating(since: Date?, now: Date) -> String {
        guard let since, now.timeIntervalSince(since) >= 5 else { return "Asking snapreel.video for a link…" }
        return "Still trying to reach snapreel.video. The connection is slow…"
    }

    /// "Uploading 42%": one number from Copy link to Ready, while the web copy is made and while it is sent. It is the
    /// bar's number (`fraction`) and the bytes' under it (sent ÷ everything to send: poster, preview and video), and it
    /// never says 100% before the link is ready (owner, build 203: "Preparing" went to 100%, then "Uploading" did too).
    static func title(_ progress: UploadProgress?) -> String {
        guard let progress, let fraction = fraction(progress) else { return "Uploading" }
        if progress.isPaused { return "Paused at \(percent(fraction))" }
        return "Uploading \(percent(fraction))"
    }

    /// The bar: nil (a spinner) until there is a size to measure against.
    static func fraction(_ progress: UploadProgress?) -> Double? {
        guard let progress, progress.totalBytes > 0 else { return nil }
        return progress.fraction
    }

    /// "12 MB of about 73 MB sent · About 3 min left". "About" while the web copy is still being made; the time left is
    /// the longer of making it and sending it.
    static func detail(_ progress: UploadProgress?) -> String? {
        guard let progress else { return nil }
        var parts: [String] = []
        if progress.sentBytes > 0, progress.totalBytes > 0 { parts.append(progress.bytesLabel + " sent") }
        if !progress.isPaused, let seconds = progress.overallSecondsLeft { parts.append(UploadProgress.timeLeft(seconds)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func waitingDetail(_ progress: UploadProgress?) -> String? {
        guard let progress, progress.totalBytes > 0 else { return nil }
        return progress.bytesLabel + " sent"
    }

    /// "Can't reach snapreel.video": what went wrong while Snapreel waits to try again.
    static func retryTitle(_ retry: UploadRetry) -> String {
        switch retry.reason {
        case .unreachable: return "Can't reach snapreel.video"
        case .serverTrouble: return "snapreel.video isn't answering properly"
        }
    }

    /// "Trying again in 30 s. Check your connection; what is sent is kept."
    static func retryDetail(_ retry: UploadRetry, now: Date) -> String {
        var when = "Trying again now"
        if let at = retry.at {
            let seconds = Int(at.timeIntervalSince(now).rounded(.up))
            if seconds >= 60 {
                when = "Trying again in \(Int((Double(seconds) / 60).rounded(.up))) min"
            } else if seconds >= 1 {
                when = "Trying again in \(seconds) s"
            }
        }
        switch retry.reason {
        case .unreachable: return "\(when). Check your connection; what is sent is kept."
        case .serverTrouble: return "\(when) by itself. What is sent is kept."
        }
    }

    /// Under every stopped upload: the recording is safe, and what to do.
    static let failureHelp = "Your recording is safe on this iPhone. If the upload keeps stopping, write to support@snapreel.video."

    /// Whole percent, rounded down: 99.6% is not yet 100%.
    static func percent(_ value: Double) -> String { "\(percentNumber(value))%" }

    static func percentNumber(_ value: Double) -> Int { Int((min(1, max(0, value)) * 100).rounded(.down)) }
}

/// Text helpers for the Pro screens.
enum ProText {
    /// "12 views", "1 view".
    static func views(_ count: Int) -> String { count == 1 ? "1 view" : "\(count) views" }
    static func viewers(_ count: Int) -> String { count == 1 ? "1 viewer" : "\(count) viewers" }
    static func comments(_ count: Int) -> String { count == 1 ? "1 comment" : "\(count) comments" }

    /// 🇬🇧 from "GB".
    static func flag(_ code: String?) -> String {
        guard let code, code.count == 2 else { return "🌐" }
        let base: UInt32 = 127_397
        return code.uppercased().unicodeScalars.compactMap { UnicodeScalar(base + $0.value) }
            .map(String.init).joined()
    }

    /// "United Kingdom" from "GB".
    static func country(_ code: String?) -> String {
        guard let code else { return "Somewhere" }
        return Locale.current.localizedString(forRegionCode: code) ?? code
    }

    /// "Mar 2027" style date for renewals: "20 November 2027".
    static func longDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.setLocalizedDateFormatFromTemplate("d MMMM yyyy")
        return formatter.string(from: date)
    }
}
