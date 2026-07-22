import SwiftUI

/// Installs the Table rendering of a Documents tab (VIEW-1).
///
/// The wave integrator adds `DocumentsTableModule.install()` to `KalakiModules.installAll()`; it is
/// idempotent, so the self-tests and the snapshot cases call it too. Until it runs, ⌘1 renders the
/// honest "Table view is not installed" state the query-bar module ships — there is never a
/// placeholder grid.
enum DocumentsTableModule {

    @MainActor
    static func install() {
        DocumentResultViewRegistry.register(.table) { model in
            AnyView(DocumentsTableView(model: model))
        }
    }
}
