import AppKit
import Foundation

/// Smoke coverage for the Indexes tab inside the *booted* app (`KALAKI_SMOKE=1 swift run Kalaki`):
/// the tab kind is really installed in the running process, and the table really reads the live
/// dev server through the same view model the window uses.
///
/// Register with `+ IndexesSmokeSteps.cases` in `Support/Registry.swift`.
enum IndexesSmokeSteps {

    static var cases: [SmokeStep] {
        [
            SmokeStep(name: "indexes/tab-kind-is-installed") {
                // Idempotent, and the same call the integrator wires into `KalakiModules`.
                IndexesModule.install()
                try expect(
                    TabContentRegistry.isRegistered(.indexes),
                    "the Indexes tab kind is not registered, so CTX-3 would never offer it"
                )
                try expect(TabKind.indexes.isOfferable, "TabKind.indexes must be offerable once installed")
            },

            SmokeStep(name: "indexes/reads-the-live-server") {
                let harness = IndexesSelfTests.makeHarness(
                    database: DevServers.Seeded.shop,
                    collection: DevServers.Seeded.ordersCollection
                )
                try await IndexesSelfTests.loadAndWait(harness.model)
                let names = harness.model.indexes.map(\.name)
                await harness.tearDown()

                try expect(
                    names.contains("unused_shipping_coupon"),
                    "listIndexes did not return the seeded indexes; got \(names)"
                )
            },
        ]
    }
}
