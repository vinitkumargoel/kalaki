import SwiftUI

/// Installs the workspace window's root view into the shell's scene seam (T01
/// `AppSceneContent`).
///
/// The wave integrator calls this from the app's module-installation hook; it is idempotent, so
/// self-tests and smoke steps call it too.
enum WorkspaceModule {

    @MainActor
    static func install() {
        AppSceneContent.workspace = { AnyView(WorkspaceView()) }
    }
}
