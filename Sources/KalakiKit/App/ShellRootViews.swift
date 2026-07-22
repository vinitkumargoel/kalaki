import SwiftUI

// MARK: - Brand panel

/// The evergreen brand panel from the welcome window (design 2a/2b left column).
///
/// Owned by the shell because the app icon, the About panel and the welcome window all have to
/// agree on it. T10 reuses this view rather than redrawing it.
struct BrandPanel: View {

    var width: CGFloat = 236

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Room for the traffic lights of the hidden-title-bar window.
            Spacer().frame(height: Theme.sidebarHeaderHeight - 14)

            Spacer(minLength: 0)

            RoundedRectangle(cornerRadius: Theme.radiusBrandMark, style: .continuous)
                .fill(Theme.evergreen)
                .frame(width: Theme.brandMarkSize, height: Theme.brandMarkSize)
                .overlay(
                    Text("K")
                        .font(Theme.brandGlyph)
                        .foregroundColor(.white)
                )
                .accessibilityHidden(true)

            Text("Kalaki")
                .font(Theme.brandTitle)
                .kerning(-0.4)
                .foregroundColor(Theme.textPrimary)
                .padding(.top, Theme.spacing14)

            Text("Fast, native MongoDB\nfor the Mac.")
                .font(Theme.body)
                .foregroundColor(Theme.brandSubtitle)
                .lineSpacing(3)
                .padding(.top, 3)

            Text("Version \(KalakiLauncher.version)")
                .font(Theme.caption)
                .foregroundColor(Theme.brandFootnote)
                .padding(.top, Theme.spacing14)
        }
        .padding(.horizontal, Theme.spacing20)
        .padding(.bottom, 18)
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .background(
            LinearGradient(
                colors: [Theme.brandGradientTop, Theme.brandGradientBottom],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .overlay(alignment: .trailing) {
            Rectangle().fill(Theme.brandBorder).frame(width: Theme.hairline)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Kalaki, version \(KalakiLauncher.version)")
    }
}

// MARK: - Module seam

/// Shown when a window's feature module has not registered a root view.
///
/// This is a real runtime state, not a placeholder screen: the shell can always open its windows
/// and the user is told plainly what is and is not present, with a working way out.
struct ModuleUnavailableView: View {

    @Environment(\.openWindow) private var openWindow

    let windowTitle: String
    let detail: String

    var body: some View {
        EmptyStateView(
            icon: "square.dashed",
            title: windowTitle,
            message: detail,
            cta: .init("Open Component Gallery", command: .componentGallery) {
                openWindow(id: KalakiWindow.componentGallery.rawValue)
            }
        )
        .background(Theme.contentBackground)
    }
}

// MARK: - Scene roots

/// Welcome window root. Renders the module registered by T10 when present, otherwise the shell's
/// own brand panel plus the design-system entry point.
struct WelcomeSceneRoot: View {

    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var actions = AppActions.shared

    var body: some View {
        if let content = AppSceneContent.welcome {
            content()
                .connectionEditSheet()
        } else {
            HStack(spacing: 0) {
                BrandPanel()
                shellPane
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.contentBackground)
        }
    }

    /// The shell's own right-hand pane: every action here works today.
    private var shellPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel("SHELL")
                .padding(.top, Theme.spacing16)

            Text("App shell and design system are installed.")
                .font(Theme.body)
                .foregroundColor(Theme.textSecondary)
                .padding(.top, Theme.spacing8)

            Text("Connection modules register their own root view through AppSceneContent; until one does, this window shows the shell.")
                .font(Theme.footnote)
                .foregroundColor(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Theme.spacing4)

            VStack(alignment: .leading, spacing: Theme.spacing8) {
                shellLink("Component Gallery", command: .componentGallery)
                shellLink("All connections…", command: .connectionManager)
                shellLink("New window", command: .newWindow)
            }
            .padding(.top, Theme.spacing16)

            Spacer()

            Divider().overlay(Theme.borderHairlineWarm)

            Text("Passwords and keys are stored in the macOS Keychain.")
                .font(Theme.caption)
                .foregroundColor(Theme.textTertiary)
                .padding(.top, Theme.spacing12)
        }
        .padding(.horizontal, Theme.spacing20)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func shellLink(_ title: String, command: AppCommand) -> some View {
        Button {
            actions.perform(command)
        } label: {
            HStack(spacing: Theme.spacing8) {
                Text(title)
                Spacer()
                if let hint = Shortcuts.display(for: command) { KeyHint(hint) }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.kalakiQuiet)
        .disabled(!actions.canPerform(command))
        .help(actions.canPerform(command) ? title : "Not available until its module is installed")
    }
}

/// Connection-manager window root (2c). T11 registers the real content.
struct ConnectionsSceneRoot: View {
    var body: some View {
        if let content = AppSceneContent.connections {
            content()
                .connectionEditSheet()
        } else {
            ModuleUnavailableView(
                windowTitle: "Connection manager",
                detail: "The connection manager module is not installed in this build. The app shell, menu bar and design system are."
            )
        }
    }
}

/// Workspace window root (1a). T13 registers the real content.
struct WorkspaceSceneRoot: View {
    var body: some View {
        if let content = AppSceneContent.workspace {
            content()
                .connectionEditSheet()
        } else {
            ModuleUnavailableView(
                windowTitle: "Workspace",
                detail: "The workspace module is not installed in this build. The app shell, menu bar and design system are."
            )
        }
    }
}

#Preview("Welcome shell") {
    WelcomeSceneRoot()
        .frame(width: Theme.welcomeWidth, height: Theme.welcomeHeight)
}
