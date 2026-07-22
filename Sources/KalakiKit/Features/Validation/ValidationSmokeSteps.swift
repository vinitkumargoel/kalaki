import AppKit
import Foundation

/// Smoke coverage for the Validation tab inside the *booted* app
/// (`KALAKI_SMOKE=1 swift run Kalaki`): the tab kind is really installed in the running process and
/// the editor really loads the `$jsonSchema` that is on `shop.reviews` right now.
///
/// Nothing here writes: the smoke run shares the dev server with everything else, so the
/// mutating proofs live in `--selftest validation`, which owns its own scratch database.
///
/// Register with `+ ValidationSmokeSteps.cases` in `Support/Registry.swift`.
enum ValidationSmokeSteps {

    static var cases: [SmokeStep] {
        [
            SmokeStep(name: "validation/tab-kind-is-installed") {
                // Idempotent, and the same call the integrator wires into `KalakiModules`.
                ValidationModule.install()
                try expect(
                    TabContentRegistry.isRegistered(.validation),
                    "the Validation tab kind is not registered, so CTX-3 would never offer it"
                )
                try expect(
                    TabKind.validation.isOfferable,
                    "TabKind.validation must be offerable once installed"
                )
            },

            SmokeStep(name: "validation/loads-the-live-validator") {
                let harness = ValidationSelfTests.makeHarness(
                    database: ValidationSelfTests.seededDatabase,
                    collection: ValidationSelfTests.seededCollection
                )
                try await ValidationSelfTests.loadAndWait(harness.model)
                let draft = harness.model.draft
                let dirty = harness.model.isDirty
                await harness.tearDown()

                try expect(
                    draft.text.contains("$jsonSchema"),
                    "the booted app did not load the seeded validator: \(draft.text.prefix(120))"
                )
                try expect(draft.level == .moderate, "validationLevel: \(draft.level.rawValue)")
                try expect(draft.action == .error, "validationAction: \(draft.action.rawValue)")
                try expect(!dirty, "a freshly loaded editor must not look edited")
            },

            SmokeStep(name: "validation/counts-failing-documents") {
                let harness = ValidationSelfTests.makeHarness(
                    database: ValidationSelfTests.seededDatabase,
                    collection: ValidationSelfTests.seededCollection
                )
                try await ValidationSelfTests.loadAndWait(harness.model)
                harness.model.showDocuments(.matching)
                await harness.model.awaitSampleCheck()
                let check = harness.model.sampleCheck
                await harness.tearDown()

                let count = try expectUnwrap(check, "sample check").count
                try expect(
                    count > 0,
                    "shop.reviews satisfies its own validator, so the matching count must be > 0"
                )
            },
        ]
    }
}
