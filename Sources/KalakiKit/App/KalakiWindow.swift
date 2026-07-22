import SwiftUI

/// Stable window identifiers. `openWindow(id:)` and the launch-window policy both key off these,
/// and AppKit copies them onto `NSWindow.identifier`, which is what makes the policy testable.
enum KalakiWindow: String, CaseIterable, Sendable {
    case welcome = "kalaki.welcome"
    case connections = "kalaki.connections"
    case workspace = "kalaki.workspace"
    case componentGallery = "kalaki.gallery"

    var title: String {
        switch self {
        case .welcome: return "Welcome to Kalaki"
        case .connections: return "Connections"
        case .workspace: return "Kalaki"
        case .componentGallery: return "Component Gallery"
        }
    }
}

/// Injection seam between the shell (T01) and the feature modules that fill the windows.
///
/// The scenes, their sizes, chrome, menu bar and window management are declared once here; a
/// feature agent registers its root view instead of editing `KalakiApp.swift`:
///
/// ```swift
/// AppSceneContent.welcome = { AnyView(WelcomeView()) }        // T10
/// AppSceneContent.connections = { AnyView(ConnectionManagerView()) }  // T11
/// AppSceneContent.workspace = { AnyView(WorkspaceView()) }    // T13
/// ```
///
/// Registration happens in `KalakiModules.installAll()`, which the app calls before the first
/// scene body is evaluated.
@MainActor
enum AppSceneContent {
    static var welcome: (() -> AnyView)?
    static var connections: (() -> AnyView)?
    static var workspace: (() -> AnyView)?

    /// Forgets every registration — used by tests so one case cannot leak into the next.
    static func reset() {
        welcome = nil
        connections = nil
        workspace = nil
    }
}

/// Decides which windows survive launch.
///
/// SwiftUI opens a window for every `Window` scene at launch, but Kalaki must come up on the
/// welcome window alone (CONN-2: "Shown at launch when no workspace window restores"). Pure and
/// static so it can be unit-tested without an app.
enum LaunchWindowPolicy {

    /// Windows allowed to be on screen immediately after launch.
    static let survivors: Set<String> = [KalakiWindow.welcome.rawValue]

    /// `true` when a window carrying `identifier` must be closed during launch cleanup.
    /// Unidentified windows (panels, the About box, AppKit scratch windows) are left alone.
    static func shouldCloseAtLaunch(identifier: String?) -> Bool {
        guard let identifier else { return false }
        guard KalakiWindow.allCases.contains(where: { identifier.hasPrefix($0.rawValue) }) else {
            return false
        }
        return !survivors.contains(where: { identifier.hasPrefix($0) })
    }
}
