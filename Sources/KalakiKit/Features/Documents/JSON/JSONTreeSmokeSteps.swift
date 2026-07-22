import AppKit
import Foundation

/// Smoke coverage for the JSON and tree result views inside the *booted* app
/// (`KALAKI_SMOKE=1 swift run Kalaki`).
///
/// The self-tests prove what the two views do; these steps prove the narrower thing only a booted
/// process can disprove: that ``DocumentJSONModule/install()`` and ``DocumentTreeModule/install()``
/// really filled the VIEW-1 ⌘2 / ⌘3 segments *in this process*, and that the same models the
/// windows use turn a live page of `shop.orders` into painted JSON tokens and tree rows.
///
/// Register with `+ JSONTreeSmokeSteps.cases` in `Support/Registry.swift`.
enum JSONTreeSmokeSteps {

    static var cases: [SmokeStep] {
        [
            SmokeStep(name: "json-tree/view-modes-are-installed") {
                // Idempotent, and the same calls the integrator wires into `KalakiModules`.
                DocumentJSONModule.install()
                DocumentTreeModule.install()

                for mode in [DocumentViewMode.json, .tree] {
                    try expect(
                        DocumentResultViewRegistry.isRegistered(mode),
                        "the \(mode.title) segment has no view registered, so its switcher slot "
                            + "would show 'not installed'"
                    )
                    try expect(
                        Shortcuts.shortcut(for: mode.command) != nil,
                        "\(mode.title) has no registered shortcut, so its ⌘ hint would be a lie"
                    )
                }
                try expect(
                    Shortcuts.shortcut(for: .findInResults) != nil,
                    "⌘F is not registered, so the find bar's hints would be a lie"
                )

                let harness = try JSONTreeSelfTests.makeHarness(collection: "mixed_types")
                defer { Task { await harness.tearDown() } }
                for mode in [DocumentViewMode.json, .tree] {
                    try expect(
                        DocumentResultViewRegistry.makeView(for: mode, model: harness.model) != nil,
                        "the registry refused to build a \(mode.title) view for a real documents model"
                    )
                }
            },

            SmokeStep(name: "json-tree/paints-a-live-page-of-shop-orders") {
                let harness = try JSONTreeSelfTests.makeHarness(
                    database: DevServers.Seeded.shop,
                    collection: DevServers.Seeded.ordersCollection
                ) {
                    $0.defaultQueryLimit = 5
                    $0.maxAutoExpandedTreeDepth = 2
                }
                try await JSONTreeSelfTests.load(harness)

                let blocks = harness.json.blocks
                let firstBlock = blocks.first
                let painted = firstBlock.map { JSONTreeSelfTests.text(of: $0, in: harness.json) } ?? ""
                let styles = Set(
                    (firstBlock.map { JSONTreeSelfTests.tokens(of: $0, in: harness.json) } ?? [])
                        .map(\.style)
                )
                let rows = harness.tree.rows.compactMap(\.node)
                let paths = rows.map(\.path.text)

                await harness.tearDown()

                try expectEqual(blocks.count, 5, "the live query did not fill the JSON view with a page")
                try expect(
                    painted.contains("ObjectId(\"") && painted.contains("\"orderNumber\""),
                    "the first block did not paint the live order:\n\(painted.prefix(200))"
                )
                try expect(
                    styles.contains(.key) && styles.contains(.punctuation)
                        && styles.contains(where: { if case .value = $0 { return true } else { return false } }),
                    "the painted tokens carry no colour buckets, so the block would be monochrome"
                )
                try expect(
                    rows.count > blocks.count,
                    "the tree did not auto-expand a single level; got \(rows.count) rows for \(blocks.count) documents"
                )
                try expect(
                    paths.contains("customer") && paths.contains("items"),
                    "the tree is missing the seeded nested fields; got \(paths.prefix(12))"
                )
            },
        ]
    }
}
