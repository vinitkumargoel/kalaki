import SwiftUI

/// Every state the completion panel can be in (QRY-5).
///
/// The panel is AppKit-hosted in the running app, but its contents are plain SwiftUI over a
/// ``CompletionList`` the real engine produced — so these renders show exactly what the panel
/// shows, and a state with no snapshot counts as not built.
enum AssistSnapshots {

    private static let panelSize = CGSize(width: 420, height: 320)
    private static let tallPanelSize = CGSize(width: 420, height: 360)

    static var cases: [SnapshotCase] {
        [
            SnapshotCase(name: "assist-fields", size: panelSize) {
                panel(AssistFixtures.list("{ ⌶ }"))
            },

            SnapshotCase(name: "assist-field-prefix", size: panelSize) {
                panel(AssistFixtures.list("{ st⌶ }"))
            },

            SnapshotCase(name: "assist-operators", size: panelSize) {
                panel(AssistFixtures.list("{ total: { $⌶ } }"))
            },

            SnapshotCase(name: "assist-operator-values", size: panelSize) {
                // `{ total: ⌶` — operators arrive with their own braces.
                panel(AssistFixtures.list("{ total: g⌶ }"))
            },

            SnapshotCase(name: "assist-nested-scope", size: panelSize) {
                // Inside `customer`, paths read relative: `email`, not `customer.email`.
                panel(AssistFixtures.list("{ customer: { ⌶ } }"))
            },

            SnapshotCase(name: "assist-page-only", size: tallPanelSize) {
                // Nothing analysed yet: field names come off the page, and the footer says so
                // rather than implying a sample that was never taken.
                panel(AssistFixtures.list("{ ⌶ }", sources: AssistFixtures.pageOnlySources()))
            },

            SnapshotCase(name: "assist-update-operators", size: panelSize) {
                panel(
                    AssistFixtures.list(
                        "{ ⌶ }",
                        dialect: .updateDocument,
                        sources: AssistFixtures.orderSources(dialect: .updateDocument)
                    )
                )
            },

            SnapshotCase(name: "assist-aggregation-stages", size: panelSize) {
                panel(
                    AssistFixtures.list(
                        "[ { $⌶ } ]",
                        dialect: .aggregationPipeline,
                        sources: AssistFixtures.orderSources(dialect: .aggregationPipeline)
                    )
                )
            },

            SnapshotCase(name: "assist-selection-moved", size: panelSize) {
                // The summary line follows the highlighted row — this is where an operator is
                // explained without leaving the editor.
                panel(AssistFixtures.list("{ total: { $⌶ } }"), selection: 3)
            },
        ]
    }

    @MainActor
    private static func panel(_ list: CompletionList, selection: Int = 0) -> some View {
        CompletionListView(
            list: list,
            selection: selection,
            accept: { _ in },
            sample: {}
        )
        .padding(Theme.spacing20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.contentBackground)
        // The list is a `LazyVStack` in a `ScrollView`, which `ImageRenderer` renders as nothing
        // at all. See `EnvironmentValues.documentsStaticRendering`.
        .environment(\.documentsStaticRendering, true)
    }
}
