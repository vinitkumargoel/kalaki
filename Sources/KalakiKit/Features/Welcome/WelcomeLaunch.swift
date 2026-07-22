import AppKit
import SwiftUI

// MARK: - Connection editor seam

/// What the welcome window asks the connection editor (design 2d) to open.
enum ConnectionEditorRequest: Equatable {
    /// A brand-new connection, optionally pre-filled from a pasted connection string (CONN-2).
    case new(prefilledURI: String?)
    /// An existing profile.
    case edit(profileID: UUID)
}

/// Seam between the entry screens and the connection edit sheet module.
///
/// The welcome window must not own the edit sheet — that is a separate, much larger screen — but
/// it must not ship a dead `＋ New Connection` button either. So:
///
/// 1. The editor module installs ``provider`` and every request (including a pasted URI to
///    pre-fill with) reaches it.
/// 2. If it has not, but something has registered the app-wide `.newConnection` command, the
///    request is dispatched through that instead.
/// 3. If neither exists, ``isAvailable`` is `false` and the calling control renders disabled with
///    a truthful tooltip rather than pretending to work.
@MainActor
enum ConnectionEditorLaunch {

    /// Installed by the connection-editor module.
    static var provider: ((ConnectionEditorRequest) -> Void)?

    /// Tooltip shown on controls that are disabled because no editor is installed.
    static let unavailableHelp =
        "The connection editor is not installed in this build, so connections cannot be added here."

    /// True when a request would actually reach an editor.
    static var isAvailable: Bool {
        provider != nil || AppActions.shared.canPerform(.newConnection)
    }

    /// Presents the editor. Returns `false` when nothing could service the request, so the caller
    /// can surface that instead of silently swallowing the click.
    @discardableResult
    static func present(_ request: ConnectionEditorRequest) -> Bool {
        if let provider {
            provider(request)
            return true
        }
        // The command registry can only express "new connection", so an edit request cannot be
        // routed through it.
        guard case .new = request, AppActions.shared.canPerform(.newConnection) else { return false }
        AppActions.shared.perform(.newConnection)
        return true
    }

    /// Forgets the installed provider — used by tests so one case cannot leak into the next.
    static func reset() { provider = nil }
}

// MARK: - Workspace seam

/// Opens the workspace window for a live connection (SHELL-4).
///
/// The workspace module installs ``provider`` when it wants to decide window reuse itself. Until
/// it does, the fallback is still real: the connection is made the active one on ``SessionHub``
/// — which is what the workspace scene binds to — and the workspace window is opened.
@MainActor
enum WorkspaceLaunch {

    /// Installed by the workspace module.
    static var provider: ((UUID) -> Void)?

    /// Focuses (or opens) a workspace window bound to `connectionID`.
    ///
    /// `hub` is optional rather than defaulted to `.shared`: a default argument is evaluated in
    /// the caller's isolation, which need not be the main actor.
    static func open(
        connectionID: UUID,
        hub: SessionHub? = nil,
        openWindow: OpenWindowAction? = nil
    ) {
        let hub = hub ?? .shared
        hub.activeConnectionID = connectionID
        if let provider {
            provider(connectionID)
            return
        }
        if let openWindow {
            openWindow(id: KalakiWindow.workspace.rawValue)
        } else {
            AppActions.shared.perform(.newWindow)
        }
    }

    static func reset() { provider = nil }
}

// MARK: - Welcome window lifecycle

/// Launch and dismissal rules for the welcome window (CONN-2, SET-1).
enum WelcomeWindowPolicy {

    /// CONN-2: "Shown at launch when no workspace window restores."
    ///
    /// Pure so the rule can be tested without an app; the workspace module calls it with the
    /// number of windows its restoration pass is about to bring back.
    static func shouldShowAtLaunch(restoresWindows: Bool, restorableWorkspaceCount: Int) -> Bool {
        !(restoresWindows && restorableWorkspaceCount > 0)
    }
}

/// AppKit-side control of the welcome window itself.
@MainActor
enum WelcomeWindow {

    /// Windows whose identifier belongs to the welcome scene.
    static func windows(in candidates: [NSWindow]) -> [NSWindow] {
        candidates.filter { $0.identifier?.rawValue.hasPrefix(KalakiWindow.welcome.rawValue) == true }
    }

    /// Closes the welcome window once a workspace window has taken over (CONN-2).
    /// Returns the number of windows closed.
    @discardableResult
    static func close() -> Int {
        let targets = windows(in: NSApp.windows).filter(\.isVisible)
        for window in targets { window.close() }
        return targets.count
    }
}
