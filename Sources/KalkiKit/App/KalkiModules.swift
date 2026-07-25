import AppKit
import SwiftUI

/// The single module-installation hook.
///
/// The shell (T01) declares the scenes; each feature module hands the shell its real root view
/// through `AppSceneContent` and registers whatever app-wide seams it owns. This enum is where
/// those registrations are called from, exactly once, before the first scene body is evaluated —
/// and again (idempotently) at the top of every headless mode, so `--selftest`, `--snapshot` and
/// the smoke run see the same app the user does.
@MainActor
enum KalkiModules {

    private static var didInstall = false

    /// Installs every feature module. Idempotent: safe to call from the app, the launcher, the
    /// self-tests and the smoke steps.
    static func installAll() {
        guard !didInstall else { return }
        didInstall = true

        // Window content (T10, T11, T13).
        WelcomeModule.install()
        ConnectionManagerModule.install()
        WorkspaceModule.install()

        // Tab content (wave "Data"). Documents first: the CRUD module deliberately re-registers
        // the `.documents` tab provider with the editing host wrapped around it, and later
        // registrations replace earlier ones.
        DocumentsModule.install()
        DocumentsTableModule.install()
        DocumentJSONModule.install()
        DocumentTreeModule.install()
        DocumentCRUDModule.install()
        OverviewModule.install()
        SchemaModule.install()
        IndexesModule.install()
        MonitoringModule.install()

        // Tab content (wave "Advanced").
        AggregationModule.install()
        ValidationModule.install()
        ExplainModule.install()

        // Tab content (wave "Observe"). Both are additive kinds: the live tail is collection-scoped
        // and the profiler is database-scoped, and neither re-registers a kind another module owns.
        LiveTailModule.install()
        ProfilerModule.install(as: .profiler)

        // Import / export (T24) re-registers the `.documents` provider with the export/import
        // chrome wrapped around the CRUD host, so nothing may install the CRUD module after it.
        ImportExportModule.install()

        // Settings (T26): registers ⌘, and applies SET-6 / SET-8 before anything can log or crash.
        KalkiSettingsWindow.install()

        // Connection editor (T12): the seam the welcome window, the manager and the workspace all
        // use to open the edit sheet. The sheet itself is hosted by `.connectionEditSheet()` on
        // each window root.
        installConnectionEditor()

        // Command palette (T27) must be last: it re-wraps every scene root in `.paletteHost`,
        // so it has to see the final window content registrations.
        PaletteModule.install()
    }

    /// Routes `ConnectionEditorRequest`s into `ConnectionEditorPresenter`, and points the
    /// workspace's own edit/new hooks at the same sheet.
    static func installConnectionEditor() {
        WorkspaceIntegration.editConnection = { profile in
            ConnectionEditorPresenter.shared.edit(profile)
        }
        WorkspaceIntegration.newConnection = {
            ConnectionEditorPresenter.shared.newConnection()
        }
        // File ▸ New Connection… (⌘N). The sheet is hosted by every window root, so make sure at
        // least one window is on screen before raising the request.
        AppActions.shared.register(.newConnection) {
            if NSApp.keyWindow == nil {
                AppActions.shared.perform(.openWelcome)
            }
            ConnectionEditorPresenter.shared.newConnection()
        }

        ConnectionEditorLaunch.provider = { request in
            switch request {
            case .new(let prefilledURI):
                ConnectionEditorPresenter.shared.newConnection(prefilledURI: prefilledURI)
            case .edit(let profileID):
                guard let profile = ProfilesStore.shared.profiles.first(where: { $0.id == profileID })
                else {
                    ToastCenter.shared.error("That connection no longer exists.")
                    return
                }
                ConnectionEditorPresenter.shared.edit(profile)
            }
        }
    }

    /// Forgets the one-shot guard so a test can re-run installation. Registrations themselves are
    /// idempotent, so this never needs to undo anything.
    static func resetForTesting() { didInstall = false }
}
