import AppKit
import Foundation

/// Smoke coverage for the Explain tab inside the *booted* app (`KALAKI_SMOKE=1 swift run Kalaki`):
/// the tab kind is really installed in the running process, the query bar's hand-off really
/// reaches it, and a real `explain("executionStats")` really comes back from the dev server.
///
/// Register with `+ ExplainSmokeSteps.cases` in `Support/Registry.swift`.
enum ExplainSmokeSteps {

    static var cases: [SmokeStep] {
        [
            SmokeStep(name: "explain/tab-kind-is-installed") {
                // Idempotent, and the same call the integrator wires into `KalakiModules`.
                ExplainModule.install()
                try expect(
                    TabContentRegistry.isRegistered(.explain),
                    "the Explain tab kind is not registered, so the query bar's Explain button "
                        + "would stay disabled"
                )
                try expect(TabKind.explain.isOfferable, "TabKind.explain must be offerable once installed")
            },

            SmokeStep(name: "explain/plans-the-live-server") {
                let harness = ExplainSelfTests.makeHarness(
                    source: ExplainSelfTests.findSource(
                        filter: ExplainSelfTests.indexedFilter,
                        sort: ["placedAt": -1]
                    )
                )
                try await ExplainSelfTests.runAndWait(harness.model)
                let plan = harness.model.plan
                await harness.tearDown()

                let stages = plan?.stages.map(\.name) ?? []
                try expect(
                    stages.contains("IXSCAN"),
                    "the booted app did not get a real index plan back; stages: \(stages)"
                )
                try expect(
                    plan?.primaryIndexName == ExplainSelfTests.indexedIndexName,
                    "index used: \(String(describing: plan?.primaryIndexName))"
                )
            },

            SmokeStep(name: "explain/collection-scan-is-reported") {
                let harness = ExplainSelfTests.makeHarness(
                    source: ExplainSelfTests.findSource(filter: ExplainSelfTests.unindexedFilter)
                )
                try await ExplainSelfTests.runAndWait(harness.model)
                let scanned = harness.model.plan?.hasCollectionScan ?? false
                let detail = harness.model.collectionScanDetail
                await harness.tearDown()

                try expect(scanned, "an unindexed filter must report a COLLSCAN in the booted app")
                try expect(
                    detail.contains("examined"),
                    "the banner must quote the live examined count: \(detail)"
                )
            },
        ]
    }
}
