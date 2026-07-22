import AppKit
import Foundation

/// Smoke coverage for the documents tab inside the *booted* app (`KALAKI_SMOKE=1 swift run Kalaki`):
/// the tab kind and its ⌘1–3 view commands are really installed in the running process, and the
/// query bar really executes against the live dev server through the same view model the window
/// uses.
///
/// Register with `+ DocumentsSmokeSteps.cases` in `Support/Registry.swift`.
enum DocumentsSmokeSteps {

    static var cases: [SmokeStep] {
        [
            SmokeStep(name: "documents/tab-kind-is-installed") {
                // Idempotent, and the same call the integrator wires into `KalakiModules`.
                DocumentsModule.install()
                try expect(
                    TabContentRegistry.isRegistered(.documents),
                    "the Documents tab kind is not registered, so opening a collection would show nothing"
                )
                for mode in DocumentViewMode.allCases {
                    try expect(
                        Shortcuts.shortcut(for: mode.command) != nil,
                        "\(mode.title) has no registered shortcut, so ⌘1–3 would be a lie"
                    )
                }
                try expect(
                    Shortcuts.shortcut(for: .runQuery) != nil,
                    "Run Query has no registered shortcut, so the ⌘↩ hint on the Run button would be a lie"
                )
            },

            SmokeStep(name: "documents/runs-a-query-against-the-live-server") {
                let harness = try DocumentsSelfTests.makeHarness()
                harness.model.draft.filterText = "{ status: \"shipped\" }"
                harness.model.draft.limitText = "10"
                harness.model.start()
                try await DocumentsSelfTests.waitForLoad(harness.model)

                let rows = harness.model.documents.count
                let range = harness.model.resultRangeText
                let columns = harness.model.columns.map(\.field)
                await harness.tearDown()

                try expectEqual(rows, 10, "the live query did not return the requested page")
                try expect(columns.contains("status"), "the page has no status column; got \(columns)")
                try expect(
                    (range ?? "").hasPrefix("1–10 of "),
                    "the results header did not describe the window; got \(range ?? "nil")"
                )
            },
        ]
    }
}
