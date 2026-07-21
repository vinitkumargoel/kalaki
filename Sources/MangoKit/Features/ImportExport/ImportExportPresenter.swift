import AppKit
import SwiftUI

/// Puts the import / export cards on screen as real macOS sheets.
///
/// An `NSWindow` sheet rather than a SwiftUI `.sheet` modifier on purpose: these cards are raised
/// from the sidebar context menu, the database-overview row menu, the toolbar, the menu bar and
/// the command palette — places that have no shared SwiftUI ancestor. Hosting the card in a sheet
/// window keeps the module free of any scene-registration ordering, so installing it can never
/// displace another module's window wrapper.
@MainActor
final class ImportExportPresenter: ObservableObject {

    static let shared = ImportExportPresenter()

    /// `true` while a card is up — the toolbar and menu entries use it to avoid stacking sheets.
    @Published private(set) var isPresenting = false

    private var sheetWindow: NSWindow?
    private weak var parentWindow: NSWindow?
    private let toasts: ToastCenter

    init(toasts: ToastCenter? = nil) {
        self.toasts = toasts ?? .shared
    }

    // MARK: - Presentation

    func presentExport(_ model: ExportModel) {
        present { [weak self] in
            ExportSheet(model: model) { self?.dismiss() }
        }
    }

    func presentImport(_ model: ImportModel) {
        present { [weak self] in
            ImportWizardSheet(model: model) { self?.dismiss() }
        }
    }

    /// Hosts `content` in a sheet on the key window.
    ///
    /// With no window on screen the request is reported rather than dropped — the caller's
    /// control is enabled because a window normally exists, so silence would be a lie.
    private func present<Content: View>(@ViewBuilder content: () -> Content) {
        dismiss()
        guard let parent = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: \.isVisible) else {
            toasts.error("Open a workspace window first — a sheet needs a window to attach to.")
            return
        }

        let controller = NSHostingController(rootView: AnyView(content()))
        controller.view.layoutSubtreeIfNeeded()
        let size = controller.view.fittingSize
        let window = NSWindow(contentViewController: controller)
        window.styleMask = [.titled, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.setContentSize(
            CGSize(width: max(size.width, ImportExportMetrics.sheetWidth), height: max(size.height, 320))
        )

        sheetWindow = window
        parentWindow = parent
        isPresenting = true
        parent.beginSheet(window) { [weak self] _ in
            self?.sheetWindow = nil
            self?.parentWindow = nil
            self?.isPresenting = false
        }
    }

    /// Closes whatever is up. Safe to call when nothing is.
    func dismiss() {
        guard let sheetWindow else {
            isPresenting = false
            return
        }
        parentWindow?.endSheet(sheetWindow)
        self.sheetWindow = nil
        parentWindow = nil
        isPresenting = false
    }
}

// MARK: - Launch seam

/// Builds the right model and raises the right card, from wherever the request came from.
///
/// Every entry point funnels through here so the read-only rule, the "is the connection open?"
/// rule and the toast wording are stated exactly once.
@MainActor
enum ImportExportLaunch {

    /// Test seam: a self-test swaps this for a recorder so it can exercise the wiring without
    /// putting a modal sheet on screen in a headless process.
    static var presentExport: (ExportModel) -> Void = { model in
        ImportExportPresenter.shared.presentExport(model)
    }

    static var presentImport: (ImportModel) -> Void = { model in
        ImportExportPresenter.shared.presentImport(model)
    }

    /// Restores the app's own presenters (test isolation).
    static func resetPresenters() {
        presentExport = { model in ImportExportPresenter.shared.presentExport(model) }
        presentImport = { model in ImportExportPresenter.shared.presentImport(model) }
    }

    // MARK: From a Documents tab

    /// Export with the tab's live query available as a scope.
    static func exportFromTab(_ model: DocumentsModel) {
        let export = ExportModel(
            session: model.session,
            database: model.database,
            collection: model.collection,
            profile: model.profile,
            activeQuery: model.spec
        )
        export.loadCount()
        presentExport(export)
    }

    /// Import into the tab's collection, refreshing the tab and the sidebar afterwards (NAV-5).
    static func importIntoTab(_ model: DocumentsModel) {
        guard !model.isReadOnly else {
            ToastCenter.shared.error(ConnectionContextMenu.readOnlyHelp)
            return
        }
        let importer = ImportModel(
            session: model.session,
            database: model.database,
            collection: model.collection,
            profile: model.profile
        )
        importer.onCompleted = { [weak model] _ in
            model?.refreshAfterMutation()
        }
        presentImport(importer)
    }

    // MARK: From the sidebar / overview / palette

    /// Export a collection addressed only by a ``TabTarget``.
    static func export(
        target: TabTarget,
        hub: SessionHub? = nil,
        profiles: ProfilesStore? = nil,
        toasts: ToastCenter? = nil
    ) {
        guard let context = resolve(target, hub: hub, profiles: profiles, toasts: toasts) else { return }
        let export = ExportModel(
            session: context.session,
            database: context.database,
            collection: context.collection,
            profile: context.profile
        )
        export.loadCount()
        presentExport(export)
    }

    /// Import into a collection addressed only by a ``TabTarget``.
    static func importData(
        target: TabTarget,
        hub: SessionHub? = nil,
        profiles: ProfilesStore? = nil,
        toasts: ToastCenter? = nil,
        onCompleted: ((ImportSummary) -> Void)? = nil
    ) {
        guard let context = resolve(target, hub: hub, profiles: profiles, toasts: toasts) else { return }
        guard !context.profile.isReadOnly else {
            (toasts ?? .shared).error(ConnectionContextMenu.readOnlyHelp)
            return
        }
        let importer = ImportModel(
            session: context.session,
            database: context.database,
            collection: context.collection,
            profile: context.profile
        )
        importer.onCompleted = onCompleted
        presentImport(importer)
    }

    // MARK: Resolution

    struct LaunchContext {
        let session: MongoSession
        let profile: ConnectionProfile
        let database: String
        let collection: String
    }

    /// Turns a target into everything a model needs, explaining in a toast whatever is missing.
    static func resolve(
        _ target: TabTarget,
        hub: SessionHub? = nil,
        profiles: ProfilesStore? = nil,
        toasts: ToastCenter? = nil
    ) -> LaunchContext? {
        let hub = hub ?? .shared
        let profiles = profiles ?? .shared
        let toasts = toasts ?? .shared

        guard let database = target.database, let collection = target.collection,
              !database.isEmpty, !collection.isEmpty else {
            toasts.error("Pick a collection first — import and export work on one collection.")
            return nil
        }
        guard let profile = profiles.profile(id: target.connectionID) else {
            toasts.error("That connection no longer exists.")
            return nil
        }
        guard let session = hub.session(id: target.connectionID) else {
            toasts.error("Connect to \(profile.name) first.")
            return nil
        }
        return LaunchContext(
            session: session,
            profile: profile,
            database: database,
            collection: collection
        )
    }
}
