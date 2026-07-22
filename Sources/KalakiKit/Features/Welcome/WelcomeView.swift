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
            model.dismissWelcome = { dismissWindow(id: KalakiWindow.welcome.rawValue) }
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
                    .padding(.top, 2)
                    .padding(.bottom, Theme.spacing6)

                recentList

                Spacer(minLength: Theme.spacing12)

                footer
            }
            .padding(.horizontal, Theme.spacing20)
            .padding(.vertical, Theme.spacing16)
        }
    }

    private var recentList: some View {
        VStack(spacing: Theme.spacing2) {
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

    private var footer: some View {
        VStack(alignment: .leading, spacing: Theme.spacing8) {
            Button(action: model.newConnection) {
                HStack(spacing: Theme.spacing8) {
                    Text("＋ New Connection")
                    Spacer(minLength: Theme.spacing8)
                    if let hint = KeyHint(.newConnection) { hint }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.kalakiQuiet)
            .disabled(!canAddConnection)
            .help(canAddConnection ? "Create a new connection" : ConnectionEditorLaunch.unavailableHelp)

            Button(action: model.openConnectionManager) {
                HStack(spacing: Theme.spacing8) {
                    Text("All connections…")
                    Spacer(minLength: Theme.spacing8)
                    if let hint = KeyHint(.connectionManager) { hint }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.kalakiQuiet(tone: Theme.textPrimarySoft))
            .disabled(!model.canOpenConnectionManager)
            .help(
                model.canOpenConnectionManager
                    ? "Open the connection manager"
                    : "The connection manager window is not available in this build."
            )

            Text("Passwords and keys are stored in the macOS Keychain.")
                .font(Theme.caption)
                .foregroundColor(Theme.textTertiary)
        }
        .padding(.top, Theme.spacing12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Theme.borderHairlineWarm)
                .frame(height: Theme.hairline)
        }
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
