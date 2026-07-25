import AppKit
import SwiftUI

/// The Kalki application.
///
/// Four scenes, all hidden-title-bar so the traffic lights overlay the content per the design:
///
/// | Scene | Window | Filled by |
/// |---|---|---|
/// | Welcome | 680 × 470, opens at launch (CONN-2) | T10 |
/// | Connections | 880 × 580 (2c) | T11 |
/// | Workspace | 1240 × 760, multi-window (SHELL-4) | T13 |
/// | Component Gallery | the design-system reference sheet | this task |
///
/// The menu bar (SHELL-5) and every keyboard shortcut (KEY) are attached once, here, and
/// dispatch through `AppActions`.
struct KalkiApp: App {

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // Do this before the first window appears: a SwiftPM executable launches as an
        // accessory otherwise, with no Dock icon and no menu bar.
        NSApplication.shared.setActivationPolicy(.regular)

        // Feature modules must be installed before the first scene body is evaluated, or the
        // windows would come up on the shell's module-unavailable state.
        MainActor.assumeIsolated { KalkiModules.installAll() }
    }

    var body: some Scene {

        Window(KalkiWindow.welcome.title, id: KalkiWindow.welcome.rawValue) {
            WelcomeSceneRoot()
                .kalkiWindowChrome(minWidth: Theme.welcomeWidth, minHeight: Theme.welcomeHeight)
        }
        .windowStyle(.hiddenTitleBar)
        // §10: "760 × 460, non-resizable". `.contentSize` pins the window to the frame
        // `WelcomeView` already declares, so the two cannot drift apart.
        .windowResizability(.contentSize)
        .defaultSize(width: Theme.welcomeWidth, height: Theme.welcomeHeight)
        .commands { MenuCommands() }

        Window(KalkiWindow.connections.title, id: KalkiWindow.connections.rawValue) {
            ConnectionsSceneRoot()
                .kalkiWindowChrome(minWidth: Theme.minUtilityWidth, minHeight: Theme.minUtilityHeight)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: Theme.connectionsWidth, height: Theme.connectionsHeight)

        WindowGroup(KalkiWindow.workspace.title, id: KalkiWindow.workspace.rawValue) {
            WorkspaceSceneRoot()
                .kalkiWindowChrome(minWidth: Theme.minWindowWidth, minHeight: Theme.minWindowHeight)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: Theme.workspaceWidth, height: Theme.workspaceHeight)

        Window(KalkiWindow.componentGallery.title, id: KalkiWindow.componentGallery.rawValue) {
            ComponentGalleryView()
                .kalkiWindowChrome(minWidth: 760, minHeight: 520)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 980, height: 720)
    }
}
