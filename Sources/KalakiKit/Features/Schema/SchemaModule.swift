import SwiftUI

/// Installs the Schema tab's content view into the workspace shell (SHELL-2 seam).
///
/// One line in `KalakiModules.installAll()` is all the wiring this feature needs: the tab kind
/// only appears in sidebar menus once this registration exists.
enum SchemaModule {

    @MainActor
    static func install() {
        TabContentRegistry.register(.schema) { context in
            AnyView(SchemaView(context: context))
        }
    }
}
