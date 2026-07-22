import CoreGraphics
import Foundation
import ImageIO
import MongoKitten
import SwiftUI
import XCTest

@testable import KalakiKit

/// T21 — schema analysis (SCHEMA-1…4).
///
/// Unit coverage for the analyzer's counting rules against hand-computed expectations, the
/// filter builder, the autocomplete cache and the model's state machine; then the live
/// self-test suite and a render of every snapshot state, so `swift test --filter Schema` proves
/// the same things `--selftest schema` and `--snapshot` do.
@MainActor
final class SchemaTests: XCTestCase {

    // MARK: - Fixtures

    private func analyse(
        _ documents: [BSONDocument],
        namespace: String = "test.collection",
        options: SchemaAnalysisOptions = .default
    ) throws -> SchemaAnalysisResult {
        try SchemaAnalyzer.analyse(
            documents: documents,
            namespace: namespace,
            requestedSampleSize: documents.count,
            options: options
        )
    }

    // MARK: - Presence and type shares

    func testPresenceIsCountedAgainstTheParentContainer() throws {
        let documents: [BSONDocument] = [
            ["_id": Int32(1), "a": "x", "nested": ["deep": Int32(1)] as BSONDocument],
            ["_id": Int32(2), "a": "y", "nested": [:] as BSONDocument],
            ["_id": Int32(3), "nested": ["deep": Int32(2)] as BSONDocument],
            ["_id": Int32(4)],
        ]
        let result = try analyse(documents)

        let identifier = try XCTUnwrap(result.node(displayPath: "_id"))
        XCTAssertEqual(identifier.valueCount, 4)
        XCTAssertEqual(identifier.parentCount, 4)
        XCTAssertEqual(identifier.presenceText, "100%")

        let a = try XCTUnwrap(result.node(displayPath: "a"))
        XCTAssertEqual(a.valueCount, 2)
        XCTAssertEqual(a.presenceText, "50%")

        // `nested.deep` is a percentage of the documents that had `nested`, not of all four.
        let deep = try XCTUnwrap(result.node(displayPath: "nested.deep"))
        XCTAssertEqual(deep.parentCount, 3)
        XCTAssertEqual(deep.valueCount, 2)
        XCTAssertEqual(deep.presenceText, "66.7%")
    }

    func testMixedTypesAreFlaggedWithExactShares() throws {
        let result = try analyse(SchemaFixtures.mixedTypes(), namespace: "playground.mixed_types")

        let value = try XCTUnwrap(result.node(displayPath: "value"))
        XCTAssertTrue(value.isMixedType)
        XCTAssertEqual(Set(value.types.map(\.typeName)), ["str", "int", "date"])
        XCTAssertEqual(value.types.map(\.percentText), ["33.3%", "33.3%", "33.3%"])
        XCTAssertEqual(value.valueCount, 3)
        XCTAssertEqual(value.parentCount, 6)
        XCTAssertEqual(value.presenceText, "50%")
        XCTAssertNotNil(value.mixedTypeWarning)

        let identifier = try XCTUnwrap(result.node(displayPath: "_id"))
        XCTAssertFalse(identifier.isMixedType)
        XCTAssertEqual(
            Set(result.allNodes.filter(\.isMixedType).map(\.displayPath)),
            ["value", "arr[]"],
            "the array of heterogeneous elements is a mixed-type node too"
        )
    }

    func testTypeSharesUseThePrdColourTokens() throws {
        let result = try analyse(SchemaFixtures.mixedTypes())
        let value = try XCTUnwrap(result.node(displayPath: "value"))
        let tokens = Dictionary(uniqueKeysWithValues: value.types.map { ($0.typeName, $0.colorToken) })
        XCTAssertEqual(tokens["str"], .string)
        XCTAssertEqual(tokens["int"], .number)
        XCTAssertEqual(tokens["date"], .date)
        XCTAssertEqual(Theme.color(for: .string), Theme.bsonString)
        XCTAssertEqual(Theme.color(for: .number), Theme.bsonNumber)
        XCTAssertEqual(Theme.color(for: .date), Theme.bsonDate)
    }

    // MARK: - Arrays

    func testArraysAreAnalysedElementWiseWithQueryShapedPaths() throws {
        let documents: [BSONDocument] = [
            ["items": Document.array([
                ["sku": "A", "qty": Int32(1)] as BSONDocument,
                ["sku": "B", "qty": Int32(2)] as BSONDocument,
            ])],
            ["items": Document.array([["sku": "C", "qty": Int32(3)] as BSONDocument])],
            ["items": Document.array([])],
        ]
        let result = try analyse(documents)

        let items = try XCTUnwrap(result.node(displayPath: "items"))
        XCTAssertEqual(items.types.map(\.typeName), ["[ ]"])

        let elements = try XCTUnwrap(result.node(displayPath: "items[]"))
        XCTAssertEqual(elements.kind, .arrayElement)
        XCTAssertEqual(elements.parentCount, 3, "three arrays observed")
        XCTAssertEqual(elements.valueCount, 3, "three elements across those arrays")
        XCTAssertEqual(elements.nonEmptyParentCount, 2)
        XCTAssertEqual(elements.averagePerParentText, "1.0 avg")

        let sku = try XCTUnwrap(result.node(displayPath: "items[].sku"))
        XCTAssertEqual(sku.queryPath, "items.sku", "filters address array subdocuments without the [] segment")
        XCTAssertEqual(sku.parentCount, 3)
        XCTAssertEqual(sku.presenceText, "100%")
    }

    // MARK: - SCHEMA-3

    func testNumericAndDateRangesAndLowCardinalityValues() throws {
        let documents: [BSONDocument] = [
            ["n": Int32(5), "when": Date(timeIntervalSince1970: 100), "status": "a"],
            ["n": 12.5, "when": Date(timeIntervalSince1970: 900), "status": "b"],
            ["n": Int32(-3), "when": Date(timeIntervalSince1970: 500), "status": "a"],
        ]
        let result = try analyse(documents)

        let n = try XCTUnwrap(result.node(displayPath: "n"))
        let range = try XCTUnwrap(n.numericRange)
        XCTAssertEqual(range.minimum.exactDisplay, "-3")
        XCTAssertEqual(range.maximum.exactDisplay, "12.5")

        let when = try XCTUnwrap(result.node(displayPath: "when"))
        let dates = try XCTUnwrap(when.dateRange)
        XCTAssertEqual(dates.minimum.exactDisplay, KalakiFormatters.iso8601.string(from: Date(timeIntervalSince1970: 100)))
        XCTAssertEqual(dates.maximum.exactDisplay, KalakiFormatters.iso8601.string(from: Date(timeIntervalSince1970: 900)))

        let status = try XCTUnwrap(result.node(displayPath: "status"))
        XCTAssertEqual(status.distinctCount, 2)
        XCTAssertEqual(status.topValues.map(\.value.exactDisplay), ["a", "b"])
        XCTAssertEqual(status.topValues.map(\.count), [2, 1])
        XCTAssertEqual(status.topValues.first?.percentText, "66.7%")
    }

    func testHighCardinalityFieldsStopTrackingDistinctValues() throws {
        let documents = (0 ..< 200).map { index -> BSONDocument in ["id": "value-\(index)"] }
        let result = try analyse(documents)
        let field = try XCTUnwrap(result.node(displayPath: "id"))
        XCTAssertNil(field.distinctCount, "distinct tracking must give up on a high-cardinality field")
        XCTAssertTrue(field.topValues.isEmpty)
        XCTAssertFalse(field.sampleValues.isEmpty, "sample values are still shown")
        XCTAssertLessThanOrEqual(field.sampleValues.count, 12)
    }

    // MARK: - Defensive caps (VIEW-6 spirit)

    func testDepthCapStopsTheWalkAndReportsTruncation() throws {
        var document: BSONDocument = ["leaf": "bottom"]
        for level in 0 ..< 40 {
            document = ["level\(level)": document]
        }
        let result = try analyse([document])
        XCTAssertTrue(result.truncated)
        let deepest = result.allNodes.map(\.depth).max() ?? 0
        XCTAssertLessThanOrEqual(deepest, SchemaAnalysisOptions.default.maximumDepth)
    }

    func testWidthCapBoundsTheFieldCount() throws {
        var document: BSONDocument = [:]
        for index in 0 ..< 400 { document["field\(index)"] = Int32(index) }
        let options = SchemaAnalysisOptions(maximumFieldsPerLevel: 64)
        let result = try SchemaAnalyzer.analyse(
            documents: [document],
            namespace: "test.wide",
            requestedSampleSize: 1,
            options: options
        )
        XCTAssertEqual(result.fields.count, 64)
        XCTAssertTrue(result.truncated)
    }

    func testArrayElementCapIsRespected() throws {
        let values = (0 ..< 500).map { Int32($0) as Primitive }
        let options = SchemaAnalysisOptions(maximumArrayElementsPerValue: 10)
        let result = try SchemaAnalyzer.analyse(
            documents: [["list": Document.array(values)]],
            namespace: "test.arrays",
            requestedSampleSize: 1,
            options: options
        )
        let elements = try XCTUnwrap(result.node(displayPath: "list[]"))
        XCTAssertEqual(elements.valueCount, 10)
        XCTAssertTrue(result.truncated)
    }

    func testCancellationStopsTheWalk() async {
        let documents = SchemaFixtures.orders(count: 400)
        let task = Task {
            try SchemaAnalyzer.analyse(documents: documents, namespace: "shop.orders", requestedSampleSize: 400)
        }
        task.cancel()
        do {
            _ = try await task.value
        } catch is CancellationError {
            return
        } catch {
            XCTFail("unexpected error \(error)")
        }
        // Finishing before the cancellation lands is legitimate for a tiny sample; the analyzer
        // simply must not hang or crash.
    }

    // MARK: - SCHEMA-4 filters

    func testFiltersRoundTripThroughTheQueryBarParser() throws {
        let result = try analyse(SchemaFixtures.orders(count: 20), namespace: "shop.orders")
        let status = try XCTUnwrap(result.node(displayPath: "status"))
        let sample = try XCTUnwrap(status.sampleValues.first)

        let equals = try XCTUnwrap(SchemaQueryAction.equals(path: status.queryPath, value: sample))
        XCTAssertEqual(try BSONBridge.parseRelaxed(equals.filterText), equals.filter)

        let exists = SchemaQueryAction.exists(path: "coupon")
        XCTAssertEqual(exists.filterText, "{\"coupon\":{\"$exists\":true}}")
        XCTAssertEqual(try BSONBridge.parseRelaxed(exists.filterText), exists.filter)

        let missing = SchemaQueryAction.missing(path: "coupon")
        XCTAssertEqual(try BSONBridge.parseRelaxed(missing.filterText), missing.filter)

        let share = try XCTUnwrap(status.types.first)
        let typed = SchemaQueryAction.type(path: status.queryPath, share: share)
        XCTAssertEqual(typed.filterText, "{\"status\":{\"$type\":\"string\"}}")
        XCTAssertEqual(try BSONBridge.parseRelaxed(typed.filterText), typed.filter)
    }

    func testObjectIdAndDateFiltersUseShellLiterals() throws {
        let result = try analyse(SchemaFixtures.orders(count: 5), namespace: "shop.orders")
        let identifier = try XCTUnwrap(result.node(displayPath: "_id"))
        let sample = try XCTUnwrap(identifier.sampleValues.first)
        let action = try XCTUnwrap(SchemaQueryAction.equals(path: "_id", value: sample))
        XCTAssertTrue(action.filterText.contains("ObjectId("), action.filterText)
        XCTAssertEqual(try BSONBridge.parseRelaxed(action.filterText), action.filter)

        let placed = try XCTUnwrap(result.node(displayPath: "placedAt"))
        let date = try XCTUnwrap(placed.sampleValues.first)
        let dateAction = try XCTUnwrap(SchemaQueryAction.equals(path: "placedAt", value: date))
        XCTAssertTrue(dateAction.filterText.contains("ISODate("), dateAction.filterText)
    }

    func testRowActionsOfferExistsMissingAndEveryType() throws {
        let result = try analyse(SchemaFixtures.mixedTypes())
        let value = try XCTUnwrap(result.node(displayPath: "value"))
        let actions = SchemaQueryAction.actions(for: value)
        XCTAssertEqual(actions.filter { $0.shape == .exists }.count, 1)
        XCTAssertEqual(actions.filter { $0.shape == .missing }.count, 1, "a 50 % field offers the complement")
        XCTAssertEqual(actions.filter { $0.shape == .type }.count, 3)

        let identifier = try XCTUnwrap(result.node(displayPath: "_id"))
        XCTAssertTrue(
            SchemaQueryAction.actions(for: identifier).allSatisfy { $0.shape != .missing },
            "a field present in every document must not offer a $exists:false filter"
        )
    }

    // MARK: - Handoff

    func testHandoffQueuesUntilTheDocumentsModuleInstallsItself() throws {
        SchemaQueryHandoff.reset()
        defer { SchemaQueryHandoff.reset() }

        let connectionID = UUID()
        let request = SchemaQueryHandoff.Request(
            connectionID: connectionID,
            database: "shop",
            collection: "orders",
            filter: SchemaQueryBuilder.exists(path: "coupon"),
            path: "coupon"
        )
        XCTAssertFalse(SchemaQueryHandoff.send(request), "no Documents module is installed")
        XCTAssertEqual(SchemaQueryHandoff.lastRequest?.id, request.id)

        let drained = SchemaQueryHandoff.takePending(connectionID: connectionID, database: "shop", collection: "orders")
        XCTAssertEqual(drained?.id, request.id)
        XCTAssertNil(SchemaQueryHandoff.takePending(connectionID: connectionID, database: "shop", collection: "orders"))

        var received: SchemaQueryHandoff.Request?
        SchemaQueryHandoff.seedDocumentsFilter = { received = $0 }
        XCTAssertTrue(SchemaQueryHandoff.send(request))
        XCTAssertEqual(received?.filterText, request.filterText)
        XCTAssertTrue(SchemaQueryHandoff.pending.isEmpty)
    }

    // MARK: - Autocomplete cache (QRY-5)

    func testCachePublishesFieldPathsForAutocomplete() throws {
        let cache = SchemaCache()
        let connectionID = UUID()
        let result = try analyse(SchemaFixtures.orders(count: 30), namespace: "shop.orders")
        cache.store(result, connectionID: connectionID)

        let paths = cache.fieldPaths(connectionID: connectionID, namespace: "shop.orders")
        XCTAssertTrue(paths.contains("customer.address.city"))
        XCTAssertTrue(paths.contains("items.sku"))
        XCTAssertFalse(paths.contains { $0.contains("[]") }, "cached paths must be filter-shaped")

        let completions = cache.completions(connectionID: connectionID, namespace: "shop.orders", prefix: "cust")
        XCTAssertFalse(completions.isEmpty)
        XCTAssertEqual(completions.first?.path, "customer")
        XCTAssertTrue(completions.allSatisfy { $0.path.contains("cust") })

        XCTAssertTrue(
            cache.completions(connectionID: UUID(), namespace: "shop.orders", prefix: "cust").isEmpty,
            "another connection's schema must not leak"
        )

        cache.forget(connectionID: connectionID)
        XCTAssertTrue(cache.fieldPaths(connectionID: connectionID, namespace: "shop.orders").isEmpty)
    }

    // MARK: - Model state machine

    private func model(
        documents: [BSONDocument],
        totalCount: Int64? = nil,
        sampleError: KalakiError? = nil,
        delay: UInt64 = 0,
        database: String = "shop",
        collection: String = "orders"
    ) -> SchemaAnalysisModel {
        SchemaAnalysisModel(
            connectionID: UUID(),
            database: database,
            collection: collection,
            source: SchemaFixtures.Source(
                documents: documents,
                totalCount: totalCount,
                sampleError: sampleError,
                delayNanoseconds: delay
            ),
            cache: SchemaCache()
        )
    }

    func testModelLoadsAndSummarisesAnalysis() async throws {
        let model = model(documents: SchemaFixtures.orders(count: 50), totalCount: 1_248_003)
        model.sampleSizeText = "50"
        await model.analyzeAndWait()

        XCTAssertEqual(model.phase, .loaded)
        let result = try XCTUnwrap(model.result)
        XCTAssertEqual(result.sampledDocumentCount, 50)
        XCTAssertTrue(result.summaryText.hasPrefix("Analyzed 50 docs · "))
        XCTAssertTrue(result.confidenceText.contains("estimate"))
        XCTAssertFalse(model.visibleRows.isEmpty)
        XCTAssertEqual(model.tabStatusText, result.summaryText)
        XCTAssertEqual(model.supportedTabActions(), [.refresh])
    }

    func testModelClampsTheSampleAndSaysSo() async throws {
        let model = model(documents: SchemaFixtures.mixedTypes(), totalCount: 6, database: "playground", collection: "mixed_types")
        model.sampleSizeText = "1000"
        await model.analyzeAndWait()

        let result = try XCTUnwrap(model.result)
        XCTAssertEqual(result.requestedSampleSize, 1_000)
        XCTAssertEqual(result.effectiveSampleSize, 6)
        let note = try XCTUnwrap(model.infoNote)
        XCTAssertTrue(note.contains("sampled all of them"), note)
        XCTAssertTrue(result.confidenceText.contains("exact"), result.confidenceText)
    }

    func testModelReportsAnEmptyCollection() async {
        let model = model(documents: [], totalCount: 0, database: "playground", collection: "empty_collection")
        await model.analyzeAndWait()
        XCTAssertEqual(model.phase, .empty)
        XCTAssertNil(model.result)
        XCTAssertNil(model.errorText)
    }

    func testModelSurfacesServerErrors() async {
        let model = model(
            documents: [],
            totalCount: 10,
            sampleError: .permissionDenied("not authorized on shop to execute command")
        )
        await model.analyzeAndWait()
        XCTAssertEqual(model.phase, .failed)
        let text = model.errorText ?? ""
        XCTAssertTrue(text.contains("not authorized"), text)
        XCTAssertNotNil(model.errorDetail)
    }

    func testModelCancelsARunInFlight() async {
        let model = model(documents: SchemaFixtures.orders(count: 20), delay: 400_000_000)
        model.analyze()
        XCTAssertTrue(model.isRunning)
        try? await Task.sleep(nanoseconds: 20_000_000)
        model.cancel()
        XCTAssertFalse(model.isRunning)
        XCTAssertEqual(model.phase, .idle)
        XCTAssertNil(model.result)
    }

    func testInvalidSampleSizeDisablesAnalysis() {
        let model = model(documents: [])
        model.sampleSizeText = "lots"
        XCTAssertNil(model.sampleSize)
        XCTAssertFalse(model.canAnalyze)
        XCTAssertNotNil(model.sampleSizeError)
        model.sampleSizeText = "0"
        XCTAssertFalse(model.canAnalyze)
        model.sampleSizeText = "1,000"
        XCTAssertEqual(model.sampleSize, 1_000)
        XCTAssertTrue(model.canAnalyze)
    }

    func testExpansionAndSelection() async throws {
        let model = model(documents: SchemaFixtures.orders(count: 20))
        model.sampleSizeText = "20"
        await model.analyzeAndWait()
        let result = try XCTUnwrap(model.result)

        XCTAssertTrue(model.expandedPaths.contains("customer"))
        let customer = try XCTUnwrap(result.node(displayPath: "customer"))
        model.toggleExpansion(customer)
        XCTAssertFalse(model.expandedPaths.contains("customer"))
        XCTAssertFalse(model.visibleRows.contains { $0.displayPath == "customer.address" })

        model.expandAll()
        XCTAssertTrue(model.visibleRows.contains { $0.displayPath == "customer.address.city" })
        model.collapseAll()
        XCTAssertEqual(model.visibleRows.count, result.fields.count)

        let status = try XCTUnwrap(result.node(displayPath: "status"))
        model.select(status)
        XCTAssertEqual(model.selectedNode?.displayPath, "status")
        model.select(status)
        XCTAssertNil(model.selectedNode)
    }

    func testQueryActionFallsBackToTheClipboardWithoutADocumentsModule() async throws {
        SchemaQueryHandoff.reset()
        defer { SchemaQueryHandoff.reset() }
        let model = model(documents: SchemaFixtures.orders(count: 20))
        model.sampleSizeText = "20"
        await model.analyzeAndWait()
        let status = try XCTUnwrap(model.result?.node(displayPath: "status"))
        let action = SchemaQueryAction.exists(path: status.queryPath)

        model.run(action)
        XCTAssertEqual(SchemaQueryHandoff.lastRequest?.filterText, action.filterText)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), action.filterText)
    }

    // MARK: - Formatting

    func testPercentAndDurationFormatting() {
        XCTAssertEqual(SchemaFormat.percent(1), "100%")
        XCTAssertEqual(SchemaFormat.percent(0.6666666), "66.7%")
        XCTAssertEqual(SchemaFormat.percent(0.5), "50%")
        XCTAssertEqual(SchemaFormat.percent(0.05), "5%")
        XCTAssertEqual(SchemaFormat.percent(0.0001), "<0.1%")
        XCTAssertEqual(SchemaFormat.percent(0), "0%")
        XCTAssertEqual(SchemaFormat.duration(842), "842 ms")
        XCTAssertEqual(SchemaFormat.duration(1_234), "1.2 s")
    }

    func testTypeVocabularyCoversEveryBridgeTypeName() {
        for (typeName, alias) in [
            ("oid", "objectId"), ("str", "string"), ("int", "int"), ("long", "long"),
            ("dbl", "double"), ("dec", "decimal"), ("bool", "bool"), ("date", "date"),
            ("null", "null"), ("regex", "regex"), ("ts", "timestamp"), ("code", "javascript"),
            ("bin", "binData"), ("{ }", "object"), ("[ ]", "array"),
        ] {
            XCTAssertEqual(SchemaTypeVocabulary.mongoAlias(for: typeName), alias)
        }
    }

    // MARK: - Live self-tests

    /// The cases `swift run Kalaki --selftest schema` runs once the integrator adds
    /// `SchemaSelfTests.cases` to `Registry.selfTests`. Executing them here proves they are real
    /// checks against the live server, not declarations.
    func testSchemaSelfTestsPassAgainstTheLiveServer() async throws {
        var lines: [String] = []
        let report = await SelfTestRunner.run(
            SchemaSelfTests.cases,
            area: SchemaSelfTests.area,
            emit: { lines.append($0) }
        )
        for line in lines { print(line) }
        XCTAssertEqual(report.total, SchemaSelfTests.cases.count)
        XCTAssertTrue(report.allPassed, lines.joined(separator: "\n"))
    }

    /// The steps `KALAKI_SMOKE=1 swift run Kalaki` runs.
    func testSchemaSmokeStepsPass() async throws {
        SchemaModule.install()
        for step in SchemaSmokeSteps.cases {
            try await step.run()
        }
    }

    // MARK: - Snapshots

    func testEverySchemaSnapshotRenders() throws {
        XCTAssertEqual(
            Set(SchemaSnapshots.cases.map(\.name)).count,
            SchemaSnapshots.cases.count,
            "snapshot names must be unique"
        )
        let directory = KalakiVersions.sourceRoot
            .appendingPathComponent(".artifacts/snapshots", isDirectory: true)
        for snapshot in SchemaSnapshots.cases {
            let data = try SnapshotRunner.renderPNG(snapshot)
            let pixels = try SnapshotRunner.inspect(imageData: data)
            XCTAssertFalse(pixels.isBlank, "\(snapshot.name) rendered blank")
            XCTAssertGreaterThan(pixels.distinctColors, 16, "\(snapshot.name) looks empty")
            XCTAssertEqual(pixels.width, Int(snapshot.size.width * SnapshotRunner.defaultScale))
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: directory.appendingPathComponent(snapshot.name).appendingPathExtension("png"))

            // A whole-image check passes even when only the toolbar and column header drew, which
            // is exactly what `ImageRenderer` does to a `ScrollView`. The states that must show a
            // field tree are re-measured below the header band.
            guard Self.treeBearingSnapshots.contains(snapshot.name) else { continue }
            let body = try Self.crop(data, keepingBottomFraction: 0.55)
            XCTAssertGreaterThan(
                body.distinctColors, 12,
                "\(snapshot.name) drew chrome but no field rows"
            )
        }
    }

    /// Snapshot states whose body must contain analyzed field rows, not just chrome.
    private static let treeBearingSnapshots: Set<String> = [
        "schema-loaded",
        "schema-expanded-nested",
        "schema-mixed-types",
        "schema-clamped-note",
    ]

    /// Re-measures only the bottom `fraction` of a rendered PNG.
    private static func crop(_ data: Data, keepingBottomFraction fraction: Double) throws -> SnapshotPixels {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw SnapshotError.imageNotDecodable
        }
        let height = Int(Double(image.height) * fraction)
        let rect = CGRect(x: 0, y: image.height - height, width: image.width, height: height)
        guard let cropped = image.cropping(to: rect) else { throw SnapshotError.imageNotDecodable }
        return try SnapshotRunner.inspect(image: cropped)
    }
}

