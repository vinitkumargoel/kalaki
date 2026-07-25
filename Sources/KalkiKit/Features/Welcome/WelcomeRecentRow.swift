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
/// The headline is the classified ``KalkiError``; "Details" opens a popover with the full
/// message, the raw error text and a retry affordance. Never red — red is destructive intent.
struct ConnectionErrorChip: View {

    let error: KalkiError
    var retry: () -> Void
    var dismiss: () -> Void

    @State private var showsDetails = false

    var body: some View {
        HStack(spacing: Theme.gapTight) {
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
            .buttonStyle(.kalkiQuiet(tone: Theme.errorText))
            .help("Show why the connection failed")
            .accessibilityLabel("Show connection failure details")
        }
        .padding(.horizontal, Theme.gapInline)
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

    let error: KalkiError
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
        .padding(Theme.gutter)
        .frame(width: 340)
        .background(Theme.contentBackground)
    }
}

// MARK: - Recent row (design 2a · visual.html §6)

/// Fixed geometry of a RECENT row.
///
/// These two tracks are the entire fix for §6. Before them the env badge simply followed the
/// URI, so DEV/STG/PROD landed wherever the connection string happened to end — three different
/// x positions in a three-row list. And the trailing area held *either* a relative timestamp
/// *or* the Connect button, which are different widths, so selecting a row re-laid out
/// everything to its left while the pointer was still over it.
///
/// Reserving both tracks on every row turns the badges into a column and turns selection into a
/// change of content rather than a change of layout.
enum WelcomeLayout {
    /// Env badge, plus `RO` beside it on a read-only profile — the widest pair the list shows.
    static let badgeColumn: CGFloat = 84

    /// The row's action. `Connect ↩` when the row is selected or under the pointer, the relative
    /// last-used stamp otherwise. Both fit inside this, so neither displaces the other.
    static let actionColumn: CGFloat = 96

    /// Row height: two lines of text with ``Theme/gapInline`` above and below.
    static let rowHeight: CGFloat = 44
}

/// One row of the RECENT list: colour dot, name, redacted mono URI, a fixed badge track, and a
/// fixed action track holding the relative last-used time, the accent `Connect ↩` button, an
/// inline connecting spinner, or the failure chip.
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

    @State private var isHovered = false

    /// The Connect button is revealed by selection *or* by hover. Both are "you are about to
    /// open this one", and neither changes the geometry, because the track is there either way.
    private var showsConnect: Bool { isSelected || isHovered }

    var body: some View {
        HStack(spacing: Theme.gapInline) {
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
            // The only elastic cell. Everything to its right is a fixed track, so the URI is what
            // gives way on a narrow window — and a middle-truncated URI still shows host and port.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            badges
                .frame(width: WelcomeLayout.badgeColumn, alignment: .leading)

            trailing
                .frame(minWidth: WelcomeLayout.actionColumn, alignment: .trailing)
        }
        .padding(.horizontal, Theme.gutterTight)
        .frame(height: WelcomeLayout.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusRow, style: .continuous)
                .fill(rowFill)
        )
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: Theme.radiusRow, style: .continuous)
                    .strokeBorder(Theme.accentRowBorder, lineWidth: Theme.hairline)
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }

    private var rowFill: Color {
        if isSelected { return Theme.accentTint }
        return isHovered ? Theme.accentRowTint : Color.clear
    }

    // MARK: Badge track

    /// Left-aligned inside the fixed track, so the leading edge of every row's first badge lines
    /// up whatever the URI above it did.
    @ViewBuilder
    private var badges: some View {
        HStack(spacing: Theme.gapTight) {
            if let badge = EnvBadge(rawEnvironment: profile.environment.rawValue) {
                badge
            }
            if profile.isReadOnly {
                ReadOnlyBadge()
            }
        }
    }

    // MARK: Action track

    @ViewBuilder
    private var trailing: some View {
        switch phase {
        case .connecting:
            // Connecting and failed are the two states allowed to outgrow the track: they are
            // transient, they carry text the user has to read, and clipping an error to 96 pt to
            // protect an alignment would be protecting the wrong thing. `minWidth` above lets
            // them grow; idle content never reaches the limit, so the steady state cannot move.
            HStack(spacing: Theme.gapInline) {
                InlineSpinner()
                Text("Connecting…")
                    .font(Theme.caption)
                    .foregroundColor(Theme.textSecondarySoft)
                    // Without this the label wraps to "Connecting" over "…" when the row is
                    // narrow, which reads as two lines of nothing.
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Button("Cancel", action: cancel)
                    .buttonStyle(.kalkiQuiet(tone: Theme.textSecondary))
                    .help("Stop connecting to \(profile.name)")
            }
            // The URI beside it is the elastic cell, so this group has to claim its ideal width
            // outright — otherwise SwiftUI shares the squeeze and "Cancel" breaks across lines.
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Connecting to \(profile.name)")

        case .failed(let error):
            ConnectionErrorChip(error: error, retry: retry, dismiss: dismissError)

        case .idle:
            if showsConnect {
                connectButton
            } else if let lastUsedAt = profile.lastUsedAt {
                Text(WelcomeRelativeTime.text(for: lastUsedAt, now: now))
                    .font(Theme.caption)
                    .foregroundColor(Theme.textTertiary)
                    .lineLimit(1)
                    .accessibilityLabel("Last used \(WelcomeRelativeTime.spoken(for: lastUsedAt, now: now))")
            }
        }
    }

    private var connectButton: some View {
        Button(action: connect) {
            HStack(spacing: Theme.gapTight) {
                Text("Connect")
                KeyHint("↩", onAccent: true)
            }
        }
        .buttonStyle(.kalkiAccent)
        // Only the *selected* row binds ↩. Hover reveals the same button on any row, and two
        // views claiming Return at once is an ambiguous shortcut SwiftUI resolves arbitrarily.
        .keyboardShortcut(isSelected ? KeyboardShortcut(.return, modifiers: []) : nil)
        .help("Connect to \(profile.name) and open a workspace window")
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
