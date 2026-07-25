import AppKit
import Foundation

/// Smoke coverage for the aggregation builder inside the *booted* app
/// (`KALKI_SMOKE=1 swift run Kalki`): the tab kind is really installed in the running process,
/// and a pipeline built through the same view model the window uses really executes against the
/// live dev server.
///
/// Register with `+ AggregationSmokeSteps.cases` in `Support/Registry.swift`.
enum AggregationSmokeSteps {

    static var cases: [SmokeStep] {
        [
            SmokeStep(name: "aggregation/tab-kind-is-installed") {
                // Idempotent, and the same call the integrator wires into `KalkiModules`.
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

            // GAPS §3. The generator was built in the previous wave and wired here; the thing a
            // booted app can go wrong at is the *wiring* — a palette row that was never
            // registered, or an export that reads a pipeline the tab did not run.
            SmokeStep(name: "aggregation/export-to-language-is-reachable-and-exports-what-ran") {
                KalkiModules.installAll()
                try expect(
                    PaletteCommandRegistry.contains(id: "codeexport.pipeline"),
                    "the ⌘K row “Export the … pipeline to a language…” is not registered"
                )
                try expect(
                    PaletteCommandRegistry.contains(id: "codeexport.find"),
                    "the ⌘K row “Export the … query to a language…” is not registered"
                )

                let harness = try AggregationSelfTests.makeHarness()
                let model = harness.model
                model.installPreviewState(
                    stages: AggregationSelfTests.stages(AggregationSelfTests.designPipeline),
                    page: nil,
                    phase: .idle
                )
                model.run()
                try await AggregationSelfTests.waitForRun(model)

                let shown = model.page?.docs.count ?? 0
                let exported = model.executablePipeline ?? []
                let offer = model.codeExportOffer
                let uri = harness.profile.uriString
                let code = offer.source.map {
                    CodeExporter.code(
                        CodeExportRequest(source: $0, language: .mongosh, connectionURI: uri)
                    )
                }
                await harness.tearDown()

                try expect(shown > 0, "the live pipeline returned nothing to export")
                try expect(offer.isReady, "the export is blocked: \(offer.blockedReason ?? "")")
                try expectEqual(
                    exported.last?.keys.first,
                    "$limit",
                    "the exported pipeline is missing the page window the session appends"
                )
                let snippet = try expectUnwrap(code, "generated mongosh snippet")
                try expect(
                    snippet.contains("getCollection(\"orders\")") && snippet.contains(".aggregate("),
                    "the snippet does not target the collection; got \(snippet.prefix(160))"
                )
                try expect(
                    snippet.contains("$limit"),
                    "the snippet dropped the page window the tab ran with"
                )
                try expect(
                    !snippet.contains("<password>") || uri.contains("@"),
                    "a URI with no credentials must not gain a placeholder password"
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
