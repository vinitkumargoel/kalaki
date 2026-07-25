import SwiftUI

/// Installs the Profiler tab content.
///
/// The profiler is scoped to a **database**, so it belongs beside the database overview rather
/// than inside one collection: `system.profile` is per-database, and so is the `profile` setting
/// that fills it.
///
/// ``TabKind`` lives in the workspace module, which this lane does not own, so the kind is passed
/// in rather than written here. Once `TabKind.profiler` exists (scope `.database`, symbol
/// `gauge.with.dots.needle.33percent`), the app installer calls
/// `ProfilerModule.install(as: .profiler)` beside the other modules and the sidebar's database
/// context menu offers it. Until then nothing registers, `TabKind.isOfferable` stays false for the
/// kind, and no menu offers a tab that cannot open.
///
/// The guard is the point of the parameter: registering under a kind that is not database-scoped,
/// or one that another module has already filled, would silently replace that module's content —
/// so both are refused rather than trusted.
enum ProfilerModule {

    /// - Returns: `true` when the content was installed.
    @MainActor
    @discardableResult
    static func install(as kind: TabKind) -> Bool {
        guard kind.scope == .database, !TabContentRegistry.isRegistered(kind) else { return false }
        TabContentRegistry.register(kind) { context in
            AnyView(ProfilerView(context: context))
        }
        return true
    }

    /// Builds the tab content directly, for a host that places the profiler itself.
    @MainActor
    static func makeView(context: TabContext) -> AnyView {
        AnyView(ProfilerView(context: context))
    }
}
