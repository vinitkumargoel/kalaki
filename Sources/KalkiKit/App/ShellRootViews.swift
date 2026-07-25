import SwiftUI

// MARK: - Brand panel

/// The evergreen brand panel from the welcome window (design 2a/2b left column).
///
/// Owned by the shell because the app icon, the About panel and the welcome window all have to
/// agree on it. T10 reuses this view rather than redrawing it.
struct BrandPanel: View {

    var width: CGFloat = 236

    var body: some View {
        // visual.html §6: mark, name and tagline sit at the top of the panel and the version
        // sits on the floor — not the whole block dropped to the bottom, which left the mark
        // under ~590 pt of empty gradient and read as a layout that had collapsed.
        VStack(alignment: .leading, spacing: 0) {
            BrandMarkView(side: Theme.brandMarkSize)

            Text("Kalki")
                .font(Theme.brandTitle)
                .kerning(-0.4)
                .foregroundColor(Theme.textPrimary)
                .padding(.top, Theme.gapRow)

            Text("Fast, native MongoDB\nfor the Mac.")
                .font(Theme.body)
                .foregroundColor(Theme.brandSubtitle)
                .lineSpacing(3)
                .padding(.top, Theme.gapLabel)

            Text("Version \(KalkiLauncher.version)")
                .font(Theme.caption)
                .foregroundColor(Theme.brandFootnote)
                .padding(.top, Theme.gapSection)
                // The SwiftUI equivalent of the mock's `margin-top:auto`: this row absorbs the
                // slack, so the version is pinned to the floor however tall the window gets.
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .padding(.horizontal, Theme.padSheet)
        // The vertical step does double duty: it clears the traffic lights of this
        // hidden-title-bar window at the top, and gives the version its floor at the bottom.
        .padding(.vertical, Theme.step7)
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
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
        .accessibilityLabel("Kalki, version \(KalkiLauncher.version)")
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
                openWindow(id: KalkiWindow.componentGallery.rawValue)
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
                .padding(.top, Theme.gutter)

            Text("App shell and design system are installed.")
                .font(Theme.body)
                .foregroundColor(Theme.textSecondary)
                .padding(.top, Theme.step2)

            Text("Connection modules register their own root view through AppSceneContent; until one does, this window shows the shell.")
                .font(Theme.footnote)
                .foregroundColor(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Theme.step1)

            VStack(alignment: .leading, spacing: Theme.gapInline) {
                shellLink("Component Gallery", command: .componentGallery)
                shellLink("All connections…", command: .connectionManager)
                shellLink("New window", command: .newWindow)
            }
            .padding(.top, Theme.gutter)

            Spacer()

            Divider().overlay(Theme.borderHairlineWarm)

            Text("Passwords and keys are stored in the macOS Keychain.")
                .font(Theme.caption)
                .foregroundColor(Theme.textTertiary)
                .padding(.top, Theme.gutterTight)
        }
        // Matches the brand panel beside it, so the two halves of the window share one inset.
        .padding(.horizontal, Theme.padSheet)
        .padding(.bottom, Theme.padSheet)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func shellLink(_ title: String, command: AppCommand) -> some View {
        Button {
            actions.perform(command)
        } label: {
            HStack(spacing: Theme.gapInline) {
                Text(title)
                Spacer()
                if let hint = Shortcuts.display(for: command) { KeyHint(hint) }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.kalkiQuiet)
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
