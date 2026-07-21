import SwiftUI

/// Installs the Explain tab content (EXPLAIN-1/2).
///
/// Registering the kind is what turns on the query bar's Options ▸ Explain button
/// (`DocumentsModel.canExplain`), the sidebar's "Open Explain" item and the palette command —
/// all three are disabled while nothing is registered, so there is never a placeholder tab.
enum ExplainModule {

    @MainActor
    static func install() {
        TabContentRegistry.register(.explain) { context in
            AnyView(ExplainView(context: context))
        }
    }
}
