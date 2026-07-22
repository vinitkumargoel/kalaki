import SwiftUI

// MARK: - Inline spinner (STATE-2)

/// Small determinate-looking arc that spins while a row connects.
///
/// A stock `ProgressView` is drawn by AppKit and comes out as a placeholder glyph in the
/// snapshot harness's `ImageRenderer` pass, so the connecting state would be unverifiable. This
/// is pure SwiftUI: it animates in the app and renders as a static arc in a snapshot. Honours
/// Reduce Motion (NFR-2).
struct InlineSpinner: View {

    var size: CGFloat = 12
    var lineWidth: CGFloat = 1.6
    var color: Color = Theme.textSecondarySoft

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSpinning = false

    var body: some View {
        Circle()
            .trim(from: 0.08, to: 0.92)
            .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(isSpinning ? 360 : 0))
            .animation(
                reduceMotion ? nil : .linear(duration: 0.9).repeatForever(autoreverses: false),
                value: isSpinning
            )
            .onAppear { isSpinning = true }
            .accessibilityHidden(true)
    }
}

// MARK: - Error chip (STATE-3, CONN-5)

/// Burnt-orange chip that replaces a row's trailing area when a connection attempt failed.
///
/// The headline is the classified ``KalakiError``; "Details" opens a popover with the full
/// message, the raw error text and a retry affordance. Never red — red is destructive intent.
struct ConnectionErrorChip: View {

    let error: KalakiError
    var retry: () -> Void
    var dismiss: () -> Void

    @State private var showsDetails = false

    var body: some View {
        HStack(spacing: Theme.spacing6) {
            Text(error.headline)
                .font(Theme.badge)
                .foregroundColor(Theme.errorText)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            Button {
                showsDetails.toggle()
            } label: {
                HStack(spacing: 2) {
                    Text("Details")
                    Image(systemName: "chevron.down").font(Theme.monoTiny)
                }
                .font(Theme.badge)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.kalakiQuiet(tone: Theme.errorText))
            .help("Show why the connection failed")
            .accessibilityLabel("Show connection failure details")
        }
        .padding(.horizontal, Theme.spacing8)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                .fill(Theme.errorBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                .strokeBorder(Theme.errorBorder, lineWidth: Theme.hairline)
        )
        .popover(isPresented: $showsDetails, arrowEdge: .bottom) {
            ConnectionErrorDetails(error: error, retry: retry, dismiss: dismiss)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Connection failed: \(error.headline)")
    }
}

/// Body of the error chip's popover. Split out so the snapshot harness can render it — a popover
/// itself never appears in an `ImageRenderer` pass.
struct ConnectionErrorDetails: View {

    let error: KalakiError
    var retry: () -> Void
    var dismiss: () -> Void

    var body: some View {
        ErrorBanner(
            text: error.errorDescription ?? error.headline,
            detail: String(describing: error),
            retry: error.isRetryable ? retry : nil,
            dismiss: dismiss,
            initiallyExpanded: true
        )
        .padding(Theme.spacing12)
        .frame(width: 340)
        .background(Theme.contentBackground)
    }
}

// MARK: - Recent row (design 2a)

/// One row of the RECENT list: colour dot, name, redacted mono URI, env badge, RO badge, and a
/// trailing area that is the relative last-used time, the accent `Connect ↩` button, an inline
/// connecting spinner, or the failure chip.
struct WelcomeRecentRow: View {

    let profile: ConnectionProfile
    let isSelected: Bool
    let phase: WelcomeViewModel.RowPhase
    /// Whether a Keychain secret exists, so the row shows `user:•••@host` truthfully (CONN-6).
    /// Resolved once per refresh by the view model rather than per render.
    var hasStoredPassword: Bool = false
    /// Fixed "now" so a snapshot renders a stable stamp.
    var now: Date = Date()

    var connect: () -> Void
    var retry: () -> Void
    var dismissError: () -> Void
    var cancel: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            Circle()
                .fill(Theme.color(for: profile.colorTag))
                .frame(width: Theme.statusDotSizeLarge, height: Theme.statusDotSizeLarge)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                Text(profile.name)
                    .font(Theme.bodyStrong)
                    .foregroundColor(Theme.textPrimary)
                    .lineLimit(1)

                MonoText(
                    profile.displayURI(hasStoredPassword: hasStoredPassword),
                    color: Theme.textSecondarySoft,
                    size: 10.5
                )
            }
            .frame(minWidth: 0, alignment: .leading)

            if let badge = EnvBadge(rawEnvironment: profile.environment.rawValue) {
                badge
            }
            if profile.isReadOnly {
                ReadOnlyBadge()
            }

            Spacer(minLength: Theme.spacing6)

            trailing
        }
        .padding(.horizontal, Theme.spacing10)
        .padding(.vertical, Theme.spacing8)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusRow, style: .continuous)
                .fill(isSelected ? Theme.accentTint : Color.clear)
        )
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }

    // MARK: Trailing area

    @ViewBuilder
    private var trailing: some View {
        switch phase {
        case .connecting:
            HStack(spacing: Theme.spacing6) {
                InlineSpinner()
                Text("Connecting…")
                    .font(Theme.caption)
                    .foregroundColor(Theme.textSecondarySoft)
                Button("Cancel", action: cancel)
                    .buttonStyle(.kalakiQuiet(tone: Theme.textSecondary))
                    .help("Stop connecting to \(profile.name)")
            }
            .accessibilityLabel("Connecting to \(profile.name)")

        case .failed(let error):
            ConnectionErrorChip(error: error, retry: retry, dismiss: dismissError)

        case .idle:
            if isSelected {
                Button(action: connect) {
                    HStack(spacing: Theme.spacing6) {
                        Text("Connect")
                        KeyHint("↩", onAccent: true)
                    }
                }
                .buttonStyle(.kalakiAccent)
                .keyboardShortcut(.return, modifiers: [])
                .help("Connect to \(profile.name) and open a workspace window")
            } else if let lastUsedAt = profile.lastUsedAt {
                Text(WelcomeRelativeTime.text(for: lastUsedAt, now: now))
                    .font(Theme.caption)
                    .foregroundColor(Theme.textTertiary)
                    .accessibilityLabel("Last used \(WelcomeRelativeTime.spoken(for: lastUsedAt, now: now))")
            }
        }
    }

    // MARK: Details

    private var accessibilityLabel: String {
        var parts = [profile.name]
        if let badge = profile.environment.badgeText { parts.append(badge) }
        if profile.isReadOnly { parts.append("read-only") }
        if let lastUsedAt = profile.lastUsedAt {
            parts.append("last used \(WelcomeRelativeTime.spoken(for: lastUsedAt, now: now))")
        }
        switch phase {
        case .connecting: parts.append("connecting")
        case .failed(let error): parts.append("failed: \(error.headline)")
        case .idle: break
        }
        return parts.joined(separator: ", ")
    }
}
