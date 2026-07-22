import AppKit
import Foundation
import SwiftUI

/// Smoke coverage for the table view inside the *booted* app (`KALAKI_SMOKE=1 swift run Kalaki`).
///
/// The self-tests prove the grid's behaviour; these two steps prove the far narrower thing a
/// booted process can lie about: that ``DocumentsTableModule/install()`` really filled the VIEW-1
/// Table segment in this process, and that the very same view model the window uses can pull a
/// page of `shop.orders` off the live server and turn it into drawn cells.
///
/// Register with `+ DocumentsTableSmokeSteps.cases` in `Support/Registry.swift`.
enum DocumentsTableSmokeSteps {

    static var cases: [SmokeStep] {
        [
            SmokeStep(name: "table/view-mode-is-installed") {
                // Idempotent, and the same call the integrator wires into `KalakiModules`.
                DocumentsTableModule.install()
                try expect(
                    DocumentResultViewRegistry.isRegistered(.table),
                    "the Table segment has no view registered, so ⌘1 would show 'not installed'"
                )
                try expect(
                    Shortcuts.shortcut(for: DocumentViewMode.table.command) != nil,
                    "Table view has no registered shortcut, so the ⌘1 hint would be a lie"
                )

                let harness = try DocumentsTableSelfTests.makeHarness()
                defer { Task { await harness.tearDown() } }
                try expect(
                    DocumentResultViewRegistry.makeView(for: .table, model: harness.model) != nil,
                    "the registry refused to build a table view for a real documents model"
                )
            },

            SmokeStep(name: "table/draws-a-live-page-of-shop-orders") {
                let harness = try DocumentsTableSelfTests.makeHarness(limit: 25)
                harness.model.start()
                try await DocumentsTableSelfTests.load(harness)

                let table = harness.table
                let rows = table.rows.count
                let fields = table.visibleColumns.map(\.field)

                // The cells the grid would actually paint, taken through the same cache the
                // rendered rows use.
                var painted: [String] = []
                for row in table.rows.prefix(3) {
                    painted.append(
                        table.cache.render(
                            row: row.index,
                            field: "status",
                            document: row.document,
                            settings: harness.model.displaySettings
                        ).text
                    )
                }

                let geometry = TableGeometry.make(
                    columns: table.visibleColumns,
                    width: { table.width(for: $0) },
                    viewportWidth: 1_200
                )
                let window = geometry.visibleColumnRange(scrollX: 0, viewportWidth: 1_200)

                await harness.tearDown()

                try expectEqual(rows, 25, "the live query did not fill the table with the requested page")
                try expect(
                    fields.first == "_id",
                    "_id is not the first column; got \(fields.prefix(4))"
                )
                try expect(
                    fields.contains("status") && fields.contains("total"),
                    "the shop.orders column union is missing fields; got \(fields)"
                )
                try expect(
                    painted.allSatisfy { $0.hasPrefix("\"") && $0.count > 2 },
                    "status cells did not render as quoted strings; got \(painted)"
                )
                try expect(
                    !window.isEmpty && window.lowerBound == 0,
                    "the horizontal window is empty at scroll 0, so the grid would draw nothing"
                )
            },
        ]
    }
}
