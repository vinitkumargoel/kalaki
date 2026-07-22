import AppKit
import SwiftUI

/// The Kalaki application.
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
struct KalakiApp: App {

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // Do this before the first window appears: a SwiftPM executable launches as an
        // accessory otherwise, with no Dock icon and no menu bar.
        NSApplication.shared.setActivationPolicy(.regular)

        // Feature modules must be installed before the first scene body is evaluated, or the
        // windows would come up on the shell's module-unavailable state.
        MainActor.assumeIsolated { KalakiModules.installAll() }
    }

    var body: some Scene {

        Window(KalakiWindow.welcome.title, id: KalakiWindow.welcome.rawValue) {
            WelcomeSceneRoot()
                .kalakiWindowChrome(minWidth: Theme.welcomeWidth, minHeight: Theme.welcomeHeight)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: Theme.welcomeWidth, height: Theme.welcomeHeight)
        .commands { MenuCommands() }

        Window(KalakiWindow.connections.title, id: KalakiWindow.connections.rawValue) {
            ConnectionsSceneRoot()
                .kalakiWindowChrome(minWidth: Theme.minWindowWidth, minHeight: Theme.minWindowHeight)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: Theme.connectionsWidth, height: Theme.connectionsHeight)

        WindowGroup(KalakiWindow.workspace.title, id: KalakiWindow.workspace.rawValue) {
            WorkspaceSceneRoot()
                .kalakiWindowChrome(minWidth: Theme.minWindowWidth, minHeight: Theme.minWindowHeight)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: Theme.workspaceWidth, height: Theme.workspaceHeight)

        Window(KalakiWindow.componentGallery.title, id: KalakiWindow.componentGallery.rawValue) {
            ComponentGalleryView()
                .kalakiWindowChrome(minWidth: 760, minHeight: 520)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 980, height: 720)
    }
}
