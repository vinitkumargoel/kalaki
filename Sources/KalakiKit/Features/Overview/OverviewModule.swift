import SwiftUI

/// Installs the database-overview tab content (design 2f).
///
/// One registration is the whole integration surface: the shell already routes a database click
/// and CTX-2 "Open Overview" to ``TabKind/overview``.
enum OverviewModule {

    @MainActor
    static func install() {
        TabContentRegistry.register(.overview) { context in
            AnyView(DatabaseOverviewView(context: context))
        }
    }
}
