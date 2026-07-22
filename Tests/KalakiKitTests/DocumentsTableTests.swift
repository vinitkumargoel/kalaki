import Foundation
import MongoKitten
import XCTest

@testable import KalakiKit

// MARK: - Column ordering (VIEW-2 / CTX-6)

final class TableColumnLayoutTests: XCTestCase {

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

// MARK: - Geometry (VIEW-6 horizontal virtualisation)

final class TableGeometryTests: XCTestCase {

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

final class TableCellFormatterTests: XCTestCase {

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

// MARK: - Field paths (CTX-5)

final class TableFieldPathTests: XCTestCase {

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

final class TableLayoutStoreTests: XCTestCase {

    private var suiteName = ""
    private var defaults = UserDefaults.standard

    override func setUp() {
        super.setUp()
        suiteName = "kalaki.tests.table.\(UUID().uuidString)"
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
// `swift run Kalaki --selftest table` has nothing to run. These two tests execute exactly the same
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
