import SwiftUI

/// Every state the Schema tab owns, rendered to PNG.
///
///     swift run Kalaki --snapshot .artifacts/snapshots
///
/// Registration: the integrator adds `+ SchemaSnapshots.cases` to `Registry.snapshots`.
///
/// The documents behind these renders are ``SchemaFixtures`` (shaped like the seeded `shop.orders`
/// and `playground.mixed_types`) walked by the **real** analyzer — `ImageRenderer` is synchronous
/// and cannot await a server. Live behaviour is proven by `--selftest schema`.
enum SchemaSnapshots {

    private static let tabSize = CGSize(width: 980, height: 620)
    private static let shortSize = CGSize(width: 980, height: 420)

    static var cases: [SnapshotCase] {
        [
            SnapshotCase(name: "schema-idle", size: shortSize) {
                let model = SchemaFixtures.model()
                model.installHarnessState(phase: .idle)
                return SchemaView(model: model, analysesOnAppear: false, staticRendering: true)
            },

            SnapshotCase(name: "schema-sampling", size: shortSize) {
                let model = SchemaFixtures.model()
                model.installHarnessState(phase: .sampling)
                return SchemaView(model: model, analysesOnAppear: false, staticRendering: true)
            },

            SnapshotCase(name: "schema-analysing", size: shortSize) {
                let model = SchemaFixtures.model()
                model.installHarnessState(phase: .analysing(0.62))
                return SchemaView(model: model, analysesOnAppear: false, staticRendering: true)
            },

            SnapshotCase(name: "schema-loaded", size: tabSize) {
                SchemaView(model: SchemaFixtures.loadedModel(), analysesOnAppear: false, staticRendering: true)
            },

            SnapshotCase(name: "schema-expanded-nested", size: tabSize) {
                let model = SchemaFixtures.model()
                model.installHarnessState(
                    result: SchemaFixtures.ordersResult(),
                    phase: .loaded,
                    selectedPath: "customer.address.country",
                    expandAll: true
                )
                return SchemaView(model: model, analysesOnAppear: false, staticRendering: true)
            },

            SnapshotCase(name: "schema-mixed-types", size: tabSize) {
                SchemaView(model: SchemaFixtures.mixedTypesModel(), analysesOnAppear: false, staticRendering: true)
            },

            SnapshotCase(name: "schema-clamped-note", size: tabSize) {
                let model = SchemaFixtures.model(database: "playground", collection: "mixed_types")
                model.installHarnessState(
                    result: SchemaFixtures.mixedTypesResult(),
                    phase: .loaded,
                    infoNote: "Collection holds 6 documents — sampled all of them instead of 1,000.",
                    selectedPath: "value"
                )
                return SchemaView(model: model, analysesOnAppear: false, staticRendering: true)
            },

            SnapshotCase(name: "schema-empty", size: shortSize) {
                let model = SchemaFixtures.model(database: "playground", collection: "empty_collection")
                model.installHarnessState(phase: .empty)
                return SchemaView(model: model, analysesOnAppear: false, staticRendering: true)
            },

            SnapshotCase(name: "schema-error", size: shortSize) {
                let model = SchemaFixtures.model()
                model.installHarnessState(
                    phase: .failed,
                    error: (
                        text: "not authorized on shop to execute command { aggregate: \"orders\" }",
                        detail: "MongoServerError(code: 13, errmsg: \"not authorized on shop to execute command\")"
                    )
                )
                return SchemaView(model: model, analysesOnAppear: false, staticRendering: true)
            },

            SnapshotCase(name: "schema-invalid-sample-size", size: shortSize) {
                let model = SchemaFixtures.model()
                model.sampleSizeText = "lots"
                model.installHarnessState(phase: .idle)
                return SchemaView(model: model, analysesOnAppear: false, staticRendering: true)
            },

            SnapshotCase(name: "schema-field-detail", size: CGSize(width: 980, height: 260)) {
                let result = SchemaFixtures.ordersResult()
                let node = result.node(displayPath: "status")
                return VStack(spacing: 0) {
                    if let node {
                        SchemaFieldRow(
                            node: node,
                            isExpanded: false,
                            isSelected: true,
                            toggle: {},
                            select: {},
                            run: { _ in },
                            copy: { _ in }
                        )
                        SchemaFieldDetail(node: node, run: { _ in }, copy: { _ in })
                    }
                    Spacer()
                }
                .background(Theme.contentBackground)
            },
        ]
    }
}
