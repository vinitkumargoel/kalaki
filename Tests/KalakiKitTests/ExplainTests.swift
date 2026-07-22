import Foundation
import MongoKitten
import XCTest

@testable import KalakiKit

// MARK: - Parsing captured replies (EXPLAIN-1/2)

/// The interpretation layer is pure, so it is tested against replies captured verbatim from the
/// seeded dev server rather than through the UI.
final class ExplainParserTests: XCTestCase {

    // `db.orders.find({status:"pending"}).sort({placedAt:-1}).limit(20).explain("executionStats")`
    private var indexedReply: BSONDocument {
        [
            "explainVersion": "1",
            "queryPlanner": [
                "namespace": "shop.orders",
                "winningPlan": [
                    "stage": "LIMIT",
                    "limitAmount": 20,
                    "inputStage": [
                        "stage": "FETCH",
                        "inputStage": [
                            "stage": "IXSCAN",
                            "keyPattern": ["status": 1, "placedAt": -1] as BSONDocument,
                            "indexName": "status_1_placedAt_-1",
                        ] as BSONDocument,
                    ] as BSONDocument,
                ] as BSONDocument,
                "rejectedPlans": Document.array([
                    [
                        "stage": "LIMIT",
                        "inputStage": [
                            "stage": "FETCH",
                            "inputStage": [
                                "stage": "IXSCAN",
                                "keyPattern": ["placedAt": -1] as BSONDocument,
                                "indexName": "placedAt_-1",
                            ] as BSONDocument,
                        ] as BSONDocument,
                    ] as Document,
                ]),
            ] as BSONDocument,
            "executionStats": [
                "executionSuccess": true,
                "nReturned": 20,
                "executionTimeMillis": 2,
                "totalKeysExamined": 20,
                "totalDocsExamined": 20,
                "executionStages": [
                    "stage": "LIMIT",
                    "nReturned": 20,
                    "executionTimeMillisEstimate": 0,
                    "inputStage": [
                        "stage": "FETCH",
                        "nReturned": 20,
                        "docsExamined": 20,
                        "inputStage": [
                            "stage": "IXSCAN",
                            "nReturned": 20,
                            "keysExamined": 20,
                            "indexName": "status_1_placedAt_-1",
                            "keyPattern": ["status": 1, "placedAt": -1] as BSONDocument,
                        ] as BSONDocument,
                    ] as BSONDocument,
                ] as BSONDocument,
            ] as BSONDocument,
            "serverInfo": ["version": "7.0.14"] as BSONDocument,
            "ok": 1.0,
        ]
    }

    // `db.orders.find({"customer.tier":"gold"}).limit(50).explain("executionStats")`
    private var scanReply: BSONDocument {
        [
            "queryPlanner": [
                "namespace": "shop.orders",
                "winningPlan": [
                    "stage": "LIMIT",
                    "inputStage": [
                        "stage": "COLLSCAN",
                        "filter": ["customer.tier": ["$eq": "gold"] as BSONDocument] as BSONDocument,
                    ] as BSONDocument,
                ] as BSONDocument,
                "rejectedPlans": Document.array([]),
            ] as BSONDocument,
            "executionStats": [
                "executionSuccess": true,
                "nReturned": 50,
                "executionTimeMillis": 4,
                "totalKeysExamined": 0,
                "totalDocsExamined": 288,
                "executionStages": [
                    "stage": "LIMIT",
                    "nReturned": 50,
                    "inputStage": [
                        "stage": "COLLSCAN",
                        "nReturned": 50,
                        "docsExamined": 288,
                    ] as BSONDocument,
                ] as BSONDocument,
            ] as BSONDocument,
        ]
    }

    func testFindPlanIsFlattenedRootFirst() {
        let plan = ExplainParser.parse(indexedReply)
        XCTAssertEqual(plan.kind, .find)
        XCTAssertEqual(plan.namespace, "shop.orders")
        XCTAssertEqual(plan.stages.map(\.name), ["LIMIT", "FETCH", "IXSCAN"])
        XCTAssertEqual(plan.stages.map(\.depth), [0, 1, 2])
        XCTAssertEqual(plan.stages.map(\.id), ["0", "0.0", "0.0.0"])
        XCTAssertEqual(plan.serverVersion, "7.0.14")
    }

    func testSummaryReadsLeafFirst() {
        XCTAssertEqual(ExplainParser.parse(indexedReply).summary, "IXSCAN → FETCH → LIMIT")
        XCTAssertEqual(ExplainParser.parse(scanReply).summary, "COLLSCAN → LIMIT")
        XCTAssertEqual(ExplainParser.summarise(stageNames: []), "—")
    }

    func testExecutionCountersComeFromTheExecutionTree() {
        let plan = ExplainParser.parse(indexedReply)
        XCTAssertEqual(plan.metrics.nReturned, 20)
        XCTAssertEqual(plan.metrics.docsExamined, 20)
        XCTAssertEqual(plan.metrics.keysExamined, 20)
        XCTAssertEqual(plan.metrics.executionMS, 2)
        XCTAssertTrue(plan.metrics.executionSucceeded)

        let scan = plan.stages.first { $0.name == "IXSCAN" }
        XCTAssertEqual(scan?.keysExamined, 20)
        XCTAssertEqual(scan?.indexName, "status_1_placedAt_-1")
    }

    func testCollectionScanIsDetectedAndUsesNoIndex() {
        let plan = ExplainParser.parse(scanReply)
        XCTAssertTrue(plan.hasCollectionScan)
        XCTAssertNil(plan.primaryIndexName)
        XCTAssertTrue(plan.indexNames.isEmpty)
        XCTAssertEqual(plan.metrics.keysExamined, 0)
        XCTAssertEqual(plan.metrics.docsExamined, 288)
    }

    func testIndexedPlanIsNotReportedAsAScan() {
        let plan = ExplainParser.parse(indexedReply)
        XCTAssertFalse(plan.hasCollectionScan)
        XCTAssertEqual(plan.primaryIndexName, "status_1_placedAt_-1")
    }

    func testRejectedPlansAreSummarisedWithTheirIndexes() {
        let plan = ExplainParser.parse(indexedReply)
        XCTAssertEqual(plan.rejectedPlans.count, 1)
        XCTAssertEqual(plan.rejectedPlans.first?.summary, "IXSCAN → FETCH → LIMIT")
        XCTAssertEqual(plan.rejectedPlans.first?.indexNames, ["placedAt_-1"])
        XCTAssertTrue(ExplainParser.parse(scanReply).rejectedPlans.isEmpty)
    }

    func testSBEWinningPlanIsUnwrapped() {
        // MongoDB 6+ with the slot-based engine nests the classic plan under `queryPlan`.
        let reply: BSONDocument = [
            "queryPlanner": [
                "namespace": "shop.orders",
                "winningPlan": [
                    "queryPlan": [
                        "stage": "FETCH",
                        "inputStage": [
                            "stage": "IXSCAN",
                            "indexName": "status_1",
                        ] as BSONDocument,
                    ] as BSONDocument,
                    "slotBasedPlan": ["stages": "…"] as BSONDocument,
                ] as BSONDocument,
            ] as BSONDocument,
        ]
        let plan = ExplainParser.parse(reply)
        XCTAssertEqual(plan.stages.map(\.name), ["FETCH", "IXSCAN"])
        XCTAssertEqual(plan.primaryIndexName, "status_1")
    }

    func testShardedPlansFlattenEveryShard() {
        let reply: BSONDocument = [
            "queryPlanner": [
                "namespace": "shop.orders",
                "winningPlan": [
                    "stage": "SHARD_MERGE",
                    "shards": Document.array([
                        ["stage": "COLLSCAN"] as Document,
                        ["stage": "IXSCAN", "indexName": "a_1"] as Document,
                    ]),
                ] as BSONDocument,
            ] as BSONDocument,
        ]
        let plan = ExplainParser.parse(reply)
        XCTAssertEqual(plan.stages.map(\.name), ["SHARD_MERGE", "COLLSCAN", "IXSCAN"])
        XCTAssertEqual(plan.stages.map(\.depth), [0, 1, 1])
        XCTAssertTrue(plan.hasCollectionScan)
    }

    func testAggregationExplainKeepsPipelineOutputAsTheReturnedCount() {
        let reply: BSONDocument = [
            "stages": Document.array([
                [
                    "$cursor": [
                        "queryPlanner": [
                            "namespace": "shop.orders",
                            "winningPlan": ["stage": "COLLSCAN"] as BSONDocument,
                        ] as BSONDocument,
                        "executionStats": [
                            "executionSuccess": true,
                            "nReturned": 1_200_000,
                            "totalDocsExamined": 1_200_000,
                            "totalKeysExamined": 0,
                            "executionTimeMillis": 900,
                        ] as BSONDocument,
                    ] as Document,
                    "nReturned": 1_200_000,
                    "executionTimeMillisEstimate": 900,
                ] as Document,
                [
                    "$group": ["_id": "$customer.tier"] as Document,
                    "nReturned": 4,
                    "executionTimeMillisEstimate": 940,
                ] as Document,
                [
                    "$sort": ["sortKey": ["n": -1] as BSONDocument] as Document,
                    "nReturned": 4,
                    "executionTimeMillisEstimate": 940,
                ] as Document,
            ]),
        ]
        let plan = ExplainParser.parse(reply)
        XCTAssertEqual(plan.kind, .aggregate)
        XCTAssertEqual(plan.namespace, "shop.orders")
        XCTAssertEqual(plan.stages.map(\.name), ["$cursor", "COLLSCAN", "$group", "$sort"])
        // The pipeline's own output, not the cursor's 1.2 M.
        XCTAssertEqual(plan.metrics.nReturned, 4)
        XCTAssertEqual(plan.metrics.docsExamined, 1_200_000)
        XCTAssertEqual(plan.metrics.executionMS, 940)
        XCTAssertTrue(plan.hasCollectionScan)
        XCTAssertTrue(plan.hasBlockingSort)
    }

    func testFailedExecutionIsCarriedThrough() {
        let reply: BSONDocument = [
            "queryPlanner": ["namespace": "shop.orders"] as BSONDocument,
            "executionStats": [
                "executionSuccess": false,
                "errorMessage": "operation exceeded time limit",
                "nReturned": 0,
            ] as BSONDocument,
        ]
        let plan = ExplainParser.parse(reply)
        XCTAssertFalse(plan.metrics.executionSucceeded)
        XCTAssertEqual(plan.metrics.executionFailureMessage, "operation exceeded time limit")
    }

    func testAnEmptyReplyDegradesInsteadOfCrashing() {
        let plan = ExplainParser.parse([:])
        XCTAssertTrue(plan.stages.isEmpty)
        XCTAssertNil(plan.namespace)
        XCTAssertNil(plan.metrics.nReturned)
        XCTAssertEqual(plan.summary, "—")
        XCTAssertFalse(plan.hasCollectionScan)
    }
}

// MARK: - Metrics & formatting

final class ExplainMetricsTests: XCTestCase {

    func testRatioIsExaminedOverReturned() {
        var metrics = ExplainMetrics(nReturned: 50, docsExamined: 288, keysExamined: 0)
        XCTAssertEqual(metrics.examinedToReturnedRatio ?? 0, 5.76, accuracy: 0.001)
        XCTAssertEqual(metrics.ratioText, "5.8×")

        metrics.nReturned = 0
        XCTAssertNil(metrics.examinedToReturnedRatio, "a ratio over zero rows is meaningless")
        XCTAssertEqual(metrics.ratioText, "—")
    }

    func testAPerfectIndexIsOneToOne() {
        let metrics = ExplainMetrics(nReturned: 20, docsExamined: 20, keysExamined: 20)
        XCTAssertEqual(metrics.ratioText, "1.0×")
        XCTAssertLessThan(
            metrics.examinedToReturnedRatio ?? .infinity,
            ExplainMetrics.concerningRatio
        )
    }

    func testFormattingIsLocaleIndependent() {
        XCTAssertEqual(ExplainFormat.count(1_200_000), "1,200,000")
        XCTAssertEqual(ExplainFormat.milliseconds(0.42), "0.4 ms")
        XCTAssertEqual(ExplainFormat.milliseconds(1_204), "1,204 ms")
        XCTAssertEqual(ExplainFormat.ratio(24.55), "24.6×")
        XCTAssertEqual(ExplainFormat.ratio(1_204), "1,204×")
    }

    func testStageRowTextIsBuiltFromWhatTheStageHas() {
        let stage = ExplainStage(
            id: "0",
            name: "IXSCAN",
            depth: 0,
            indexName: "status_1",
            keyPattern: ["status": 1],
            filterText: nil,
            nReturned: 20,
            executionMS: 0.4,
            docsExamined: nil,
            keysExamined: 20,
            specText: nil
        )
        XCTAssertEqual(stage.detailText, "status_1  {\"status\":1}")
        XCTAssertEqual(stage.metricsText, "20 returned · 0.4 ms · 20 keys")
        XCTAssertFalse(stage.isCollectionScan)
        XCTAssertFalse(stage.isPipelineStage)
    }
}

// MARK: - Source & hand-offs

@MainActor
final class ExplainSourceTests: XCTestCase {

    func testFindSourceEchoesTheMongoshCommand() {
        let source = ExplainSource.find(
            QuerySpec(db: "shop", coll: "orders", filter: ["status": "pending"], limit: 20)
        )
        XCTAssertEqual(source.namespace, "shop.orders")
        XCTAssertEqual(source.kindText, "find")
        XCTAssertTrue(source.mongoshText.hasPrefix("db.orders.find("))
        XCTAssertTrue(source.mongoshText.hasSuffix(".explain(\"executionStats\")"))
    }

    func testAggregateSourceCountsItsStages() {
        let source = ExplainSource.aggregate(
            db: "shop",
            coll: "orders",
            pipeline: [["$match": [:] as BSONDocument], ["$count": "n"]]
        )
        XCTAssertEqual(source.kindText, "aggregate · 2 stages")
        XCTAssertTrue(source.mongoshText.contains("aggregate("))

        let single = ExplainSource.aggregate(db: "shop", coll: "orders", pipeline: [["$count": "n"]])
        XCTAssertEqual(single.kindText, "aggregate · 1 stage")
    }

    func testDefaultFindIsTheCollectionsOwnQuery() {
        let source = ExplainSource.defaultFind(database: "shop", collection: "orders", limit: 50)
        guard case .find(let spec) = source else { return XCTFail("expected a find source") }
        XCTAssertEqual(spec.filter, [:])
        XCTAssertEqual(spec.limit, 50)
    }

    func testAggregationHandoffIsConsumedOnce() {
        let handoff = AggregationExplainHandoff()
        let target = TabTarget(connectionID: UUID(), database: "shop", collection: "orders")
        handoff.stage(pipeline: [["$match": [:] as BSONDocument]], for: target)

        XCTAssertEqual(handoff.peek(for: target)?.count, 1)
        XCTAssertEqual(handoff.take(for: target)?.count, 1)
        XCTAssertNil(handoff.take(for: target), "a hand-off must not be delivered twice")
    }

    func testHandoffIsKeyedByNamespaceNotByTab() {
        let handoff = AggregationExplainHandoff()
        let connection = UUID()
        let staged = TabTarget(connectionID: connection, database: "shop", collection: "orders")
        let reopened = TabTarget(connectionID: connection, database: "shop", collection: "orders")
        handoff.stage(pipeline: [["$count": "n"]], for: staged)
        XCTAssertNotNil(
            handoff.take(for: reopened),
            "re-opening the same namespace must still find the staged pipeline"
        )
    }

    func testRawDetailQuotesTheServer() {
        XCTAssertEqual(
            ExplainModel.rawDetail(of: .server(code: 40_324, message: "Unrecognized stage")),
            "code 40324: Unrecognized stage"
        )
        XCTAssertEqual(ExplainModel.rawDetail(of: .network("refused")), "refused")
        XCTAssertNil(ExplainModel.rawDetail(of: .cancelled))
    }
}

// MARK: - Live server (EXPLAIN-1)

/// Hits the live dev server directly, so a parser change that stops matching the real reply
/// shape fails here and not only in the UI.
final class ExplainLiveTests: XCTestCase {

    private func session() -> MongoSession {
        MongoSession(profile: ExplainSelfTests.profile(name: "explain-tests"), secret: nil)
    }

    func testLiveIndexedFindReturnsAnIXSCAN() async throws {
        let session = session()
        defer { Task { await session.disconnect() } }
        let reply = try await session.explain(
            QuerySpec(
                db: DevServers.Seeded.shop,
                coll: DevServers.Seeded.ordersCollection,
                filter: ["status": "pending"],
                sort: ["placedAt": -1],
                limit: 20
            )
        )
        let plan = ExplainParser.parse(reply)
        XCTAssertEqual(plan.kind, .find)
        XCTAssertFalse(plan.hasCollectionScan)
        XCTAssertEqual(plan.primaryIndexName, "status_1_placedAt_-1")
        XCTAssertEqual(plan.metrics.nReturned, 20)
        XCTAssertNotNil(plan.metrics.executionMS)
    }

    func testLiveUnindexedFindReturnsACOLLSCAN() async throws {
        let session = session()
        defer { Task { await session.disconnect() } }
        let reply = try await session.explain(
            QuerySpec(
                db: DevServers.Seeded.shop,
                coll: DevServers.Seeded.ordersCollection,
                filter: ["customer.tier": "gold"],
                limit: 50
            )
        )
        let plan = ExplainParser.parse(reply)
        XCTAssertTrue(plan.hasCollectionScan, "stages: \(plan.stages.map(\.name))")
        XCTAssertEqual(plan.metrics.keysExamined, 0)
        XCTAssertNil(plan.primaryIndexName)
        let examined = try XCTUnwrap(plan.metrics.docsExamined)
        let returned = try XCTUnwrap(plan.metrics.nReturned)
        XCTAssertGreaterThan(examined, returned, "a scan must examine more than it returns")
    }

    func testLiveAggregationExplainHasACursorStage() async throws {
        let session = session()
        defer { Task { await session.disconnect() } }
        let reply = try await session.explainAggregate(
            db: DevServers.Seeded.shop,
            coll: DevServers.Seeded.ordersCollection,
            pipeline: [
                ["$match": ["status": "pending"] as BSONDocument],
                ["$group": ["_id": "$customer.tier", "n": ["$sum": 1] as BSONDocument] as BSONDocument],
                ["$sort": ["n": -1] as BSONDocument],
            ]
        )
        let plan = ExplainParser.parse(reply)
        XCTAssertEqual(plan.kind, .aggregate)
        XCTAssertEqual(plan.stages.first?.name, "$cursor")
        XCTAssertTrue(plan.stages.map(\.name).contains("$group"))
        let returned = try XCTUnwrap(plan.metrics.nReturned)
        XCTAssertGreaterThan(returned, 0)
    }
}

// MARK: - Self-test suite

/// Runs every registered `explain` self-test through the real runner, so the same evidence
/// `swift run Kalaki --selftest explain` prints is produced under `swift test` while
/// `Support/Registry.swift` (integrator-owned) has not yet been wired up.
final class ExplainSelfTestSuite: XCTestCase {

    func testAllExplainSelfTestsPass() async {
        let report = await SelfTestRunner.run(
            ExplainSelfTests.cases,
            area: ExplainSelfTests.area,
            emit: { print($0) }
        )
        XCTAssertGreaterThan(report.total, 0, "no self-test cases were selected")
        XCTAssertTrue(
            report.allPassed,
            "self-test failures:\n" + report.failures.map { "\($0.id): \($0.failureText ?? "")" }
                .joined(separator: "\n")
        )
    }
}

// MARK: - Snapshots

@MainActor
final class ExplainSnapshotTests: XCTestCase {

    private var directory: URL {
        KalakiVersions.sourceRoot.appendingPathComponent(".artifacts/snapshots", isDirectory: true)
    }

    func testEveryStateRendersSomethingReal() throws {
        let cases = ExplainSnapshots.cases
        XCTAssertGreaterThanOrEqual(cases.count, 6, "every EXPLAIN state needs a snapshot")

        var names: Set<String> = []
        for snapshot in cases {
            XCTAssertTrue(names.insert(snapshot.name).inserted, "duplicate snapshot \(snapshot.name)")
            XCTAssertTrue(snapshot.name.hasPrefix("explain-"), "unexpected name \(snapshot.name)")

            let url = try SnapshotRunner.write(snapshot, to: directory)
            let pixels = try SnapshotRunner.inspect(imageData: Data(contentsOf: url))
            XCTAssertFalse(pixels.isBlank, "\(snapshot.name) rendered blank")
            XCTAssertGreaterThan(pixels.distinctColors, 20, "\(snapshot.name) rendered almost nothing")
            print("SNAPSHOT \(snapshot.name) \(pixels.width)x\(pixels.height) colors=\(pixels.distinctColors)")
        }
    }
}
