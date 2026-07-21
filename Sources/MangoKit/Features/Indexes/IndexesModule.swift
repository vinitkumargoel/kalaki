import SwiftUI

/// Installs the Indexes tab content (IDX-1/2/3).
///
/// Registering the kind is what makes "Open Indexes" appear in the sidebar's CTX-3 menu and in
/// the command palette — before this call the shell refuses to open the tab at all, so there is
/// never a placeholder Indexes tab.
enum IndexesModule {

    @MainActor
    static func install() {
        TabContentRegistry.register(.indexes) { context in
            AnyView(IndexesView(model: IndexesModel(context: context)))
        }
    }
}
