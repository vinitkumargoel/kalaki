import SwiftUI

/// The welcome window (CONN-2 · design 2a recents / 2b empty).
///
/// Left: the shared brand panel. Right: either the RECENT list — real profiles from
/// ``ProfilesStore``, ordered by `lastUsedAt` — or the no-connections empty state. The footer's
/// three lines and every row control are live.
struct WelcomeView: View {

    @StateObject private var model: WelcomeViewModel
    @ObservedObject private var actions = AppActions.shared

    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    @FocusState private var listFocused: Bool

    /// Fixed "now" for the relative stamps. Injected by the snapshot cases so the rendered text
    /// is stable; `nil` means "read the clock on every refresh".
    private let now: Date?

    init(model: WelcomeViewModel? = nil, now: Date? = nil) {
        _model = StateObject(wrappedValue: model ?? WelcomeViewModel())
        self.now = now
    }

    var body: some View {
        HStack(spacing: 0) {
            BrandPanel()
            rightPane
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.contentBackground)
        .onAppear {
            model.openWorkspace = { id in
                WorkspaceLaunch.open(connectionID: id, openWindow: openWindow)
            }
            model.dismissWelcome = { dismissWindow(id: KalkiWindow.welcome.rawValue) }
            model.refresh()
            listFocused = true
        }
        .onDisappear { model.cancelAllConnects() }
        .onExitCommand {
            model.cancelAllConnects()
            model.clearPasteError()
        }
    }

    // MARK: - Right pane

    @ViewBuilder
    private var rightPane: some View {
        if model.isEmpty {
            // Design 2b centres its own content and carries no footer — the Keychain line lives
            // in the explainer there.
            WelcomeEmptyView(model: model)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                SectionLabel("RECENT")
                    .padding(.bottom, Theme.gapInline)

                recentList

                Spacer(minLength: Theme.gapRow)

                footer
            }
            // 24 pt on three sides; the footer supplies the fourth so its hairline can reach the
            // full width of the pane instead of stopping short of it (visual.html §6).
            .padding(.horizontal, Theme.padSheet)
            .padding(.top, Theme.padSheet)
        }
    }

    private var recentList: some View {
        VStack(spacing: Theme.stepMicro) {
            ForEach(model.recents) { profile in
                WelcomeRecentRow(
                    profile: profile,
                    isSelected: profile.id == model.selectedID,
                    phase: model.phase(for: profile.id),
                    hasStoredPassword: model.hasStoredPassword(profile.id),
                    now: now ?? Date(),
                    connect: { model.connect(profile) },
                    retry: { model.retry(profile.id) },
                    dismissError: { model.clearError(profile.id) },
                    cancel: { model.cancelConnect(profile.id) }
                )
                .onTapGesture {
                    model.select(profile.id)
                    listFocused = true
                }
                .accessibilityAddTraits(profile.id == model.selectedID ? [.isSelected] : [])
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($listFocused)
        .onMoveCommand { direction in
            switch direction {
            case .up: model.moveSelection(by: -1)
            case .down: model.moveSelection(by: 1)
            default: break
            }
        }
        .accessibilityLabel("Recent connections")
        .accessibilityHint("Use the up and down arrows to choose a connection, then press Return to connect")
    }

    // MARK: - Footer

    /// New Connection and All connections… are peers — one makes a connection, the other manages
    /// the set of them — so they read as peers: same accent, same weight, one line, each with its
    /// own shortcut hint beside it (visual.html §6).
    ///
    /// Stacked full-width with one in accent and one in grey, as they were, the second read as a
    /// weaker variant of the first rather than as the other half of the pair.
    private var footer: some View {
        VStack(alignment: .leading, spacing: Theme.gapInline) {
            HStack(spacing: Theme.gutter) {
                footerAction(
                    "＋ New Connection",
                    hint: KeyHint(.newConnection),
                    enabled: canAddConnection,
                    help: canAddConnection ? "Create a new connection" : ConnectionEditorLaunch.unavailableHelp,
                    action: model.newConnection
                )

                footerAction(
                    "All connections…",
                    hint: KeyHint(.connectionManager),
                    enabled: model.canOpenConnectionManager,
                    help: model.canOpenConnectionManager
                        ? "Open the connection manager"
                        : "The connection manager window is not available in this build.",
                    action: model.openConnectionManager
                )

                Spacer(minLength: Theme.gapInline)
            }

            // The design puts this at the trailing end of the action line. At the 680 pt welcome
            // window the pane is 444 pt wide, which the two actions and their hints already
            // spend, so the note takes the line below and keeps the trailing alignment. It stays
            // a caption either way: it explains where secrets live, it is not something to do.
            Text("Passwords and keys are stored in the macOS Keychain.")
                .font(Theme.caption)
                .foregroundColor(Theme.textTertiary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.vertical, Theme.gapRow)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Theme.borderHairlineWarm)
                .frame(height: Theme.hairline)
        }
    }

    /// One footer action: an accent text button with its shortcut hint beside it.
    private func footerAction(
        _ title: String,
        hint: KeyHint?,
        enabled: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: Theme.gapInline) {
            Button(title, action: action)
                .buttonStyle(.kalkiQuiet)
                .disabled(!enabled)
            // The style already dims the disabled label; the hint has to be dimmed with it, or a
            // crisp ⌘N sits beside a faded action and reads as still available.
            if let hint { hint.opacity(enabled ? 1 : 0.45) }
        }
        .help(help)
    }

    private var canAddConnection: Bool {
        _ = actions.enabledCommands  // observe registration changes
        return ConnectionEditorLaunch.isAvailable
    }
}

// MARK: - Module installation

/// Installs the welcome module into the app shell.
///
/// The shell owns the scene; this hands it the real root view (replacing T01's placeholder
/// content). Called from the integrator's module installer before the first scene body runs.
@MainActor
enum WelcomeModule {
    static func install() {
        AppSceneContent.welcome = { AnyView(WelcomeView()) }
    }
}

// MARK: - Previews

#Preview("2a recents") {
    WelcomeView(model: WelcomeSnapshotFixtures.populatedModel(), now: WelcomeSnapshotFixtures.now)
        .frame(width: Theme.welcomeWidth, height: Theme.welcomeHeight)
}

#Preview("2b empty") {
    WelcomeView(model: WelcomeSnapshotFixtures.emptyModel())
        .frame(width: Theme.welcomeWidth, height: Theme.welcomeHeight)
}
