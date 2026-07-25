import SwiftUI

/// Installs the Live Tail tab content (GAPS §4a).
///
/// # Wiring
///
/// Live Tail is a collection-scoped tab like Explain or Schema, so it needs a ``TabKind`` case.
/// `TabKind` lives in `Features/Workspace/`, which this lane does not own, so the case is a
/// hand-off (see the lane report). Until the integrator adds it, ``install()`` finds no kind and
/// registers nothing — which is the honest outcome: `TabKind.isOfferable` stays false, so no menu
/// offers Live Tail and no placeholder tab can be opened. The moment
///
/// ```swift
/// case liveTail   // scope .collection, menuTitle "Open Live Tail", symbol "dot.radiowaves.left.and.right"
/// ```
///
/// exists, this file registers the view with no further change.
///
/// ``makeView(context:)`` is the direct seam for any host that already has a ``TabContext`` and
/// does not go through the registry — the self-tests and the snapshot harness use the model
/// directly, so nothing in this feature's verification depends on the registration landing.
enum LiveTailModule {

    /// The `TabKind` raw value this module registers against.
    static let tabKindRawValue = "liveTail"

    /// `true` once `TabKind.liveTail` exists and the content is registered.
    @MainActor
    static var isInstalled: Bool {
        guard let kind = TabKind(rawValue: tabKindRawValue) else { return false }
        return TabContentRegistry.isRegistered(kind)
    }

    @MainActor
    static func install() {
        guard let kind = TabKind(rawValue: tabKindRawValue) else { return }
        TabContentRegistry.register(kind) { context in
            AnyView(LiveTailView(context: context))
        }
    }

    /// Builds the tab content for a host that already holds the context.
    @MainActor
    static func makeView(context: TabContext) -> AnyView {
        AnyView(LiveTailView(context: context))
    }
}
