import SwiftUI

// MARK: - Local semantic tokens

/// Semantic aliases for the two row colours design 2c uses that `Theme` does not name yet.
/// Both resolve to existing `Theme` tokens — no colour literal is written here (ORCHESTRATION §6).
/// See the completion note: `Theme.favoriteStar` / `Theme.connectedLabel` are requested of T01.
@MainActor
enum ConnectionRowTokens {
    /// Filled ★. The design's `#E0A70F` is the amber of the connection colour-tag palette.
    static var favoriteOn: Color { Theme.color(for: .amber) }
    /// Hollow ☆.
    static var favoriteOff: Color { Theme.inputBorder }
    /// "connected" label beside the green dot.
    static var connectedLabel: Color { Theme.successText }
}

/// The fixed tracks that make a list of rows read as a table rather than as a stack of sentences
/// (visual.html §1, "ragged badges" and "column jump").
@MainActor
enum ConnectionRowMetrics {

    /// The trailing track that holds either the relative timestamp or the Edit / Open buttons.
    ///
    /// A *minimum* rather than a fixed width: it guarantees the timestamp and the buttons occupy
    /// the same column, so selecting a row no longer shifts the layout under the cursor, while a
    /// wider connecting or failure chip is still allowed to grow. Sized to the label column so the
    /// manager and the editor are measured with the same ruler.
    static var actionColumn: CGFloat { Theme.labelColumn }

    /// Outer inset of the list. Added to the row's own ``Theme/gutterTight`` it makes
    /// ``Theme/gutter``, so the row text starts on the same x as the toolbar and the footer while
    /// the selection tint still stands slightly proud of it.
    static var listInset: CGFloat { Theme.gutter - Theme.gutterTight }

    /// The connect-failure popover. Wide enough for a wrapped driver message, narrow enough that it
    /// still reads as a note about one row rather than a panel of its own.
    static let failureDetailWidth: CGFloat = 320
}

// MARK: - Row

/// One connection row from design 2c.
///
/// Every visible part is driven from the profile and the live session: the colour bar is the
/// profile's colour tag, the star writes straight through to `ProfilesStore`, the dot mirrors
/// `SessionHub`, and the summary is the stored (password-free) URI.
struct ConnectionRowView: View {

    @ObservedObject var model: ConnectionManagerModel

    let profile: ConnectionProfile
    let status: ConnectionRowStatus
    let isSelected: Bool
    /// Renders the hover affordances without a pointer — used by the snapshot cases.
    var forceActions: Bool = false

    @State private var isHovering = false
    @State private var showsFailureDetail = false

    private var showsActions: Bool { isSelected || isHovering || forceActions }

    var body: some View {
        HStack(spacing: Theme.gapInline) {
            colorBar
            favoriteButton

            VStack(alignment: .leading, spacing: Theme.stepMicro) {
                titleLine
                MonoText(model.summary(for: profile), color: Theme.textSecondarySoft, size: 10.5)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            trailing
                .frame(minWidth: ConnectionRowMetrics.actionColumn, alignment: .trailing)
        }
        .padding(.horizontal, Theme.gutterTight)
        .padding(.vertical, Theme.gapInline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusRow, style: .continuous)
                .fill(isSelected ? Theme.accentRowTint : (isHovering ? Theme.tabStripBackground : Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusRow, style: .continuous)
                .strokeBorder(isSelected ? Theme.accentRowBorder : Color.clear, lineWidth: Theme.hairline)
        )
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture(count: 2) { model.open(profile) }
        .onTapGesture { model.select(profile.id) }
        .contextMenu { ConnectionRowContextMenu(model: model, profile: profile) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
        // NFR-2: ↩ opens the selected row, so VoiceOver has to say which one it is.
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: Pieces

    private var colorBar: some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(Theme.color(for: profile.colorTag))
            .frame(width: 3, height: 30)
            .accessibilityHidden(true)
    }

    private var favoriteButton: some View {
        Button {
            model.toggleFavorite(profile)
        } label: {
            Image(systemName: profile.isFavorite ? "star.fill" : "star")
                .font(Theme.control)
                .foregroundColor(profile.isFavorite ? ConnectionRowTokens.favoriteOn : ConnectionRowTokens.favoriteOff)
        }
        .buttonStyle(.plain)
        .help(profile.isFavorite ? "Remove \(profile.name) from Favorites" : "Add \(profile.name) to Favorites")
        .accessibilityLabel(profile.isFavorite ? "Favorite. Click to remove from favorites" : "Not a favorite. Click to add to favorites")
    }

    /// Name and live status lead; the badges are pushed to the trailing edge of the text column.
    ///
    /// Badges used to trail the name, so their x depended on how long the connection was called and
    /// they landed at three different places down a list of three rows. Pinned to the right they
    /// form a column, which is the only reason a badge is scannable at all.
    private var titleLine: some View {
        HStack(spacing: Theme.gapTight) {
            Text(profile.name)
                .font(Theme.bodyStrong)
                .foregroundColor(Theme.textPrimary)
                .lineLimit(1)

            statusIndicator

            Spacer(minLength: Theme.gapInline)

            // Environment badge last, so it is the one that lands on the outer edge: every row has
            // one and only some are read-only, so it is the badge that actually forms the column.
            if profile.isReadOnly {
                ReadOnlyBadge(expanded: true)
            }

            if let badge = EnvBadge(rawEnvironment: profile.environment.rawValue) {
                badge
            }
        }
    }

    @ViewBuilder
    private var statusIndicator: some View {
        switch status {
        case .idle, .failed:
            EmptyView()
        case .connected:
            HStack(spacing: Theme.gapLabel) {
                StatusDot(.connected, size: Theme.statusDotSizeSmall)
                Text("connected")
                    .font(Theme.caption)
                    .foregroundColor(ConnectionRowTokens.connectedLabel)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Connected")
        case .connecting:
            HStack(spacing: Theme.gapLabel) {
                StatusDot(.connecting, size: Theme.statusDotSizeSmall)
                Text("connecting…")
                    .font(Theme.caption)
                    .foregroundColor(Theme.textSecondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Connecting")
        case .reconnecting(let attempt):
            HStack(spacing: Theme.gapLabel) {
                StatusDot(.reconnecting, size: Theme.statusDotSizeSmall)
                Text("reconnecting \(attempt)")
                    .font(Theme.caption)
                    .foregroundColor(Theme.warningText)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Reconnecting, attempt \(attempt)")
        }
    }

    @ViewBuilder
    private var trailing: some View {
        switch status {
        case .connecting:
            connectingChip
        case .failed(let headline, let detail):
            failureChip(headline: headline, detail: detail)
        default:
            if showsActions {
                actions
            } else {
                Text(ConnectionRelativeTime.text(for: profile.lastUsedAt))
                    .font(Theme.caption)
                    .foregroundColor(Theme.textTertiary)
                    .accessibilityLabel(ConnectionRelativeTime.spoken(for: profile.lastUsedAt))
            }
        }
    }

    private var connectingChip: some View {
        HStack(spacing: Theme.gapTight) {
            // AppKit's ProgressView rasterises as a placeholder glyph in the snapshot pass, so the
            // shared pure-SwiftUI spinner is used instead.
            InlineSpinner(size: 12)
            Text("Connecting…")
                .font(Theme.caption)
                .foregroundColor(Theme.textSecondary)
            Button("Cancel") { model.cancelOpen(id: profile.id) }
                .buttonStyle(.kalkiQuiet)
                .help("Stop connecting to \(profile.name)")
        }
        .padding(.horizontal, Theme.gutterTight)
        .padding(.vertical, Theme.gapLabel)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                .fill(Theme.tabStripBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                .strokeBorder(Theme.borderStrongWarm, lineWidth: Theme.hairline)
        )
    }

    private func failureChip(headline: String, detail: String) -> some View {
        HStack(spacing: Theme.gapTight) {
            Text("✕ \(headline)")
                .font(Theme.controlStrong)
                .foregroundColor(Theme.errorText)
            Button("Details") { showsFailureDetail = true }
                .buttonStyle(.kalkiQuiet(tone: Theme.errorText))
                .help(detail)
            Button {
                model.dismissFailure(id: profile.id)
            } label: {
                Image(systemName: "xmark")
                    .font(Theme.monoTiny)
                    .foregroundColor(Theme.errorTextSoft)
            }
            .buttonStyle(.plain)
            .help("Dismiss this error")
            .accessibilityLabel("Dismiss this error")
        }
        .padding(.horizontal, Theme.gutterTight)
        .padding(.vertical, Theme.gapLabel)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                .fill(Theme.errorBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                .strokeBorder(Theme.errorBorder, lineWidth: Theme.hairline)
        )
        .popover(isPresented: $showsFailureDetail, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: Theme.gapInline) {
                Text(headline)
                    .font(Theme.bodyStrong)
                    .foregroundColor(Theme.errorText)
                Text(detail)
                    .font(Theme.footnote)
                    .foregroundColor(Theme.textSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                SecondaryButton("Try Again") {
                    showsFailureDetail = false
                    model.open(profile)
                }
            }
            .padding(Theme.padCard)
            .frame(width: ConnectionRowMetrics.failureDetailWidth)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Error. \(headline). \(detail)")
    }

    private var actions: some View {
        HStack(spacing: Theme.gapInline) {
            SecondaryButton(
                "Edit",
                help: model.canEditConnection
                    ? "Edit \(profile.name)"
                    : model.editorUnavailableHelp
            ) {
                model.edit(profile)
            }
            .disabled(!model.canEditConnection)

            AccentButton(
                "Open",
                shortcutText: "↩",
                help: status.isConnected
                    ? "Show the workspace for \(profile.name)"
                    : "Connect to \(profile.name) and open the workspace"
            ) {
                model.open(profile)
            }
        }
    }

    private var accessibilityLabel: String {
        var parts: [String] = [profile.name]
        if let badge = profile.environment.badgeText { parts.append(badge) }
        if profile.isReadOnly { parts.append("read-only") }
        if let label = status.label { parts.append(label) }
        parts.append(model.summary(for: profile))
        parts.append(ConnectionRelativeTime.spoken(for: profile.lastUsedAt))
        return parts.joined(separator: ", ")
    }
}
