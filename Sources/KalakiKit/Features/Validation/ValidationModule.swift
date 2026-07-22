import SwiftUI

/// Installs the Validation tab content (VALID-1/2).
///
/// Registering the kind is what makes "Open Validation" appear in the sidebar's CTX-3 menu and in
/// the command palette — before this call the shell refuses to open the tab at all, so there is
/// never a placeholder Validation tab.
enum ValidationModule {

    @MainActor
    static func install() {
        TabContentRegistry.register(.validation) { context in
            AnyView(ValidationView(context: context))
        }
    }
}
