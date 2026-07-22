import SwiftUI

// MARK: - Tab host

/// Adds the toolbar's Export / Import buttons and their menu commands to a Documents tab.
///
/// The tab-action hub is the seam T13 documents for exactly this: `register(_:for:run:)` merges
/// with whatever the tab's own `TabActions` already reports, so the query bar keeps ⟳ Refresh and
/// the CRUD module keeps ＋ Insert while this adds ⤓ Export and Import.
struct ImportExportTabHost: ViewModifier {

    let model: DocumentsModel
    let hub: TabActionHub?
    /// The tab's route back into the shell. Installing it as the app-wide refresh handler is
    /// what lets an import raised from the *sidebar* still refresh sidebar counts (NAV-5).
    let coordinator: (any WorkspaceCoordinating)?

    func body(content: Content) -> some View {
        content
            .onAppear { register() }
            .appAction(.exportData) { ImportExportLaunch.exportFromTab(model) }
            .appAction(.importData, enabled: !model.isReadOnly) { ImportExportLaunch.importIntoTab(model) }
    }

    private func register() {
        if let coordinator {
            WorkspaceRefresh.install(coordinator)
        }
        guard let hub else { return }
        hub.register(.export, for: model.tabID) {
            ImportExportLaunch.exportFromTab(model)
        }
        guard !model.isReadOnly else { return }
        hub.register(.importData, for: model.tabID) {
            ImportExportLaunch.importIntoTab(model)
        }
    }
}

extension View {
    /// Installs the import/export toolbar wiring for a Documents tab.
    func importExportTabHost(
        model: DocumentsModel,
        hub: TabActionHub? = nil,
        coordinator: (any WorkspaceCoordinating)? = nil
    ) -> some View {
        modifier(ImportExportTabHost(model: model, hub: hub, coordinator: coordinator))
    }
}

/// T14's Documents tab plus document editing plus import/export.
///
/// A third wrapper rather than a modifier applied at the registry call site, for the same reason
/// `EditableDocumentsView` exists: the hosts need the tab's ``DocumentsModel``, which only exists
/// once the view has built it.
struct ImportExportDocumentsView: View {

    private let context: TabContext
    @StateObject private var model: DocumentsModel

    init(context: TabContext) {
        self.context = context
        _model = StateObject(wrappedValue: DocumentsModel(context: context))
    }

    var body: some View {
        DocumentsView(model: model)
            .documentEditHost(model: model, hub: context.actions)
            .importExportTabHost(model: model, hub: context.actions, coordinator: context.coordinator)
    }
}

// MARK: - Palette commands (PAL-1)

/// The two palette entries this feature owns.
@MainActor
enum ImportExportPaletteCommands {

    static func install() {
        PaletteCommandRegistry.register(
            PaletteCommand(
                id: "importexport.export",
                title: { context in "Export \(context.collection ?? "collection")…" },
                symbol: "square.and.arrow.up",
                shortcutHint: Shortcuts.display(for: .exportData),
                priority: 10,
                isAvailable: { context in
                    context.collection != nil && context.isConnected
                },
                run: { context in
                    guard let target = context.target else { return }
                    ImportExportLaunch.export(target: target, hub: context.hub, profiles: context.profiles, toasts: context.toasts)
                }
            )
        )

        PaletteCommandRegistry.register(
            PaletteCommand(
                id: "importexport.import",
                title: { context in "Import into \(context.collection ?? "collection")…" },
                symbol: "square.and.arrow.down",
                shortcutHint: Shortcuts.display(for: .importData),
                isAvailable: { context in
                    context.collection != nil && context.isConnected
                        && !context.isReadOnly && !context.collectionIsView
                },
                run: { context in
                    guard let target = context.target else { return }
                    ImportExportLaunch.importData(
                        target: target,
                        hub: context.hub,
                        profiles: context.profiles,
                        toasts: context.toasts,
                        onCompleted: { [weak workspace = context.workspace] _ in
                            guard let database = target.database else { return }
                            workspace?.refreshCollections(
                                connectionID: target.connectionID,
                                database: database
                            )
                        }
                    )
                }
            )
        )
    }
}

// MARK: - Module

/// Installs import / export (IMPEX-1, IMPEX-2, IMPEX-3).
///
/// # Where the integrator puts this
///
/// `ImportExportModule.install()` must run **after** `DocumentCRUDModule.install()`, because both
/// register a `.documents` tab provider and later registrations replace earlier ones. It calls
/// `DocumentCRUDModule.install()` itself first (that is idempotent), so the only real constraint
/// is that nothing installs the CRUD module again afterwards. It does not touch `AppSceneContent`
/// at all, so it can sit before or after `PaletteModule.install()`.
@MainActor
enum ImportExportModule {

    static func install() {
        // Sidebar CTX-3 and the database-overview row menu (CTX-9).
        WorkspaceIntegration.exportCollection = { target in
            ImportExportLaunch.export(target: target)
        }
        WorkspaceIntegration.importCollection = { target in
            ImportExportLaunch.importData(target: target, onCompleted: { _ in
                guard let database = target.database else { return }
                WorkspaceRefresh.collections(connectionID: target.connectionID, database: database)
            })
        }

        // Documents tab: toolbar ⤓ Export / Import plus their menu commands.
        DocumentCRUDModule.install()
        TabContentRegistry.register(.documents) { context in
            AnyView(ImportExportDocumentsView(context: context))
        }

        ImportExportPaletteCommands.install()
    }
}

// MARK: - Sidebar refresh (NAV-5)

/// Re-reads collection stats after an import wrote documents (NAV-5).
///
/// A sheet raised from the sidebar context menu has no handle on `WorkspaceModel`, so the route
/// back into the shell is borrowed from an open Documents tab: `ImportExportTabHost` hands its
/// `WorkspaceCoordinating` over here when it appears. `hasCoordinator` says truthfully whether a
/// refresh can happen, and the import summary is always the record of what actually changed.
@MainActor
enum WorkspaceRefresh {

    private static var coordinator: (any WorkspaceCoordinating)?

    /// `true` once some Documents tab has handed over its coordinator.
    static var hasCoordinator: Bool { coordinator != nil }

    static func install(_ value: any WorkspaceCoordinating) {
        coordinator = value
    }

    /// Test isolation.
    static func reset() { coordinator = nil }

    @discardableResult
    static func collections(connectionID: UUID, database: String) -> Bool {
        guard let coordinator else { return false }
        coordinator.refreshCollections(connectionID: connectionID, database: database)
        return true
    }
}
