import Foundation
import MongoKitten
import XCTest

@testable import KalkiKit

// MARK: - Column ordering (VIEW-2 / CTX-6)

final class DocumentsTableColumnLayoutTests: XCTestCase {

    private func columns(_ fields: [String]) -> [DocumentColumn] {
        fields.map { DocumentColumn(field: $0, typeHint: $0 == "_id" ? "oid" : "str") }
    }

    func testIdentifierLeadsWhateverTheStoredOrderSays() {
        let ordered = TableColumnLayout.apply(
            order: ["status", "_id", "total"],
            to: columns(["total", "_id", "status"])
        )
        XCTAssertEqual(ordered.map(\.field), ["_id", "status", "total"])
    }

    func testFieldsMissingFromTheStoredOrderKeepFirstAppearanceOrderAtTheEnd() {
        let ordered = TableColumnLayout.apply(
            order: ["total"],
            to: columns(["_id", "status", "total", "coupon", "paid"])
        )
        XCTAssertEqual(ordered.map(\.field), ["_id", "total", "status", "coupon", "paid"])
    }

    func testAStoredOrderNamingFieldsThePageDoesNotHaveIsIgnored() {
        let ordered = TableColumnLayout.apply(
            order: ["gone", "status", "vanished"],
            to: columns(["_id", "total", "status"])
        )
        XCTAssertEqual(ordered.map(\.field), ["_id", "status", "total"])
    }

    func testMovingAColumnCannotDisplaceTheIdentifier() {
        let ordered = columns(["_id", "status", "total"])
        XCTAssertEqual(
            TableColumnLayout.moving(field: "total", to: 0, in: ordered),
            ["_id", "total", "status"],
            "a column dragged past _id lands immediately after it"
        )
        XCTAssertEqual(
            TableColumnLayout.moving(field: "_id", to: 2, in: ordered),
            ["_id", "status", "total"],
            "_id itself never moves"
        )
    }

    func testMovingClampsToTheEnds() {
        let ordered = columns(["_id", "status", "total"])
        XCTAssertEqual(
            TableColumnLayout.moving(field: "status", to: 99, in: ordered),
            ["_id", "total", "status"]
        )
    }

    /// The per-type table is now only the fallback for a column nothing has been measured for
    /// yet — the first frame after a tab opens. It is still pinned, because that frame is real.
    func testDefaultWidthsAreTheDesignsColumnSizes() {
        XCTAssertEqual(TableColumnWidths.standardWidth(for: DocumentColumn(field: "_id", typeHint: "oid")), 150)
        XCTAssertEqual(TableColumnWidths.standardWidth(for: DocumentColumn(field: "status", typeHint: "str")), 96)
        XCTAssertEqual(TableColumnWidths.standardWidth(for: DocumentColumn(field: "total", typeHint: "dec")), 90)
        XCTAssertEqual(TableColumnWidths.standardWidth(for: DocumentColumn(field: "items", typeHint: "[ ]")), 60)
        XCTAssertEqual(TableColumnWidths.standardWidth(for: DocumentColumn(field: "customer", typeHint: "{ }")), 170)
        XCTAssertEqual(TableColumnWidths.standardWidth(for: DocumentColumn(field: "placedAt", typeHint: "date")), 150)
        XCTAssertEqual(TableColumnWidths.standardWidth(for: DocumentColumn(field: "paid", typeHint: "bool")), 60)
        XCTAssertEqual(
            TableColumnWidths.standardWidth(for: DocumentColumn(field: "_id", typeHint: "str")),
            150,
            "_id keeps the design's width whatever type it holds"
        )
    }

    func testWidthsClampToTheLegalRange() {
        XCTAssertEqual(TableColumnWidths.clamp(4), TableMetrics.minColumnWidth)
        XCTAssertEqual(TableColumnWidths.clamp(9_999), TableMetrics.maxColumnWidth)
        XCTAssertEqual(TableColumnWidths.clamp(123.4), 123)
    }

    func testNumericTypesAreRightAligned() {
        for hint in ["int", "long", "dbl", "dec"] {
            XCTAssertTrue(TableColumnWidths.isNumeric(hint), hint)
        }
        for hint in ["str", "oid", "date", "bool", "{ }", "[ ]"] {
            XCTAssertFalse(TableColumnWidths.isNumeric(hint), hint)
        }
    }
}

// MARK: - Content-aware column widths (visual.html §3.1)

/// The percentile arithmetic, on its own, against the cases that break naive implementations.
final class DocumentsTableSizerPercentileTests: XCTestCase {

    func testTheNearestRankIndexLeavesExactlyFivePercentOverflowing() {
        // 200 samples, p95 → index 189, the 190th smallest: ten values may overflow, no more.
        XCTAssertEqual(TableColumnSizer.percentileIndex(count: 200, percentile: 0.95), 189)
        XCTAssertEqual(TableColumnSizer.percentileIndex(count: 100, percentile: 0.95), 94)
        XCTAssertEqual(TableColumnSizer.percentileIndex(count: 20, percentile: 0.95), 18)
    }

    func testSmallSamplesDegenerateToTheMaximum() {
        // Below n = 20 the 95th percentile *is* the last element: discarding a value out of five
        // is not a percentile, it is throwing away 20 % of the evidence.
        for count in 1 ... 19 {
            XCTAssertEqual(
                TableColumnSizer.percentileIndex(count: count, percentile: 0.95),
                count - 1,
                "n = \(count)"
            )
        }
    }

    func testAnEmptySampleCannotProduceANegativeIndex() {
        XCTAssertEqual(TableColumnSizer.percentileIndex(count: 0, percentile: 0.95), 0)
        XCTAssertEqual(TableColumnSizer.percentile(of: [], 0.95), 0)
        XCTAssertEqual(TableColumnSizer.percentile(ofSorted: [], 0.95), 0)
    }

    func testThePercentileReadsTheSortedValueNotThePosition() {
        let sample: [CGFloat] = (1 ... 100).map { CGFloat($0) }.shuffled()
        XCTAssertEqual(TableColumnSizer.percentile(of: sample, 0.95), 95)
        XCTAssertEqual(TableColumnSizer.percentile(of: sample, 0.5), 50)
        XCTAssertEqual(TableColumnSizer.percentile(of: sample, 1.0), 100)
    }

    func testTheIndexNeverRunsOffTheEnd() {
        XCTAssertEqual(TableColumnSizer.percentileIndex(count: 7, percentile: 1.0), 6)
        XCTAssertEqual(TableColumnSizer.percentileIndex(count: 7, percentile: 2.0), 6)
        XCTAssertEqual(TableColumnSizer.percentileIndex(count: 7, percentile: 0), 0)
    }
}

/// The width rule against the adversarial column shapes.
final class DocumentsTableSizerWidthTests: XCTestCase {

    private let header: CGFloat = 100

    func testAColumnWithSlackNeverTruncates() {
        // 200 values of 150 pt in a column whose clamp allows 320: the column takes 150, not the
        // 96 pt type default that produced `"ful…lled"`.
        let width = TableColumnSizer.width(header: 60, cells: Array(repeating: 150, count: 200))
        XCTAssertEqual(width, 150)
    }

    func testOneFiveThousandCharacterValueDoesNotDecideTheColumn() {
        // 199 short values and one enormous one. Under `max` the column would be pinned at the
        // 320 pt clamp and push everything after it off screen; under p95 the outlier is the one
        // that truncates.
        var cells = Array(repeating: CGFloat(120), count: 199)
        cells.append(33_000)
        let width = TableColumnSizer.width(header: header, cells: cells.shuffled())
        XCTAssertEqual(width, 120)
    }

    func testTenOutliersInTwoHundredAreStillInsideTheBudget() {
        // Exactly 5 % may overflow, so ten wide values out of 200 must not move the column…
        var cells = Array(repeating: CGFloat(120), count: 190)
        cells.append(contentsOf: Array(repeating: CGFloat(300), count: 10))
        XCTAssertEqual(TableColumnSizer.width(header: header, cells: cells.shuffled()), 120)

        // …but eleven do: at that point they are no longer the tail of the distribution.
        var eleven = Array(repeating: CGFloat(120), count: 189)
        eleven.append(contentsOf: Array(repeating: CGFloat(300), count: 11))
        XCTAssertEqual(TableColumnSizer.width(header: header, cells: eleven.shuffled()), 300)
    }

    func testTwoHundredIdenticalValuesGiveExactlyThatWidth() {
        XCTAssertEqual(TableColumnSizer.width(header: 60, cells: Array(repeating: 137.2, count: 200)), 138)
    }

    func testAnAllEmptyColumnFallsBackToItsHeaderAndThenToTheFloor() {
        // Every cell empty (only the trailing gap): the header decides…
        XCTAssertEqual(TableColumnSizer.width(header: 210, cells: Array(repeating: 10, count: 200)), 210)
        // …and a short header cannot make a column narrower than the floor.
        XCTAssertEqual(TableColumnSizer.width(header: 34, cells: Array(repeating: 10, count: 200)), TableColumnSizer.minimumWidth)
    }

    func testAColumnOfNullsIsSizedByTheWordNullNotByTheType() {
        // "null" plus the trailing gap is far under the floor, so the column is the floor — not
        // the 90 pt the `null` type default used to hand out.
        let nullWidth = TableColumnSizer.width(header: 62, cells: Array(repeating: 38, count: 40))
        XCTAssertEqual(nullWidth, TableColumnSizer.minimumWidth)
    }

    func testAColumnWithNoSamplesAtAllIsSizedByItsHeader() {
        XCTAssertEqual(TableColumnSizer.width(header: 190, cells: []), 190)
        XCTAssertEqual(TableColumnSizer.width(header: 12, cells: []), TableColumnSizer.minimumWidth)
    }

    func testTheClampIsTheOnlyPlaceAColumnIsAllowedToTruncate() {
        XCTAssertEqual(TableColumnSizer.width(header: 60, cells: [5_000]), TableColumnSizer.maximumWidth)
        XCTAssertEqual(TableColumnSizer.width(header: 5_000, cells: [10]), TableColumnSizer.maximumWidth)
        XCTAssertEqual(TableColumnSizer.clamp(80), 80)
        XCTAssertEqual(TableColumnSizer.clamp(320), 320)
        XCTAssertEqual(TableColumnSizer.clamp(120.1), 121, "a fractional advance rounds up, never down")
    }

    func testTheHeaderIsAFloorNotAnAverage() {
        XCTAssertEqual(TableColumnSizer.width(header: 200, cells: [90, 90, 90]), 200)
        XCTAssertEqual(TableColumnSizer.width(header: 90, cells: [200, 200, 200]), 200)
    }
}

/// Sampling limits and the wide-character allowance.
final class DocumentsTableSizerSamplingTests: XCTestCase {

    func testTheSampleStopsAtTwoHundredRows() {
        XCTAssertEqual(TableColumnSizer.sampleRowCount(rows: 1_000_000, columns: 8), 200)
        XCTAssertEqual(TableColumnSizer.sampleRowCount(rows: 12, columns: 8), 12)
        XCTAssertEqual(TableColumnSizer.sampleRowCount(rows: 0, columns: 8), 0)
        XCTAssertEqual(TableColumnSizer.sampleRowCount(rows: 12, columns: 0), 0)
    }

    func testAVeryWideDocumentShedsRowsRatherThanBlocking() {
        // 200 × 200 is exactly the ceiling; 2 000 columns sheds rows to stay under it.
        XCTAssertEqual(TableColumnSizer.sampleRowCount(rows: 500, columns: 200), 200)
        XCTAssertEqual(TableColumnSizer.sampleRowCount(rows: 500, columns: 2_000), 20)
        XCTAssertGreaterThanOrEqual(TableColumnSizer.sampleRowCount(rows: 500, columns: 100_000), 1)
    }

    func testOnlyTheExpensiveShapesLeaveTheMainThread() {
        // Design 1a's orders page — 12 rows, 9 columns — is measured inline, which is what makes
        // the snapshots deterministic.
        XCTAssertTrue(TableColumnSizer.fitsSynchronousBudget(rows: 12, columns: 9))
        XCTAssertTrue(TableColumnSizer.fitsSynchronousBudget(rows: 50, columns: 12))
        XCTAssertTrue(TableColumnSizer.fitsSynchronousBudget(rows: 1, columns: 200))
        XCTAssertFalse(TableColumnSizer.fitsSynchronousBudget(rows: 200, columns: 200))
        XCTAssertFalse(TableColumnSizer.fitsSynchronousBudget(rows: 200, columns: 20))
    }

    func testEastAsianGlyphsCountAsTwoCells() {
        XCTAssertEqual(TableColumnSizer.displayColumns(of: "fulfilled"), 9)
        XCTAssertEqual(TableColumnSizer.displayColumns(of: ""), 0)
        XCTAssertEqual(TableColumnSizer.displayColumns(of: "A. Sørensen"), 11, "Latin-1 stays single width")
        XCTAssertEqual(TableColumnSizer.displayColumns(of: "東京都"), 6)
        XCTAssertEqual(TableColumnSizer.displayColumns(of: "東京 tokyo"), 10)
        XCTAssertEqual(TableColumnSizer.displayColumns(of: "한국어"), 6)
    }
}

/// The whole pass, over documents.
final class DocumentsTableSizerPassTests: XCTestCase {

    /// One point per character, no chip, so the arithmetic in the assertions is legible.
    private func ruler(headers: [String: CGFloat]) -> TableTextRuler {
        TableTextRuler(advance: 1, chipWidth: 0, headerWidths: headers)
    }

    private func columns(_ pairs: [(String, String)]) -> [DocumentColumn] {
        pairs.map { DocumentColumn(field: $0.0, typeHint: $0.1) }
    }

    func testEachColumnIsSizedByItsOwnContent() throws {
        // A ten-point advance, so the two columns separate above the 80 pt floor and the
        // arithmetic stays legible: `"fulfilled"` is 11 characters with its quotes.
        let documents: [BSONDocument] = (0 ..< 40).map { index in
            ["status": "fulfilled", "paid": index.isMultiple(of: 2)]
        }
        let widths = try XCTUnwrap(
            TableColumnSizer.widths(
                documents: documents,
                columns: columns([("status", "str"), ("paid", "bool")]),
                settings: DisplaySettings(),
                ruler: TableTextRuler(advance: 10, chipWidth: 0, headerWidths: ["status": 70, "paid": 60])
            )
        )
        XCTAssertEqual(widths["status"], 110 + TableMetrics.cellTrailingPadding)
        XCTAssertEqual(
            widths["paid"],
            TableColumnSizer.minimumWidth,
            "`true` / `false` is 50 pt of glyphs — a boolean column is the floor, not 96 pt of nothing"
        )
        XCTAssertEqual(widths.count, 2)
    }

    func testALongColumnIsSizedByItsContentAndAShortOneIsNot() throws {
        let long = String(repeating: "x", count: 150)
        let documents: [BSONDocument] = (0 ..< 40).map { _ in ["note": long, "n": Int32(7)] }
        let widths = try XCTUnwrap(
            TableColumnSizer.widths(
                documents: documents,
                columns: columns([("note", "str"), ("n", "int")]),
                settings: DisplaySettings(),
                ruler: ruler(headers: ["note": 60, "n": 60])
            )
        )
        // 150 characters plus the two quotes at one point each, plus the trailing gap.
        XCTAssertEqual(widths["note"], 152 + TableMetrics.cellTrailingPadding)
        XCTAssertEqual(widths["n"], TableColumnSizer.minimumWidth)
    }

    func testAValueTooLongForAnyColumnStopsAtTheClamp() throws {
        let documents: [BSONDocument] = (0 ..< 40).map { _ in ["note": String(repeating: "x", count: 5_000)] }
        let widths = try XCTUnwrap(
            TableColumnSizer.widths(
                documents: documents,
                columns: columns([("note", "str")]),
                settings: DisplaySettings(),
                ruler: TableTextRuler(advance: 7, chipWidth: 0, headerWidths: ["note": 60])
            )
        )
        XCTAssertEqual(widths["note"], TableColumnSizer.maximumWidth)
    }

    func testRowsMissingTheFieldDoNotDragASparseColumnToNothing() throws {
        // 190 rows without `note` and 10 with a long one. Counting the absent cells as
        // zero-width samples would put p95 at zero and truncate every value the column has.
        var documents: [BSONDocument] = (0 ..< 190).map { _ in ["status": "ok"] }
        documents.append(contentsOf: (0 ..< 10).map { _ in
            ["status": "ok", "note": String(repeating: "y", count: 120)] as BSONDocument
        })
        let widths = try XCTUnwrap(
            TableColumnSizer.widths(
                documents: documents,
                columns: columns([("status", "str"), ("note", "str")]),
                settings: DisplaySettings(),
                ruler: ruler(headers: ["status": 60, "note": 60])
            )
        )
        XCTAssertEqual(
            widths["note"],
            122 + TableMetrics.cellTrailingPadding,
            "the ten rows that carry the field are what sizes it"
        )
    }

    func testCancellationDiscardsThePassRatherThanReturningHalfOfIt() {
        let documents: [BSONDocument] = (0 ..< 50).map { _ in ["a": "value"] }
        let widths = TableColumnSizer.widths(
            documents: documents,
            columns: columns([("a", "str")]),
            settings: DisplaySettings(),
            ruler: ruler(headers: ["a": 60]),
            isCancelled: { true }
        )
        XCTAssertNil(widths, "a cancelled pass must not be applied to the grid that replaced it")
    }

    func testAnEmptyColumnSetIsNotAnError() throws {
        let widths = try XCTUnwrap(
            TableColumnSizer.widths(
                documents: [["a": 1]],
                columns: [],
                settings: DisplaySettings(),
                ruler: .zero
            )
        )
        XCTAssertTrue(widths.isEmpty)
    }

    func testAnEmptyPageStillSizesEveryColumnByItsHeader() throws {
        let widths = try XCTUnwrap(
            TableColumnSizer.widths(
                documents: [],
                columns: columns([("status", "str")]),
                settings: DisplaySettings(),
                ruler: ruler(headers: ["status": 145])
            )
        )
        XCTAssertEqual(widths["status"], 145)
    }

    func testTheSubDocumentChipIsPaidForInTheWidth() throws {
        let documents: [BSONDocument] = (0 ..< 10).map { _ in
            ["customer": ["name": "A. Sørensen"] as BSONDocument]
        }
        let withChip = try XCTUnwrap(
            TableColumnSizer.widths(
                documents: documents,
                columns: columns([("customer", "{ }")]),
                settings: DisplaySettings(),
                ruler: TableTextRuler(advance: 1, chipWidth: 200, headerWidths: ["customer": 60])
            )
        )
        XCTAssertEqual(
            withChip["customer"],
            200 + 11 + TableMetrics.cellTrailingPadding,
            "the `{…}` chip is part of what the cell has to fit"
        )
    }

    func testAMillionRowPageOnlyEverLooksAtTwoHundredOfThem() throws {
        // The guarantee that keeps a 1.2 M-document collection scrollable: the pass is bounded by
        // the sample, not by the page. The last row is deliberately enormous and must be ignored.
        var documents: [BSONDocument] = (0 ..< 5_000).map { _ in ["a": "short"] }
        documents[4_999] = ["a": String(repeating: "z", count: 4_000)]

        let start = Date()
        let widths = try XCTUnwrap(
            TableColumnSizer.widths(
                documents: documents,
                columns: columns([("a", "str")]),
                settings: DisplaySettings(),
                ruler: ruler(headers: ["a": 60])
            )
        )
        let elapsedMS = Date().timeIntervalSince(start) * 1_000

        XCTAssertEqual(widths["a"], TableColumnSizer.minimumWidth, "row 5 000 was never sampled")
        XCTAssertLessThan(elapsedMS, 100, "the pass took \(elapsedMS) ms — it must be bounded by the sample")
    }
}

// MARK: - Geometry (VIEW-6 horizontal virtualisation)

final class DocumentsTableGeometryTests: XCTestCase {

    private func geometry(columnCount: Int, width: CGFloat = 100, viewport: CGFloat = 500) -> TableGeometry {
        let columns = (0 ..< columnCount).map { DocumentColumn(field: "f\($0)", typeHint: "str") }
        return TableGeometry.make(columns: columns, width: { _ in width }, viewportWidth: viewport)
    }

    func testOffsetsStartAfterTheGutterAndEndAtTheTotalWidth() {
        let geometry = geometry(columnCount: 4, width: 100, viewport: 0)
        XCTAssertEqual(geometry.offsets.first, TableMetrics.gutterWidth)
        XCTAssertEqual(geometry.offsets.count, 5)
        XCTAssertEqual(geometry.totalWidth, TableMetrics.gutterWidth + 400)
    }

    func testTheLastColumnAbsorbsSlackLikeTheDesignsFinalTrack() {
        let geometry = geometry(columnCount: 3, width: 100, viewport: 800)
        XCTAssertEqual(geometry.totalWidth, 800, "the grid fills the window")
        XCTAssertEqual(geometry.widths[0], 100)
        XCTAssertEqual(geometry.widths[2], 800 - TableMetrics.gutterWidth - 200)
    }

    func testOnlyTheColumnsOnScreenAreInTheVisibleRange() {
        let geometry = geometry(columnCount: 200, width: 100, viewport: 500)
        let first = geometry.visibleColumnRange(scrollX: 0, viewportWidth: 500)
        XCTAssertEqual(first.lowerBound, 0)
        XCTAssertLessThan(first.count, 12, "500 pt of viewport plus overscan, not 200 columns")

        let deep = geometry.visibleColumnRange(scrollX: 10_000, viewportWidth: 500)
        XCTAssertGreaterThan(deep.lowerBound, 90)
        XCTAssertLessThan(deep.count, 12)
    }

    func testVirtualisedRowsHaveTheSameWidthAsCompleteOnes() {
        let geometry = geometry(columnCount: 200, width: 100, viewport: 500)
        for scroll in stride(from: CGFloat(0), through: 15_000, by: 733) {
            let range = geometry.visibleColumnRange(scrollX: scroll, viewportWidth: 500)
            let reconstructed = TableMetrics.gutterWidth
                + geometry.leadingPad(before: range)
                + geometry.widths[range].reduce(0, +)
                + geometry.trailingPad(after: range)
            XCTAssertEqual(reconstructed, geometry.totalWidth, accuracy: 0.001, "scrollX \(scroll)")
        }
    }

    func testAnEmptyColumnSetProducesAnEmptyRange() {
        let geometry = geometry(columnCount: 0)
        XCTAssertTrue(geometry.visibleColumnRange(scrollX: 0, viewportWidth: 500).isEmpty)
        XCTAssertEqual(geometry.totalWidth, TableMetrics.gutterWidth)
    }

    func testScrollingPastTheEndStillYieldsAValidRange() {
        let geometry = geometry(columnCount: 10, width: 100, viewport: 500)
        let range = geometry.visibleColumnRange(scrollX: 99_999, viewportWidth: 500)
        XCTAssertTrue(range.isEmpty || range.upperBound <= 10)
        XCTAssertLessThanOrEqual(range.lowerBound, 10)
    }
}

// MARK: - Cell rendering (VIEW-2 / VIEW-6)

final class DocumentsTableCellFormatterTests: XCTestCase {

    private let settings = DisplaySettings()

    func testTruncationKeepsBothEndsAndHitsTheLimitExactly() {
        let text = String(repeating: "a", count: 500)
        let capped = TableCellFormatter.truncate(text, limit: 41)
        XCTAssertEqual(capped.count, 41)
        XCTAssertTrue(capped.contains("…"))
        XCTAssertEqual(TableCellFormatter.truncate("short", limit: 41), "short")
        XCTAssertEqual(TableCellFormatter.truncate("", limit: 41), "")
    }

    func testTruncationNeverWalksTheWholeString() {
        // A 5 M character string: `String.count` alone would dominate a frame. The measurement is
        // the point of the test — the assertion is deliberately generous so it cannot flake, and
        // still fails by orders of magnitude if the O(n) path comes back.
        let huge = String(repeating: "x", count: 5_000_000)
        let start = Date()
        let capped = TableCellFormatter.truncate(huge, limit: 120)
        let elapsedMS = Date().timeIntervalSince(start) * 1_000
        XCTAssertEqual(capped.count, 120)
        XCTAssertLessThan(elapsedMS, 20, "truncation took \(elapsedMS) ms — it must be O(limit)")
    }

    func testStringsCarryTheirQuotesButCopyBare() {
        let render = TableCellFormatter.render("fulfilled", settings: settings)
        XCTAssertEqual(render.text, "\"fulfilled\"")
        XCTAssertEqual(render.tooltip, "fulfilled")
        XCTAssertEqual(render.token, .string)
        XCTAssertEqual(TableCellFormatter.copyText("fulfilled", settings: settings), "fulfilled")
    }

    func testQuotesCountAgainstTheCap() {
        let long = String(repeating: "z", count: 400)
        let render = TableCellFormatter.render(long, settings: settings)
        XCTAssertEqual(render.text.count, TableCellFormatter.cellLimit(settings))
    }

    func testNullIsItalicAndMissingIsBlank() {
        let null = TableCellFormatter.render(Null(), settings: settings)
        XCTAssertEqual(null.text, "null")
        XCTAssertEqual(null.token, .null)
        XCTAssertTrue(null.isItalic)

        let missing = TableCellFormatter.render(nil, settings: settings)
        XCTAssertEqual(missing.kind, .missing)
        XCTAssertEqual(missing.text, "")
        XCTAssertTrue(missing.tooltip.contains("not present"))
    }

    func testArraysRenderAsCountsAndDocumentsAsChips() {
        let array = TableCellFormatter.render(BSONDocument.array([1, 2, 3]), settings: settings)
        XCTAssertEqual(array.kind, .array(count: 3))
        XCTAssertEqual(array.text, "[3]")

        let nested: BSONDocument = ["name": "A. Sørensen", "tier": "gold"]
        let document = TableCellFormatter.render(nested, settings: settings)
        XCTAssertEqual(document.kind, .document(fieldCount: 2))
        XCTAssertEqual(document.text, "A. Sørensen", "the chip previews the identifying value")
        XCTAssertTrue(document.tooltip.contains("tier"))
    }

    func testADocumentWithNoLeadingScalarFallsBackToFieldNames() {
        let nested: BSONDocument = ["geo": ["lat": 1] as BSONDocument, "meta": ["a": 1] as BSONDocument]
        let render = TableCellFormatter.render(nested, settings: settings)
        XCTAssertEqual(render.text, "geo, meta")
    }

    func testNumericCellsAreFlaggedForRightAlignment() {
        XCTAssertTrue(TableCellFormatter.render(Int32(42), settings: settings).isNumeric)
        XCTAssertTrue(TableCellFormatter.render(3.5, settings: settings).isNumeric)
        XCTAssertFalse(TableCellFormatter.render("42", settings: settings).isNumeric)
        XCTAssertFalse(TableCellFormatter.render(true, settings: settings).isNumeric)
    }

    func testOversizedBinariesAreDescribedBySizeNotEncoded() {
        var hexSettings = DisplaySettings()
        hexSettings.binaryStyle = .hexadecimal
        let payload = Data(repeating: 0xAB, count: 200_000)
        let binary = Binary(subType: .generic, buffer: .init(data: payload))

        let start = Date()
        let render = TableCellFormatter.render(binary, settings: hexSettings)
        let elapsedMS = Date().timeIntervalSince(start) * 1_000

        XCTAssertTrue(render.text.contains("BinData"), render.text)
        XCTAssertFalse(render.text.contains("0xab"), "a 200 KB blob is never hex-encoded for a cell")
        XCTAssertLessThan(elapsedMS, 20)
    }

    func testSmallBinariesStillHonourTheSettingsStyle() {
        var hexSettings = DisplaySettings()
        hexSettings.binaryStyle = .hexadecimal
        let binary = Binary(subType: .generic, buffer: .init(data: Data([0xDE, 0xAD])))
        XCTAssertTrue(TableCellFormatter.render(binary, settings: hexSettings).text.contains("0xdead"))
    }

    @MainActor
    func testTheCacheReturnsTheSameRenderAndClearsOnInvalidate() {
        let cache = TableCellCache()
        let document: BSONDocument = ["status": "paid"]
        let first = cache.render(row: 0, field: "status", document: document, settings: settings)
        XCTAssertEqual(cache.count, 1)
        let second = cache.render(row: 0, field: "status", document: document, settings: settings)
        XCTAssertEqual(first, second)
        XCTAssertEqual(cache.count, 1, "a second read is a cache hit")
        cache.invalidate()
        XCTAssertEqual(cache.count, 0)
    }
}

// MARK: - Truncation, dates and sub-document previews (visual.html §3.1)

final class DocumentsTableCellPresentationTests: XCTestCase {

    private let settings = DisplaySettings()

    // MARK: Truncation mode

    func testOnlyObjectIdsMiddleTruncate() throws {
        let objectId = try XCTUnwrap(ObjectId("68a1f0c2000000003b9e4d1a"))
        XCTAssertEqual(
            TableCellFormatter.render(objectId, settings: settings).truncation,
            .middle,
            "the leading bytes are a timestamp and the trailing bytes a counter — both carry meaning"
        )

        for value in ["fulfilled" as Primitive, Int32(42), 3.5, true, Null(), Date()] {
            XCTAssertEqual(
                TableCellFormatter.render(value, settings: settings).truncation,
                .tail,
                "\(type(of: value)) reads left to right"
            )
        }
        XCTAssertEqual(TableCellFormatter.render(BSONDocument.array([1, 2]), settings: settings).truncation, .tail)
        XCTAssertEqual(TableCellFormatter.render(["a": 1] as BSONDocument, settings: settings).truncation, .tail)
        XCTAssertEqual(TableCellRender.empty.truncation, .tail)
    }

    func testAnObjectIdKeepsBothEndsWhicheverStyleIsSet() throws {
        var full = DisplaySettings()
        full.objectIdStyle = .full
        let objectId = try XCTUnwrap(ObjectId("68a1f0c2000000003b9e4d1a"))
        XCTAssertEqual(TableCellFormatter.render(objectId, settings: full).truncation, .middle)
        XCTAssertEqual(TableCellFormatter.render(objectId, settings: full).text, objectId.hexString)
    }

    // MARK: Dates

    func testTheGridDrawsTheMinuteAndTheTooltipKeepsTheInstant() throws {
        let date = try XCTUnwrap(KalkiFormatters.parseISO8601("2026-07-18T12:11:47Z"))
        let render = TableCellFormatter.render(date, settings: settings)

        XCTAssertEqual(render.text, "2026-07-18 12:11Z", "visual.html §3.1's own example")
        XCTAssertEqual(render.token, .date)
        XCTAssertFalse(render.text.contains("T"), "no ISO separator in a table cell")
        XCTAssertTrue(render.tooltip.hasPrefix("2026-07-18T12:11:47"), render.tooltip)
        XCTAssertGreaterThan(render.tooltip.count, render.text.count, "the full value survives in the tooltip")
    }

    func testTheCompactDateIsFixedWidthAcrossTheYear() throws {
        // Every date in a column is exactly 17 cells wide, which is what lets `placedAt` be sized
        // once and never truncate — the ISO string it replaced was 24 and middle-truncated.
        for iso in [
            "2026-01-01T00:00:00Z",
            "2026-12-31T23:59:59.999Z",
            "1970-01-01T00:00:00Z",
            "2999-06-05T09:07:00Z",
        ] {
            let date = try XCTUnwrap(KalkiFormatters.parseISO8601(iso))
            let text = TableCellFormatter.gridDateText(date, settings: settings)
            XCTAssertEqual(text.count, 17, text)
            XCTAssertTrue(text.hasSuffix("Z"), text)
        }
    }

    func testMidnightAndNoonAreNotAmbiguous() throws {
        let midnight = try XCTUnwrap(KalkiFormatters.parseISO8601("2026-07-18T00:00:00Z"))
        let noon = try XCTUnwrap(KalkiFormatters.parseISO8601("2026-07-18T12:00:00Z"))
        XCTAssertEqual(TableCellFormatter.gridDateText(midnight, settings: settings), "2026-07-18 00:00Z")
        XCTAssertEqual(TableCellFormatter.gridDateText(noon, settings: settings), "2026-07-18 12:00Z")
    }

    func testTheOtherTwoDateStylesAreLeftAlone() throws {
        let date = try XCTUnwrap(KalkiFormatters.parseISO8601("2026-07-18T12:11:47Z"))

        var local = DisplaySettings()
        local.dateStyle = .local
        let localText = TableCellFormatter.gridDateText(date, settings: local)
        XCTAssertEqual(localText.count, 16, "the same shape, minus the Z it would not have earned")
        XCTAssertFalse(localText.hasSuffix("Z"), "a local time must not claim to be UTC — \(localText)")

        var relative = DisplaySettings()
        relative.dateStyle = .relative
        let relativeText = TableCellFormatter.gridDateText(date, settings: relative)
        XCTAssertFalse(relativeText.isEmpty)
        XCTAssertFalse(relativeText.contains("2026-"), "relative stays relative — \(relativeText)")
    }

    func testTheCompactFormatterIsNotLocaleDependent() throws {
        // A `DateFormatter` without an explicit POSIX locale renders `2026-07-18` as
        // `18/07/2026` for half the planet, and the column would be sized for the wrong shape.
        XCTAssertEqual(TableDateFormatters.compactUTC.locale.identifier, "en_US_POSIX")
        XCTAssertEqual(TableDateFormatters.compactUTC.timeZone.secondsFromGMT(), 0)
        XCTAssertEqual(TableDateFormatters.compactLocal.locale.identifier, "en_US_POSIX")
    }

    // MARK: Sub-document previews

    func testAnIdentifyingKeyBeatsWhateverCameFirst() {
        let customer: BSONDocument = ["seq": Int32(0), "name": "A. Sørensen", "tier": "gold"]
        let render = TableCellFormatter.render(customer, settings: settings)
        XCTAssertEqual(render.kind, .document(fieldCount: 3))
        XCTAssertEqual(render.text, "A. Sørensen", "not `0` — this is the bug §3.1 names")
    }

    func testALeadingNumberNeverStandsInForAName() {
        // The shape that produced `{…} 0` and `{…} 1`: a counter first, the name after it.
        XCTAssertEqual(
            TableCellFormatter.documentPreview(["index": Int32(0), "label": "Warehouse A"], settings: settings),
            "Warehouse A"
        )
        XCTAssertEqual(
            TableCellFormatter.documentPreview(["qty": Int32(1), "sku": "SKU-1000"], settings: settings),
            "SKU-1000"
        )
    }

    func testAStringWinsWhenThereIsNoRecognisedKey() {
        XCTAssertEqual(
            TableCellFormatter.documentPreview(["count": Int32(4), "city": "Kyoto"], settings: settings),
            "Kyoto",
            "prose identifies, numbers do not"
        )
    }

    func testAnEmptyStringIsNotAnIdentifier() {
        XCTAssertEqual(
            TableCellFormatter.documentPreview(["blank": "", "city": "Oslo"], settings: settings),
            "Oslo"
        )
    }

    func testANumbersOnlyDocumentCarriesTheKeyWithTheNumber() {
        XCTAssertEqual(
            TableCellFormatter.documentPreview(["lat": 59.91, "lon": 10.75], settings: settings),
            "lat 59.91",
            "a naked `59.91` says nothing about what it measures"
        )
    }

    func testAnArrayShapedDocumentShowsAValueNotAnIndex() {
        // Legal BSON, and exactly what `{…} 0` looked like: keys that are only positions.
        let indexed: BSONDocument = ["0": "alpha", "1": "beta"]
        XCTAssertEqual(TableCellFormatter.documentPreview(indexed, settings: settings), "alpha")

        let numeric: BSONDocument = ["0": Int32(7), "1": Int32(8)]
        XCTAssertEqual(
            TableCellFormatter.documentPreview(numeric, settings: settings),
            "7",
            "a positional key is never used as a label — `0 7` is worse than `7`"
        )
    }

    func testADocumentWithNothingScalarStillNamesItsFields() {
        let nested: BSONDocument = ["geo": ["lat": 1] as BSONDocument, "meta": ["a": 1] as BSONDocument]
        XCTAssertEqual(TableCellFormatter.documentPreview(nested, settings: settings), "geo, meta")
        XCTAssertEqual(TableCellFormatter.documentPreview([:], settings: settings), "")
    }

    func testTheBestIdentifyingKeyWinsWhereverItSitsInTheDocument() {
        // The `$lookup` / denormalised shape: `_id` leads, as it does in almost every stored
        // sub-document. Document order would preview a raw ObjectId; preference order previews
        // the name, which is what the column is read for.
        let customer: BSONDocument = [
            "_id": ObjectId("68a1f0c2000000003b9e4d1a") ?? ObjectId(),
            "name": "A. Sørensen",
            "tier": "gold",
        ]
        XCTAssertEqual(
            TableCellFormatter.documentPreview(customer, settings: settings),
            "A. Sørensen",
            "`name` outranks `_id` whichever of the two the document happens to carry first"
        )
    }

    func testIdentifyingKeysAreRankedNotFirstComeFirstServed() {
        // Every pair below is stored worst-first, so a document-order match would return the
        // left-hand value each time.
        XCTAssertEqual(
            TableCellFormatter.documentPreview(["code": "X-1", "title": "Chief"], settings: settings),
            "Chief"
        )
        XCTAssertEqual(
            TableCellFormatter.documentPreview(["email": "a@b.c", "fullName": "Ada L."], settings: settings),
            "Ada L."
        )
        XCTAssertEqual(
            TableCellFormatter.documentPreview(["id": Int32(9), "sku": "SKU-1000"], settings: settings),
            "SKU-1000"
        )
    }

    func testTheTopRankedKeyStillWinsWhenItComesLast() {
        XCTAssertEqual(
            TableCellFormatter.documentPreview(["label": "L", "email": "a@b.c", "name": "Ada"], settings: settings),
            "Ada",
            "nothing outranks `name`, so its position in the document cannot matter"
        )
    }

    func testTheIdentifyingKeyMatchIsCaseInsensitive() {
        XCTAssertEqual(
            TableCellFormatter.documentPreview(["n": Int32(2), "displayName": "Rita"], settings: settings),
            "Rita"
        )
        XCTAssertEqual(
            TableCellFormatter.documentPreview(["n": Int32(2), "TITLE": "Chief"], settings: settings),
            "Chief"
        )
    }
}

// MARK: - Grid footer (visual.html §3)

final class DocumentsTableFooterMathTests: XCTestCase {

    func testRowCountsReadAsEnglish() {
        XCTAssertEqual(TableFooterMath.rowCountText(0), "No rows")
        XCTAssertEqual(TableFooterMath.rowCountText(1), "1 row shown")
        XCTAssertEqual(TableFooterMath.rowCountText(5), "5 rows shown")
        XCTAssertTrue(TableFooterMath.rowCountText(1_248).contains("248"), TableFooterMath.rowCountText(1_248))
    }

    func testThePagePositionCountsFromOne() {
        XCTAssertEqual(TableFooterMath.positionText(skip: 0, limit: 50, rowsOnPage: 12, hasMore: false), "end of page 1")
        XCTAssertEqual(
            TableFooterMath.positionText(skip: 0, limit: 50, rowsOnPage: 50, hasMore: true),
            "page 1 · more available"
        )
        XCTAssertEqual(TableFooterMath.positionText(skip: 100, limit: 50, rowsOnPage: 50, hasMore: false), "end of page 3")
        XCTAssertEqual(TableFooterMath.positionText(skip: 0, limit: 50, rowsOnPage: 0, hasMore: false), "no rows on this page")
    }

    func testAZeroLimitCannotDivideByZero() {
        XCTAssertEqual(TableFooterMath.positionText(skip: 0, limit: 0, rowsOnPage: 3, hasMore: false), "end of page 1")
    }

    func testMoneyIsSummedInBaseTenNotInBinary() throws {
        // Design 1a's own five rows. Summed as `Double` this is 1896.3400000000001.
        let values = ["249.90", "1180.00", "64.05", "312.40", "89.99"]
        let documents: [BSONDocument] = try values.map { ["total": try BSONBridge.makeDecimal128($0)] }
        let (total, count) = TableFooterMath.sum(documents, field: "total")
        XCTAssertEqual(count, 5)
        XCTAssertEqual(total, Decimal(string: "1896.34"))
        XCTAssertEqual(TableFooterMath.format(total), "1,896.34")
    }

    func testWholeNumbersDoNotGrowDecimals() {
        let documents: [BSONDocument] = [["n": Int32(3)], ["n": Int32(12)], ["n": 22]]
        let (total, count) = TableFooterMath.sum(documents, field: "n")
        XCTAssertEqual(count, 3)
        XCTAssertEqual(TableFooterMath.format(total), "37")
    }

    func testTextNumbersAndOtherTypesAreNeverCoerced() {
        XCTAssertNil(TableFooterMath.numericValue("12"), "a string column is not a numeric column")
        XCTAssertNil(TableFooterMath.numericValue(true))
        XCTAssertNil(TableFooterMath.numericValue(Null()))
        XCTAssertNil(TableFooterMath.numericValue(nil))
        XCTAssertNil(TableFooterMath.numericValue(Date()))
        XCTAssertNil(TableFooterMath.numericValue(Double.nan))
        XCTAssertNil(TableFooterMath.numericValue(Double.infinity))
        XCTAssertEqual(TableFooterMath.numericValue(Int32(-4)), Decimal(-4))
    }

    func testASparseColumnReportsHowManyRowsItActuallySaw() {
        let documents: [BSONDocument] = [["total": 10.0], ["other": 1], ["total": 5.0]]
        let aggregate = TableFooterMath.aggregate(documents, field: "total")
        XCTAssertEqual(aggregate?.sampleCount, 2)
        XCTAssertEqual(aggregate?.rowCount, 3)
        XCTAssertEqual(aggregate?.isComplete, false)
        XCTAssertEqual(aggregate?.text, "15")
    }

    func testAColumnWithNoNumbersGetsNoTotalRatherThanAZero() {
        let documents: [BSONDocument] = [["total": Null()], ["total": Null()]]
        XCTAssertNil(
            TableFooterMath.aggregate(documents, field: "total"),
            "a footer that prints `sum total 0` for a column of nulls is lying"
        )
        XCTAssertNil(TableFooterMath.aggregate([], field: "total"))
    }

    func testNegativeAndMixedWidthIntegersAllAddUp() {
        let documents: [BSONDocument] = [["n": Int32(-5)], ["n": 10], ["n": -2.5]]
        let (total, count) = TableFooterMath.sum(documents, field: "n")
        XCTAssertEqual(count, 3)
        XCTAssertEqual(TableFooterMath.format(total), "2.5")
    }
}

// MARK: - Field paths (CTX-5)

final class DocumentsTableFieldPathTests: XCTestCase {

    func testPlainFieldsUseDotNotation() {
        XCTAssertEqual(TableFieldPath.path(for: ["customer", "address", "city"]), "customer.address.city")
        XCTAssertEqual(TableFieldPath.path(for: "status"), "status")
    }

    func testAwkwardComponentsAreBracketQuoted() {
        XCTAssertEqual(TableFieldPath.path(for: ["customer", "ship to"]), "customer[\"ship to\"]")
        XCTAssertEqual(TableFieldPath.path(for: ["a", "b.c"]), "a[\"b.c\"]")
        XCTAssertEqual(TableFieldPath.path(for: ["0"]), "[\"0\"]")
        XCTAssertEqual(TableFieldPath.path(for: ["$set"]), "[\"$set\"]")
    }

    func testArrayIndicesUseBrackets() {
        XCTAssertEqual(TableFieldPath.appendingIndex("items", index: 2), "items[2]")
    }
}

// MARK: - Layout persistence (CTX-6)

final class DocumentsTableLayoutStoreTests: XCTestCase {

    private var suiteName = ""
    private var defaults = UserDefaults.standard

    override func setUp() {
        super.setUp()
        suiteName = "kalki.tests.table.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName) ?? .standard
    }

    override func tearDown() {
        UserDefaults.standard.removeSuite(named: suiteName)
        super.tearDown()
    }

    @MainActor
    func testLayoutRoundTripsThroughAFreshStore() {
        let key = TableLayoutStore.key(connectionID: UUID(), database: "shop", collection: "orders")
        let store = TableLayoutStore(defaults: defaults)
        XCTAssertTrue(store.layout(for: key).isDefault)

        store.save(
            TableColumnLayout(order: ["_id", "total", "status"], hidden: ["coupon"], widths: ["status": 240]),
            for: key
        )

        // A brand-new store over the same defaults is what a relaunch looks like.
        let reopened = TableLayoutStore(defaults: defaults)
        let restored = reopened.layout(for: key)
        XCTAssertEqual(restored.order, ["_id", "total", "status"])
        XCTAssertEqual(restored.hidden, ["coupon"])
        XCTAssertEqual(restored.widths["status"], 240)
    }

    @MainActor
    func testLayoutsAreScopedPerConnectionAndNamespace() {
        let store = TableLayoutStore(defaults: defaults)
        let staging = TableLayoutStore.key(connectionID: UUID(), database: "shop", collection: "orders")
        let production = TableLayoutStore.key(connectionID: UUID(), database: "shop", collection: "orders")
        let otherCollection = TableLayoutStore.key(
            connectionID: UUID(uuidString: "00000000-0000-0000-0000-000000000001") ?? UUID(),
            database: "shop",
            collection: "customers"
        )
        store.save(TableColumnLayout(hidden: ["coupon"]), for: staging)
        XCTAssertTrue(store.layout(for: production).isDefault)
        XCTAssertTrue(store.layout(for: otherCollection).isDefault)
        XCTAssertEqual(store.layout(for: staging).hidden, ["coupon"])
    }

    @MainActor
    func testResetForgetsTheStoredLayout() {
        let key = TableLayoutStore.key(connectionID: UUID(), database: "shop", collection: "orders")
        let store = TableLayoutStore(defaults: defaults)
        store.save(TableColumnLayout(hidden: ["coupon"], widths: ["status": 200]), for: key)
        store.reset(for: key)
        XCTAssertTrue(store.layout(for: key).isDefault)
        XCTAssertTrue(TableLayoutStore(defaults: defaults).layout(for: key).isDefault)
    }

    @MainActor
    func testADefaultLayoutIsNotWrittenToDisk() {
        let key = TableLayoutStore.key(connectionID: UUID(), database: "shop", collection: "orders")
        TableLayoutStore(defaults: defaults).save(TableColumnLayout(), for: key)
        XCTAssertNil(defaults.data(forKey: key), "an untouched table leaves no preference behind")
    }
}

// MARK: - Live server (VIEW-2 against real documents)

final class DocumentsTableLiveTests: XCTestCase {

    @MainActor
    func testShopOrdersProducesTheDesignsColumnSet() async throws {
        let documents = try await TestEnv.withLiveDatabase(DevServers.Seeded.shop) { database in
            try await database[DevServers.Seeded.ordersCollection].find().limit(20).drain()
        }
        let columns = DocumentsModel.columns(for: documents)
        let byField = Dictionary(uniqueKeysWithValues: columns.map { ($0.field, $0.typeHint) })

        XCTAssertEqual(columns.first?.field, "_id")
        XCTAssertEqual(byField["_id"], "oid")
        XCTAssertEqual(byField["status"], "str")
        XCTAssertEqual(byField["total"], "dec")
        XCTAssertEqual(byField["items"], "[ ]")
        XCTAssertEqual(byField["customer"], "{ }")
        XCTAssertEqual(byField["placedAt"], "date")
        XCTAssertEqual(byField["paid"], "bool")
    }

    @MainActor
    func testWideDocsStaysAWorkableColumnSet() async throws {
        let documents = try await TestEnv.withLiveDatabase(DevServers.Seeded.playground) { database in
            try await database["wide_docs"].find().limit(5).drain()
        }
        let columns = DocumentsModel.columns(for: documents)
        XCTAssertGreaterThanOrEqual(columns.count, 200)
        XCTAssertEqual(columns.first?.field, "_id")

        let geometry = TableGeometry.make(
            columns: columns,
            width: { TableColumnWidths.standardWidth(for: $0) },
            viewportWidth: 1_240
        )
        let window = geometry.visibleColumnRange(scrollX: 0, viewportWidth: 1_240)
        XCTAssertLessThan(window.count, 25, "a 200-column page renders a screenful, not the lot")
    }

    @MainActor
    func testMixedTypesRenderWithoutLosingATypeOrCrashing() async throws {
        let documents = try await TestEnv.withLiveDatabase(DevServers.Seeded.playground) { database in
            try await database["mixed_types"].find().limit(20).drain()
        }
        let columns = DocumentsModel.columns(for: documents)
        XCTAssertFalse(columns.isEmpty)

        let cache = TableCellCache()
        let settings = DisplaySettings()
        for (index, document) in documents.enumerated() {
            for column in columns {
                let render = cache.render(row: index, field: column.field, document: document, settings: settings)
                XCTAssertLessThanOrEqual(render.text.count, TableCellFormatter.cellLimit(settings))
                XCTAssertLessThanOrEqual(render.tooltip.count, TableCellFormatter.tooltipLimit)
            }
        }

        let full = try XCTUnwrap(documents.first { ($0["_id"] as? String) == "all-types" })
        let decimal = cache.render(
            row: try XCTUnwrap(documents.firstIndex { ($0["_id"] as? String) == "all-types" }),
            field: "dec",
            document: full,
            settings: settings
        )
        XCTAssertEqual(decimal.text, "1234.56789012345678901234")
        XCTAssertEqual(decimal.token, .number)
    }

    @MainActor
    func testMonsterDocumentFormatsInsideAFrameBudget() async throws {
        let documents = try await TestEnv.withLiveDatabase(DevServers.Seeded.playground) { database in
            try await database["monster"].find().limit(1).drain()
        }
        let document = try XCTUnwrap(documents.first)
        let columns = DocumentsModel.columns(for: documents)
        let cache = TableCellCache()
        let settings = DisplaySettings()

        let start = Date()
        for column in columns {
            _ = cache.render(row: 0, field: column.field, document: document, settings: settings)
        }
        let elapsedMS = Date().timeIntervalSince(start) * 1_000
        XCTAssertLessThan(elapsedMS, 50, "the 5 MB document took \(elapsedMS) ms to format")
    }
}

// MARK: - Harness runners
//
// `Support/Registry.swift` is integrator-owned (ORCHESTRATION §4), so until
// `+ DocumentsTableSelfTests.cases` / `+ DocumentsTableSnapshots.cases` land there,
// `swift run Kalki --selftest table` has nothing to run. These two tests execute exactly the same
// case lists through exactly the same runners, so the verification is real now and stays real
// after the integrator wires them up.

final class DocumentsTableHarnessTests: XCTestCase {

    @MainActor
    func testTableSelfTestsPassAgainstTheLiveServer() async throws {
        var lines: [String] = []
        let report = await SelfTestRunner.run(
            DocumentsTableSelfTests.cases,
            area: DocumentsTableSelfTests.area,
            emit: { line in lines.append(line) }
        )
        for line in lines { print(line) }
        XCTAssertEqual(report.total, DocumentsTableSelfTests.cases.count)
        XCTAssertTrue(report.allPassed, "self-test failures:\n" + lines.joined(separator: "\n"))
    }

    @MainActor
    func testEveryTableSnapshotRenders() throws {
        SnapshotRunner.prepareHeadlessAppKit()
        let directory = URL(fileURLWithPath: ".artifacts/snapshots", isDirectory: true)

        XCTAssertFalse(DocumentsTableSnapshots.cases.isEmpty)
        for snapshot in DocumentsTableSnapshots.cases {
            let url = try SnapshotRunner.write(snapshot, to: directory)
            let pixels = try SnapshotRunner.inspect(imageData: try Data(contentsOf: url))
            XCTAssertFalse(pixels.isBlank, "\(snapshot.name).png rendered blank")
            print("rendered \(url.path) (\(pixels.width)×\(pixels.height), \(pixels.distinctColors) colours)")
        }
    }

    /// The smoke steps only run inside the booted app once the integrator adds
    /// `+ DocumentsTableSmokeSteps.cases` to `Registry.smokeSteps`. Both steps are idempotent and
    /// clean up after themselves, so running them here as well is safe — and it is the only way
    /// to prove they pass before that wiring lands.
    @MainActor
    func testTableSmokeStepsPass() async throws {
        XCTAssertFalse(DocumentsTableSmokeSteps.cases.isEmpty)
        for step in DocumentsTableSmokeSteps.cases {
            do {
                try await step.run()
                print("SMOKE PASS \(step.name)")
            } catch {
                XCTFail("SMOKE STEP FAILED \(step.name): \(error)")
            }
        }
    }

    func testSnapshotNamesAreUniqueAndAreaPrefixed() {
        let names = DocumentsTableSnapshots.cases.map(\.name)
        XCTAssertEqual(Set(names).count, names.count, "duplicate snapshot names")
        for name in names {
            XCTAssertTrue(name.hasPrefix("table-"), name)
        }
        let ids = DocumentsTableSelfTests.cases.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "duplicate self-test ids")
        for testCase in DocumentsTableSelfTests.cases {
            XCTAssertEqual(testCase.area, "table")
        }
    }
}

// MARK: - Background sizing cancellation

/// `Task.detached` — used so the 40 000-cell measurement pass never blocks the main actor —
/// starts an unstructured top-level task with no parent, so cancelling the `Task` that wraps it
/// (`sizingTask?.cancel()`) never reaches it: the detached task's own `Task.isCancelled` only
/// ever reflects *its own* state, which nothing outside it can change. `remeasureColumns()` now
/// threads a manual ``DocumentsTableModel/SizingCancellationTokenForTesting`` flag through
/// instead, and these cases prove that flag is what actually gets flipped — synchronously, with
/// no run loop or timing involved — rather than only the wrapper `Task`.
@MainActor
final class DocumentsTableSizingCancellationTests: XCTestCase {

    /// 20 rows × 200 fields = 4 000 cells, comfortably clearing the 2 000-cell synchronous
    /// budget, so `remeasureColumns()` takes the background `Task.detached` path every time.
    private func manyWideDocuments(rows: Int = 20, fields: Int = 200) -> [BSONDocument] {
        (0 ..< rows).map { row in
            var document: BSONDocument = [:]
            document["_id"] = ObjectId()
            for index in 1 ... fields {
                document[String(format: "field_%03d", index)] = "row \(row) value \(index)"
            }
            return document
        }
    }

    func testAWidePageTakesTheBackgroundPathAndGetsALiveToken() {
        let (_, table) = DocumentsTablePreviewFixtures.table(documents: manyWideDocuments())
        guard let token = table.sizingCancellationTokenForTesting else {
            return XCTFail("a 20×200 page must take the background path, or this whole suite proves nothing")
        }
        XCTAssertFalse(token.isCancelled, "a freshly started pass must not already be cancelled")
    }

    /// The regression this whole file exists for: before the fix, `remeasureColumns()` only
    /// called `sizingTask?.cancel()`, so a still-running `Task.detached` from a previous page
    /// never learned about it and ran the full 40 000-cell pass to completion regardless — its
    /// result was merely discarded afterwards. The fix flips a flag that survives the detached
    /// boundary; this proves the flip happens the instant a second pass starts.
    func testStartingASecondPassCancelsTheFirstPassesToken() async {
        let (model, table) = DocumentsTablePreviewFixtures.table(documents: manyWideDocuments())
        guard let firstToken = table.sizingCancellationTokenForTesting else {
            return XCTFail("no background measurement started for a page this wide")
        }
        XCTAssertFalse(firstToken.isCancelled)

        // A second page landing (or a SET-4 display-settings change) re-runs
        // `remeasureColumns()` while the first pass may still be running.
        model.installPreviewState(
            page: QueryPage(docs: manyWideDocuments(rows: 25), executionMS: 1, page: PageSpec(skip: 0, limit: 50)),
            phase: .loaded
        )
        table.apply(page: model.page)

        XCTAssertTrue(
            firstToken.isCancelled,
            "the first pass's token must be flipped the instant a newer pass starts — this is the "
                + "channel Task.detached actually polls, unlike the outer wrapper Task"
        )

        guard let secondToken = table.sizingCancellationTokenForTesting else {
            return XCTFail("the second pass should also be a background measurement")
        }
        XCTAssertFalse(secondToken.isCancelled, "the newest pass must not start out already cancelled")

        await table.waitForColumnSizing()
        XCTAssertFalse(table.measuredWidths.isEmpty, "the surviving pass still has to land its widths")
    }

    /// `detach()` (tab close / view teardown) is the other place a measurement gets torn down,
    /// and it has to reach the same flag.
    func testDetachCancelsAnInFlightMeasurementsToken() {
        let (_, table) = DocumentsTablePreviewFixtures.table(documents: manyWideDocuments())
        guard let token = table.sizingCancellationTokenForTesting else {
            return XCTFail("no background measurement started for a page this wide")
        }
        table.detach()
        XCTAssertTrue(token.isCancelled, "detach() must reach the flag Task.detached polls, not just the wrapper Task")
    }
}
