import AppKit
import Foundation

/// Smoke coverage for the aggregation builder inside the *booted* app
/// (`KALAKI_SMOKE=1 swift run Kalaki`): the tab kind is really installed in the running process,
/// and a pipeline built through the same view model the window uses really executes against the
/// live dev server.
///
/// Register with `+ AggregationSmokeSteps.cases` in `Support/Registry.swift`.
enum AggregationSmokeSteps {

    static var cases: [SmokeStep] {
        [
            SmokeStep(name: "aggregation/tab-kind-is-installed") {
                // Idempotent, and the same call the integrator wires into `KalakiModules`.
                AggregationModule.install()
                try expect(
                    TabContentRegistry.isRegistered(.aggregation),
                    "the Aggregation tab kind is not registered, so CTX-3 → Aggregation would show nothing"
                )
                try expect(
                    TabKind.aggregation.isOfferable,
                    "the aggregation tab is registered but not offerable, so no menu would list it"
                )
                try expect(
                    Shortcuts.shortcut(for: .runQuery) != nil,
                    "Run has no registered shortcut, so the ⌘↩ hint on the Run button would be a lie"
                )
            },

            SmokeStep(name: "aggregation/runs-the-design-pipeline-against-the-live-server") {
                let harness = try AggregationSelfTests.makeHarness()
                harness.model.installPreviewState(
                    stages: AggregationSelfTests.stages(AggregationSelfTests.designPipeline),
                    page: nil,
                    phase: .idle
                )
                harness.model.run()
                try await AggregationSelfTests.waitForRun(harness.model)

                let rows = harness.model.page?.docs.count ?? 0
                let range = harness.model.resultRangeText
                let hosted = harness.model.results.documents.count
                let command = harness.model.mongoshCommand
                await harness.tearDown()

                try expect(rows > 0, "the live pipeline returned nothing")
                try expectEqual(hosted, rows, "the shared result renderers were not handed the page")
                try expect(
                    (range ?? "").hasPrefix("1–"),
                    "the results header did not describe the window; got \(range ?? "nil")"
                )
                try expect(
                    command.hasPrefix("db.orders.aggregate(["),
                    "Copy as mongosh produced \(command)"
                )
            },

            SmokeStep(name: "aggregation/stage-preview-samples-the-live-server") {
                let harness = try AggregationSelfTests.makeHarness()
                let model = harness.model
                model.sampleSize = 3
                model.installPreviewState(
                    stages: AggregationSelfTests.stages(["{ $match: { status: \"pending\" } }"]),
                    page: nil,
                    phase: .idle
                )
                let stageID = try expectUnwrap(model.pipeline.stages.first?.id, "the stage")
                model.togglePreview(stageID: stageID)
                try await AggregationSelfTests.wait("the live stage sample", seconds: 60) {
                    model.previews[stageID]?.hasResult == true
                }

                let sample = model.previews[stageID]
                let documents = sample?.documents ?? []
                let error = sample?.error
                await harness.tearDown()

                try expect(error == nil, "the live sample failed: \(error?.localizedDescription ?? "")")
                try expectEqual(documents.count, 3, "the sample size did not reach the server")
                try expect(
                    documents.allSatisfy { $0.string(atPath: "status") == "pending" },
                    "the sample is not the output of the stage"
                )
            },
        ]
    }
}
