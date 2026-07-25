import Foundation
import MongoKitten
import SwiftUI
import XCTest

@testable import KalkiKit

// MARK: - Pipeline model (pure, no server)

final class AggregationPipelineTests: XCTestCase {

    func testStageParsesASingleOperator() {
        let stage = AggregationStage(text: "{ $match: { status: \"pending\" } }")
        let status = stage.status
        XCTAssertTrue(status.isValid, status.message)
        XCTAssertEqual(status.operatorName, "$match")
        XCTAssertEqual(stage.displayOperator, "$match")
        XCTAssertFalse(stage.writes)
        XCTAssertNotNil(status.document)
    }

    func testStageRejectsZeroOrTwoOperators() {
        let empty = AggregationStage(text: "{ }").status
        XCTAssertFalse(empty.isValid)
        XCTAssertTrue(empty.message.contains("exactly one operator"), empty.message)

        let two = AggregationStage(text: "{ $match: {}, $limit: 5 }").status
        XCTAssertFalse(two.isValid)
        XCTAssertTrue(two.message.contains("exactly one operator"), two.message)

        let notAnOperator = AggregationStage(text: "{ match: {} }").status
        XCTAssertFalse(notAnOperator.isValid)
        XCTAssertTrue(notAnOperator.message.contains("$"), notAnOperator.message)
    }

    func testStageParseErrorCarriesAPosition() {
        let status = AggregationStage(text: "{ $match: { status: } }").status
        XCTAssertFalse(status.isValid)
        XCTAssertNotNil(status.position, "the caret jump needs an offset")
        XCTAssertFalse(status.message.isEmpty)
    }

    /// The label must survive a body that no longer parses, or the card would lose its identity
    /// mid-keystroke.
    func testDisplayOperatorSurvivesABrokenBody() {
        XCTAssertEqual(AggregationStage(text: "{ $group: { _id: ").displayOperator, "$group")
        XCTAssertEqual(AggregationStage(text: "   ").displayOperator, "stage")
    }

    func testDisabledStagesAreNotCompiled() {
        var pipeline = AggregationPipeline(stages: [
            AggregationStage(text: "{ $match: { a: 1 } }"),
            AggregationStage(text: "{ $limit: 5 }", isEnabled: false),
            AggregationStage(text: "{ $sort: { a: -1 } }"),
        ])
        XCTAssertEqual(pipeline.enabledStages.count, 2)
        XCTAssertEqual(pipeline.compiled?.count, 2)
        XCTAssertEqual(pipeline.compiled?.last?.keys.first, "$sort")

        pipeline.stages[1].isEnabled = true
        XCTAssertEqual(pipeline.compiled?.count, 3)
    }

    func testCompiledIsNilWhileAnEnabledStageIsBroken() {
        let pipeline = AggregationPipeline(stages: [
            AggregationStage(text: "{ $match: { a: 1 } }"),
            AggregationStage(text: "{ $limit: }"),
        ])
        XCTAssertNil(pipeline.compiled)
        XCTAssertEqual(pipeline.firstInvalidEnabled?.index, 1)

        let withBrokenDisabled = AggregationPipeline(stages: [
            AggregationStage(text: "{ $match: { a: 1 } }"),
            AggregationStage(text: "{ $limit: }", isEnabled: false),
        ])
        XCTAssertNotNil(
            withBrokenDisabled.compiled,
            "a disabled stage is never sent, so it cannot block a run"
        )
    }

    func testCompiledPrefixStopsAtTheRequestedStage() {
        let stages = [
            AggregationStage(text: "{ $match: { a: 1 } }"),
            AggregationStage(text: "{ $limit: 5 }", isEnabled: false),
            AggregationStage(text: "{ $sort: { a: -1 } }"),
        ]
        let pipeline = AggregationPipeline(stages: stages)
        XCTAssertEqual(pipeline.compiledPrefix(through: stages[0].id)?.count, 1)
        XCTAssertEqual(
            pipeline.compiledPrefix(through: stages[2].id)?.count,
            2,
            "the disabled middle stage stays out of the prefix"
        )
        XCTAssertNil(
            pipeline.compiledPrefix(through: stages[1].id),
            "a disabled stage has no output to preview"
        )
        XCTAssertNil(pipeline.compiledPrefix(through: UUID()))
    }

    // MARK: Write detection (AGG-5)

    func testWriteTargetsResolveAgainstTheDefaultDatabase() {
        let pipeline = AggregationPipeline(stages: [
            AggregationStage(text: "{ $match: { a: 1 } }"),
            AggregationStage(text: "{ $out: \"totals\" }"),
        ])
        XCTAssertTrue(pipeline.writesToServer)
        let targets = pipeline.writeTargets(defaultDatabase: "shop")
        XCTAssertEqual(targets.count, 1)
        XCTAssertEqual(targets.first?.namespace, "shop.totals")
        XCTAssertEqual(targets.first?.stage, "$out")
    }

    func testWriteTargetSupportsEveryDocumentForm() {
        let cases: [(String, String)] = [
            ("{ $out: \"totals\" }", "shop.totals"),
            ("{ $out: { db: \"reporting\", coll: \"totals\" } }", "reporting.totals"),
            ("{ $merge: \"totals\" }", "shop.totals"),
            ("{ $merge: { into: \"totals\" } }", "shop.totals"),
            ("{ $merge: { into: { db: \"reporting\", coll: \"totals\" } } }", "reporting.totals"),
        ]
        for (text, expected) in cases {
            let document = AggregationStage(text: text).status.document
            let target = document.flatMap {
                AggregationPipeline.writeTarget(in: $0, defaultDatabase: "shop")
            }
            XCTAssertEqual(target?.namespace, expected, "for \(text)")
        }
        XCTAssertNil(
            AggregationStage(text: "{ $match: { a: 1 } }").status.document
                .flatMap { AggregationPipeline.writeTarget(in: $0, defaultDatabase: "shop") }
        )
    }

    /// MongoDB rejects a pipeline that continues after `$out`/`$merge`. Kalki says so first.
    func testMisplacedWriteStageIsDetected() {
        let bad = AggregationPipeline(stages: [
            AggregationStage(text: "{ $out: \"totals\" }"),
            AggregationStage(text: "{ $limit: 5 }"),
        ])
        XCTAssertEqual(bad.misplacedWriteStageIndex, 0)

        let good = AggregationPipeline(stages: [
            AggregationStage(text: "{ $limit: 5 }"),
            AggregationStage(text: "{ $out: \"totals\" }"),
        ])
        XCTAssertNil(good.misplacedWriteStageIndex)

        let trailingDisabled = AggregationPipeline(stages: [
            AggregationStage(text: "{ $out: \"totals\" }"),
            AggregationStage(text: "{ $limit: 5 }", isEnabled: false),
        ])
        XCTAssertNil(
            trailingDisabled.misplacedWriteStageIndex,
            "a disabled trailing stage is not sent, so the write is still last on the wire"
        )
    }

    // MARK: Reordering

    func testMoveAndInsertKeepIdentity() {
        var pipeline = AggregationPipeline(stages: [
            AggregationStage(text: "{ $match: { a: 1 } }"),
            AggregationStage(text: "{ $group: { _id: null } }"),
        ])
        let first = pipeline.stages[0].id
        pipeline.move(fromOffsets: IndexSet(integer: 0), toOffset: 2)
        XCTAssertEqual(pipeline.stages.last?.id, first)

        pipeline.insert(AggregationStage(text: "{ $limit: 1 }"), after: first)
        XCTAssertEqual(pipeline.stages.count, 3)
        XCTAssertEqual(pipeline.stages.last?.displayOperator, "$limit")

        pipeline.remove(id: first)
        XCTAssertEqual(pipeline.stages.count, 2)
        XCTAssertNil(pipeline.index(of: first))
    }
}

// MARK: - Raw mode (AGG-3)

final class AggregationRawModeTests: XCTestCase {

    func testSplitterKeepsElementsVerbatim() throws {
        let text = """
        [
          // keep this comment attached
          { $match: { note: "a, b] {", nested: { deep: [1, 2] } } },
          { $group: { _id: "$k" } }
        ]
        """
        let elements = try AggregationRawSplitter.elements(of: text)
        XCTAssertEqual(elements.count, 2)
        XCTAssertTrue(elements[0].contains("\"a, b] {\""), elements[0])
        XCTAssertTrue(elements[0].contains("// keep this comment attached"), elements[0])
        XCTAssertTrue(elements[1].hasPrefix("{ $group"), elements[1])
    }

    func testSplitterHandlesEmptyAndWhitespaceArrays() throws {
        XCTAssertEqual(try AggregationRawSplitter.elements(of: "[]").count, 0)
        XCTAssertEqual(try AggregationRawSplitter.elements(of: "[\n\n]").count, 0)
        XCTAssertEqual(try AggregationRawSplitter.elements(of: "  [ { $limit: 1 } ]  ").count, 1)
        XCTAssertEqual(
            try AggregationRawSplitter.elements(of: "[ { $limit: 1 }, ]").count,
            1,
            "a trailing comma is not an empty stage"
        )
    }

    func testSplitterRejectsAnUnbalancedArray() {
        XCTAssertThrowsError(try AggregationRawSplitter.elements(of: "[ { $match: { a: 1 } "))
        XCTAssertThrowsError(try AggregationRawSplitter.elements(of: "{ $match: { a: 1 } }"))
        XCTAssertThrowsError(try AggregationRawSplitter.elements(of: ""))
    }

    func testRoundTripIsLossless() throws {
        let original = AggregationPipeline(stages: [
            AggregationStage(text: "{\n  $match: {\n    status: \"pending\"  // only these\n  }\n}"),
            AggregationStage(text: "{ $limit: 5 }", isEnabled: false),
            AggregationStage(text: "{ $sort: { total: -1 } }"),
        ])
        let raw = original.rawText
        let back = try AggregationPipeline.stages(fromRawText: raw, preserving: original.stages)

        XCTAssertEqual(back.map(\.text), original.stages.map(\.text))
        XCTAssertEqual(back.map(\.isEnabled), original.stages.map(\.isEnabled))
        XCTAssertEqual(
            back.map(\.id),
            original.stages.map(\.id),
            "unchanged stages keep their id so open previews and edits survive the round trip"
        )
    }

    /// Raw mode is "the pipeline document", so a disabled stage is still shown — dropping it
    /// would destroy work on every mode switch. Its flag is carried by `preserving:`.
    func testRawTextKeepsDisabledStagesAndRestoresTheirFlag() throws {
        let pipeline = AggregationPipeline(stages: [
            AggregationStage(text: "{ $match: { a: 1 } }"),
            AggregationStage(text: "{ $limit: 5 }", isEnabled: false),
        ])
        let raw = pipeline.rawText
        XCTAssertTrue(raw.contains("$limit"), "a disabled stage is still visible in raw mode")

        let restored = try AggregationPipeline.stages(fromRawText: raw, preserving: pipeline.stages)
        XCTAssertEqual(restored.map(\.isEnabled), [true, false])

        let pasted = try AggregationPipeline.stages(fromRawText: raw)
        XCTAssertEqual(pasted.count, 2)
        XCTAssertEqual(
            pasted.map(\.isEnabled),
            [true, true],
            "text pasted from elsewhere carries no enable flags, so every stage arrives enabled"
        )
    }
}

// MARK: - Operator catalogue (AGG-1)

final class AggregationOperatorTests: XCTestCase {

    func testEveryTemplateParsesToItsOwnOperator() {
        XCTAssertGreaterThanOrEqual(AggregationOperator.all.count, 16)
        for item in AggregationOperator.all {
            let status = AggregationStage(text: item.template).status
            XCTAssertTrue(status.isValid, "\(item.name) template does not parse: \(status.message)")
            XCTAssertEqual(status.operatorName, item.name, "\(item.name) template names another operator")
            XCTAssertFalse(item.summary.isEmpty, "\(item.name) has no summary")
        }
    }

    func testThePRDOperatorsAreAllPresent() {
        let required = [
            "$match", "$group", "$sort", "$project", "$lookup", "$unwind", "$limit", "$skip",
            "$addFields", "$count", "$facet", "$bucket", "$sortByCount", "$sample", "$out", "$merge",
        ]
        let names = Set(AggregationOperator.all.map(\.name))
        for name in required {
            XCTAssertTrue(names.contains(name), "the picker is missing \(name)")
        }
    }

    func testOnlyOutAndMergeAreMarkedAsWriting() {
        for item in AggregationOperator.all {
            XCTAssertEqual(item.writes, item.name == "$out" || item.name == "$merge", item.name)
        }
    }

    func testSearchMatchesNameAndSummary() {
        XCTAssertEqual(AggregationOperator.search("group").first?.name, "$group")
        XCTAssertEqual(AggregationOperator.search("$grou").first?.name, "$group")
        XCTAssertEqual(AggregationOperator.search("").count, AggregationOperator.all.count)
        XCTAssertTrue(AggregationOperator.search("zzzzz").isEmpty)
        XCTAssertTrue(
            AggregationOperator.search("join").contains { $0.name == "$lookup" },
            "searching the summary should find $lookup"
        )
    }

    /// PRD AGG-1: "+ free-text any operator" — a stage from a newer server must be reachable.
    func testFreeformAcceptsAnUnknownOperator() throws {
        let unknown = AggregationOperator.freeform("$vectorSearch")
        XCTAssertEqual(unknown?.name, "$vectorSearch")
        XCTAssertEqual(AggregationOperator.freeform("vectorSearch")?.name, "$vectorSearch")
        XCTAssertNil(AggregationOperator.freeform("$match"), "a known operator is not offered twice")
        XCTAssertNil(AggregationOperator.freeform(""))
        XCTAssertNil(AggregationOperator.freeform("$has spaces"))

        let stage = AggregationStage(operator: try XCTUnwrap(AggregationOperator.freeform("$vectorSearch")))
        XCTAssertEqual(stage.displayOperator, "$vectorSearch")
    }
}

// MARK: - Persistence (AGG-5)

final class PipelineStoreTests: XCTestCase {

    @MainActor
    private func makeStore(in directory: URL) -> PipelineStore {
        PipelineStore(directory: directory, fileName: PipelineStore.fileName)
    }

    @MainActor
    func testSavedPipelinesSurviveAReload() throws {
        try TestEnv.withTemporaryDirectory { directory in
            let store = makeStore(in: directory)
            let namespace = CollectionNamespace(database: "shop", collection: "orders")
            let saved = store.upsert(
                SavedPipeline(
                    name: "Pending by customer",
                    namespace: namespace,
                    stages: [
                        SavedPipelineStage(text: "{ $match: { status: \"pending\" } }"),
                        SavedPipelineStage(text: "{ $limit: 5 }", isEnabled: false),
                    ]
                )
            )
            XCTAssertNil(store.lastError)

            let reopened = makeStore(in: directory)
            let entry = try XCTUnwrap(reopened.pipelines(for: namespace).first)
            XCTAssertEqual(entry.id, saved.id)
            XCTAssertEqual(entry.stages.count, 2)
            XCTAssertEqual(entry.stages[1].isEnabled, false)
            XCTAssertEqual(entry.summary, "2 stages · $match → $limit")
        }
    }

    @MainActor
    func testUpsertOverwritesTheSameNameInTheSameNamespace() {
        TestEnv.withTemporaryDirectory { directory in
            let store = makeStore(in: directory)
            let shopOrders = CollectionNamespace(database: "shop", collection: "orders")
            let shopCarts = CollectionNamespace(database: "shop", collection: "carts")

            store.upsert(
                SavedPipeline(
                    name: "Daily",
                    namespace: shopOrders,
                    stages: [SavedPipelineStage(text: "{ $limit: 1 }")]
                )
            )
            store.upsert(
                SavedPipeline(
                    name: "Daily",
                    namespace: shopOrders,
                    stages: [SavedPipelineStage(text: "{ $limit: 2 }")]
                )
            )
            XCTAssertEqual(store.pipelines(for: shopOrders).count, 1, "the same name was replaced")
            XCTAssertEqual(store.pipelines(for: shopOrders).first?.stages.first?.text, "{ $limit: 2 }")

            store.upsert(
                SavedPipeline(
                    name: "Daily",
                    namespace: shopCarts,
                    stages: [SavedPipelineStage(text: "{ $limit: 3 }")]
                )
            )
            XCTAssertEqual(store.pipelines(for: shopOrders).count, 1, "namespaces do not collide")
            XCTAssertEqual(store.pipelines(for: shopCarts).count, 1)
        }
    }

    @MainActor
    func testDraftsAreKeptPerNamespace() {
        TestEnv.withTemporaryDirectory { directory in
            let store = makeStore(in: directory)
            let namespace = CollectionNamespace(database: "shop", collection: "orders")
            XCTAssertNil(store.draft(for: namespace))

            store.setDraft([SavedPipelineStage(text: "{ $match: { a: 1 } }")], for: namespace)
            XCTAssertEqual(makeStore(in: directory).draft(for: namespace)?.count, 1)

            store.clearDraft(for: namespace)
            XCTAssertNil(makeStore(in: directory).draft(for: namespace))
        }
    }

    /// A corrupt file must not take the app down; it is quarantined and the store starts empty.
    @MainActor
    func testCorruptFileIsQuarantined() throws {
        try TestEnv.withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent(PipelineStore.fileName)
            try Data("not json at all".utf8).write(to: url)

            let store = makeStore(in: directory)
            XCTAssertTrue(store.pipelines.isEmpty)
            XCTAssertNotNil(store.lastError)
            XCTAssertTrue(store.lastError?.contains("could not be read") == true, store.lastError ?? "")
        }
    }
}

// MARK: - Live integration (AGG-2, AGG-4, AGG-5)

final class AggregationIntegrationTests: XCTestCase {

    /// The acceptance pipeline, cross-checked against a hand-issued aggregate.
    func testDesignPipelineMatchesAHandIssuedAggregate() async throws {
        let pipeline: [BSONDocument] = [
            ["$match": ["status": "pending"] as BSONDocument],
            ["$group": [
                "_id": "$customer.email",
                "total": ["$sum": "$total"] as BSONDocument,
                "orders": ["$sum": 1] as BSONDocument,
            ] as BSONDocument],
            ["$sort": ["total": -1] as BSONDocument],
        ]

        let session = MongoSession(
            profile: ConnectionProfile(
                name: "t20-read",
                environment: .dev,
                uriString: TestEnv.liveURI(database: DevServers.Seeded.shop)
            ),
            secret: nil
        )
        defer { Task { await session.disconnect() } }

        let page = try await session.aggregate(
            db: DevServers.Seeded.shop,
            coll: DevServers.Seeded.ordersCollection,
            pipeline: pipeline,
            page: PageSpec(skip: 0, limit: 5)
        )
        XCTAssertEqual(page.docs.count, 5)
        for document in page.docs {
            XCTAssertNotNil(document.string(atPath: "_id"), "grouped by customer email")
            XCTAssertNotNil(document["total"])
            XCTAssertGreaterThanOrEqual(document.int64(atPath: "orders") ?? 0, 1)
        }

        // Building the same pipeline through the editor must compile to the same wire form.
        let stages = AggregationPipeline(stages: [
            AggregationStage(text: "{ $match: { status: \"pending\" } }"),
            AggregationStage(
                text: "{ $group: { _id: \"$customer.email\", total: { $sum: \"$total\" }, "
                    + "orders: { $sum: 1 } } }"
            ),
            AggregationStage(text: "{ $sort: { total: -1 } }"),
        ])
        let compiled = try XCTUnwrap(stages.compiled)
        let built = try await session.aggregate(
            db: DevServers.Seeded.shop,
            coll: DevServers.Seeded.ordersCollection,
            pipeline: compiled,
            page: PageSpec(skip: 0, limit: 5)
        )
        XCTAssertEqual(
            built.docs.map { $0.string(atPath: "_id") },
            page.docs.map { $0.string(atPath: "_id") },
            "the editor's pipeline and the hand-written one must return the same groups"
        )
    }

    /// The seeded `shop.daily_revenue` view is exactly the shape AGG-5 "Create View…" produces.
    func testSeededViewCarriesAPipelineTheBuilderCanLoad() async throws {
        let session = MongoSession(
            profile: ConnectionProfile(
                name: "t20-read",
                environment: .dev,
                uriString: TestEnv.liveURI(database: DevServers.Seeded.shop)
            ),
            secret: nil
        )
        defer { Task { await session.disconnect() } }

        let collections = try await session.listCollections(db: DevServers.Seeded.shop)
        let view = try XCTUnwrap(collections.first { $0.name == "daily_revenue" })
        XCTAssertTrue(view.isView)
        XCTAssertEqual(view.options.string(atPath: "viewOn"), "orders")

        let stored = try XCTUnwrap(view.options["pipeline"] as? Document)
        let documents = stored.values.compactMap { $0 as? Document }
        XCTAssertEqual(documents.count, 3)

        let stages = documents.map {
            AggregationStage(text: BSONBridge.extendedJSON(value: $0, flavor: .shell, pretty: true))
        }
        XCTAssertEqual(stages.map(\.displayOperator), ["$match", "$group", "$sort"])
        for stage in stages {
            XCTAssertTrue(stage.status.isValid, "\(stage.displayOperator): \(stage.status.message)")
        }
        XCTAssertNotNil(
            AggregationPipeline(stages: stages).compiled,
            "the view's own definition must round-trip back into a runnable pipeline"
        )
    }

    /// AGG-5 Create View… against the scratch database, then read it back like a collection.
    func testCreateViewIsQueryable() async throws {
        let scratch = TestEnv.scratchName("t20views")
        let profile = ConnectionProfile(
            name: "t20-views",
            environment: .dev,
            uriString: DevServers.standalone(database: scratch)
        )
        let session = MongoSession(profile: profile, secret: nil)

        do {
            let seed: [BSONDocument] = (1 ... 20).map { ["n": $0, "tier": $0 % 2 == 0 ? "gold" : "silver"] }
            _ = try await session.insert(db: scratch, coll: "source", documents: seed)

            try await session.createView(
                db: scratch,
                name: "gold_only",
                viewOn: "source",
                pipeline: [["$match": ["tier": "gold"] as BSONDocument]]
            )

            let collections = try await session.listCollections(db: scratch)
            let view = try XCTUnwrap(collections.first { $0.name == "gold_only" })
            XCTAssertTrue(view.isView)

            // Read the view back both ways a client can: through `aggregate` (the AGG tab) and
            // through `runQuery` (the Documents tab). The find path used to send
            // `singleBatch: true`, which the server rejects on a view whenever `limit > 1`; that
            // option is gone, and the multi-row find below is the regression guard.
            let page = try await session.aggregate(
                db: scratch,
                coll: "gold_only",
                pipeline: [],
                page: PageSpec(skip: 0, limit: 50)
            )
            XCTAssertEqual(page.docs.count, 10)
            XCTAssertTrue(page.docs.allSatisfy { $0.string(atPath: "tier") == "gold" })

            let single = try await session.runQuery(QuerySpec(db: scratch, coll: "gold_only", limit: 1))
            XCTAssertEqual(single.docs.count, 1, "a view is readable through find")
            XCTAssertEqual(single.docs.first?.string(atPath: "tier"), "gold")

            let paged = try await session.runQuery(QuerySpec(db: scratch, coll: "gold_only", limit: 50))
            XCTAssertEqual(paged.docs.count, 10, "a view pages through find with limit > 1 (DOC-1)")

            try await session.dropDatabase(name: scratch)
            await session.disconnect()
        } catch {
            try? await session.dropDatabase(name: scratch)
            await session.disconnect()
            throw error
        }
    }

    /// AGG-5 `$out` really writes, and the session refuses a read-only profile before it does.
    func testOutPipelineWritesAndReadOnlyIsRefused() async throws {
        let scratch = TestEnv.scratchName("t20out")
        var profile = ConnectionProfile(
            name: "t20-out",
            environment: .dev,
            uriString: DevServers.standalone(database: scratch)
        )
        let session = MongoSession(profile: profile, secret: nil)

        do {
            let seed: [BSONDocument] = (1 ... 30).map { ["n": $0, "bucket": $0 % 3 == 0 ? "third" : "rest"] }
            _ = try await session.insert(db: scratch, coll: "source", documents: seed)

            let pipeline: [BSONDocument] = [
                ["$match": ["bucket": "third"] as BSONDocument],
                ["$out": "thirds"],
            ]
            let outcome = try await session.runWritePipeline(
                db: scratch,
                coll: "source",
                pipeline: pipeline,
                destination: (database: scratch, collection: "thirds")
            )
            XCTAssertGreaterThan(outcome.elapsedMS, 0)
            XCTAssertEqual(outcome.destinationCount, 10)

            let written = try await session.countDocuments(db: scratch, coll: "thirds", filter: nil)
            XCTAssertEqual(written.value, 10)

            // CONN-8: the same call on a read-only profile never reaches the server.
            profile.isReadOnly = true
            let readOnlySession = MongoSession(profile: profile, secret: nil)
            do {
                _ = try await readOnlySession.runWritePipeline(
                    db: scratch,
                    coll: "source",
                    pipeline: pipeline,
                    destination: (database: scratch, collection: "thirds")
                )
                XCTFail("a read-only profile must refuse $out")
            } catch let error as KalkiError {
                XCTAssertEqual(error, .readOnlyProfile)
            }

            try await session.dropDatabase(name: scratch)
            await session.disconnect()
        } catch {
            try? await session.dropDatabase(name: scratch)
            await session.disconnect()
            throw error
        }
    }

    /// The server itself rejects a pipeline that continues after `$out`, which is why
    /// ``AggregationPipeline/misplacedWriteStageIndex`` exists and why the write path cannot go
    /// through `MongoSession.aggregate` (it appends a `$limit` page window).
    func testServerRejectsAStageAfterOut() async throws {
        let scratch = TestEnv.scratchName("t20order")
        let session = MongoSession(
            profile: ConnectionProfile(
                name: "t20-order",
                environment: .dev,
                uriString: DevServers.standalone(database: scratch)
            ),
            secret: nil
        )
        do {
            _ = try await session.insert(db: scratch, coll: "source", documents: [["n": 1]])
            await TestEnv.assertThrows({
                try await session.aggregate(
                    db: scratch,
                    coll: "source",
                    pipeline: [["$out": "copy"]],
                    page: PageSpec(skip: 0, limit: 10)
                )
            }, "MongoDB must reject $out followed by the page window")
            try await session.dropDatabase(name: scratch)
            await session.disconnect()
        } catch {
            try? await session.dropDatabase(name: scratch)
            await session.disconnect()
            throw error
        }
    }
}

// MARK: - Export to language wiring (GAPS §3)

/// The seam between the two query surfaces and `CodeExport`.
///
/// Pure: everything here is shaping and enablement, which is exactly where an export goes wrong
/// silently. That the exported query really returns what the screen shows is proved against the
/// live server by the `aggregation` and `documents` self-tests.
@MainActor
final class CodeExportWiringTests: XCTestCase {

    override func tearDown() {
        CodeExportTargets.reset()
        super.tearDown()
    }

    // MARK: Aggregation

    private func aggregationModel(_ texts: [String]) -> AggregationModel {
        let model = AggregationPreviewFixtures.model()
        model.installPreviewState(
            stages: texts.map { AggregationStage(text: $0) },
            page: nil,
            phase: .idle
        )
        return model
    }

    /// The whole point of the lane: the snippet has to be the query the tab ran, page window
    /// included, or a 50-row screen becomes a whole-collection scan when pasted.
    func testExportedPipelineCarriesThePageWindowTheSessionAppends() throws {
        let model = aggregationModel(["{ $match: { status: \"pending\" } }", "{ $sort: { total: -1 } }"])
        let exported = try XCTUnwrap(model.executablePipeline)

        XCTAssertEqual(exported.count, 3, "two stages plus the trailing $limit")
        XCTAssertEqual(exported.last?.keys.first, "$limit")
        XCTAssertEqual(exported.last?.int64(atPath: "$limit"), Int64(model.pageSpec.limit))
        XCTAssertEqual(exported.first?.keys.first, "$match", "the user's stages come first, in order")
    }

    func testExportedPipelineCarriesTheSkipOnceThePagerHasMoved() throws {
        let model = AggregationPreviewFixtures.model()
        model.installPreviewState(
            stages: [AggregationStage(text: "{ $sort: { _id: 1 } }")],
            page: QueryPage(
                docs: AggregationPreviewFixtures.groupedDocuments(),
                executionMS: 12,
                page: PageSpec(skip: 50, limit: 50)
            ),
            phase: .loaded
        )
        XCTAssertEqual(model.pageSpec.skip, 50, "the installed page is the one the tab is on")

        let exported = try XCTUnwrap(model.executablePipeline)
        XCTAssertEqual(exported.count, 3, "$sort + $skip + $limit")
        XCTAssertEqual(exported.dropLast().last?.keys.first, "$skip")
        XCTAssertEqual(exported.dropLast().last?.int64(atPath: "$skip"), 50)
        XCTAssertEqual(exported.last?.int64(atPath: "$limit"), 50)
    }

    /// MongoDB rejects any stage after `$out`/`$merge`, so the export must not append one either
    /// — the snippet has to be runnable as handed over.
    func testWritePipelineIsExportedWithoutAPageWindow() throws {
        let model = aggregationModel([
            "{ $match: { status: \"pending\" } }",
            "{ $out: \"pending_orders\" }",
        ])
        let exported = try XCTUnwrap(model.executablePipeline)
        XCTAssertEqual(exported.count, 2)
        XCTAssertEqual(exported.last?.keys.first, "$out")
        XCTAssertTrue(model.canExportCode, "a write pipeline is still exportable as text")
    }

    /// Read-only is about Kalki's writes, not about generating text.
    func testReadOnlyProfileStillExportsAWritePipeline() {
        let model = AggregationPreviewFixtures.model(readOnly: true)
        model.installPreviewState(
            stages: AggregationPreviewFixtures.writeStages,
            page: nil,
            phase: .idle
        )
        XCTAssertNotNil(model.runBlockedReason, "running it is still refused")
        XCTAssertTrue(model.canExportCode, "…but generating the snippet writes nothing")
    }

    func testEveryBlockedAggregationStateHasAReasonAndNoSource() throws {
        let empty = aggregationModel([])
        XCTAssertFalse(empty.canExportCode)
        XCTAssertNil(empty.codeExportOffer.source)
        XCTAssertTrue(
            try XCTUnwrap(empty.codeExportBlockedReason).contains("stage"),
            "an empty pipeline says what to add"
        )

        let broken = AggregationPreviewFixtures.model()
        broken.installPreviewState(
            stages: AggregationPreviewFixtures.brokenStages,
            page: nil,
            phase: .idle
        )
        let brokenReason = try XCTUnwrap(broken.codeExportBlockedReason)
        XCTAssertTrue(brokenReason.contains("Stage 2"), brokenReason)
        XCTAssertTrue(brokenReason.contains("$group"), brokenReason)
        XCTAssertNil(broken.executablePipeline)

        let misplaced = aggregationModel([
            "{ $out: \"copy\" }",
            "{ $sort: { _id: 1 } }",
        ])
        XCTAssertFalse(misplaced.canExportCode)
        XCTAssertTrue(try XCTUnwrap(misplaced.codeExportBlockedReason).contains("$out"))

        let raw = aggregationModel(["{ $match: { a: 1 } }"])
        raw.setMode(.raw)
        raw.rawText = "[ { $match: { a: } } ]"
        raw.validateRawText()
        XCTAssertFalse(raw.canExportCode, "raw mode that does not parse blocks the export")
        XCTAssertTrue(try XCTUnwrap(raw.codeExportBlockedReason).contains("does not parse"))
    }

    /// A blocked export must be inert, never a throw or a crash — a stale ⌘⇧E can always race
    /// the keystroke that broke the pipeline.
    func testBlockedExportIsAQuietNoOp() {
        let model = aggregationModel([])
        CodeExportPresenter.shared.dismiss()
        model.exportToLanguage()
        XCTAssertFalse(CodeExportPresenter.shared.isPresenting)
    }

    // MARK: Query bar

    func testFindExportCarriesEveryDraftOption() throws {
        let model = DocumentsPreviewFixtures.model(filter: "{ status: \"shipped\" }")
        model.draft.projectionText = "{ orderNumber: 1 }"
        model.draft.sortText = "{ orderNumber: -1 }"
        model.draft.skipText = "20"
        model.draft.limitText = "25"
        model.draft.collationText = "{ locale: \"en\", strength: 2 }"
        model.draft.maxTimeMSText = "3000"

        let spec = try XCTUnwrap(model.codeExportSpec)
        XCTAssertEqual(spec.db, "shop")
        XCTAssertEqual(spec.coll, "orders")
        XCTAssertEqual(spec.filter?.string(atPath: "status"), "shipped")
        XCTAssertEqual(spec.projection?.keys, ["orderNumber"])
        XCTAssertEqual(spec.sort?.int64(atPath: "orderNumber"), -1)
        XCTAssertEqual(spec.skip, 20)
        XCTAssertEqual(spec.limit, 25)
        XCTAssertEqual(spec.collation?.string(atPath: "locale"), "en")
        XCTAssertEqual(spec.maxTimeMS, 3_000)

        // …and the generated snippet says all of it.
        let source = try XCTUnwrap(model.codeExportOffer.source)
        let code = CodeExporter.code(
            CodeExportRequest(source: source, language: .mongosh, connectionURI: "mongodb://localhost:27017")
        )
        XCTAssertTrue(code.contains("shipped"), code)
        XCTAssertTrue(code.contains("orderNumber"), code)
        XCTAssertTrue(code.contains("25"), code)
    }

    func testInvalidFilterBlocksTheFindExportWithANamedReason() throws {
        let model = DocumentsPreviewFixtures.model(filter: "{ status: }")
        XCTAssertFalse(model.canExportCode)
        XCTAssertNil(model.codeExportOffer.source)
        XCTAssertTrue(try XCTUnwrap(model.codeExportBlockedReason).contains("filter"))

        model.draft.filterText = QueryDraft.seededFilter
        model.draft.skipText = "-4"
        XCTAssertFalse(model.canExportCode, "a bad option blocks it too")
        XCTAssertTrue(
            try XCTUnwrap(model.codeExportBlockedReason).hasPrefix("Skip"),
            "the tooltip names the field it is complaining about"
        )

        model.draft.skipText = "0"
        XCTAssertTrue(model.canExportCode)
        XCTAssertNil(model.codeExportBlockedReason)
    }

    /// The blocked offer still has to be *drawable*: CTX requires a disabled item with a reason,
    /// never a missing one.
    func testBlockedOfferStillCarriesHelpText() throws {
        let model = DocumentsPreviewFixtures.model(filter: "{ status: }")
        let offer = model.codeExportOffer
        XCTAssertFalse(offer.isReady)
        XCTAssertEqual(offer.helpText, offer.blockedReason)
        XCTAssertFalse(try XCTUnwrap(offer.blockedReason).isEmpty)
    }

    // MARK: Registry and palette

    func testRegistryAnswersOnlyForRegisteredTabs() {
        CodeExportTargets.reset()
        let model = aggregationModel(["{ $match: { a: 1 } }"])
        let tab = UUID()

        XCTAssertNil(CodeExportTargets.offer(tab: tab))
        XCTAssertNil(CodeExportTargets.offer(tab: nil))

        CodeExportTargets.register(tab: tab) { [weak model] in model?.codeExportOffer }
        XCTAssertEqual(CodeExportTargets.offer(tab: tab)?.kind, .pipeline)
        XCTAssertTrue(CodeExportTargets.offer(tab: tab)?.isReady ?? false)

        CodeExportTargets.forget(tab: tab)
        XCTAssertNil(CodeExportTargets.offer(tab: tab), "a closed tab stops answering")
        XCTAssertTrue(CodeExportTargets.isEmpty)
    }

    /// The offer is recomputed per call: the pipeline changes on every keystroke, so a cached
    /// one would export something the user is no longer looking at.
    func testOfferIsRecomputedOnEveryLookup() {
        CodeExportTargets.reset()
        let model = aggregationModel([])
        let tab = UUID()
        CodeExportTargets.register(tab: tab) { [weak model] in model?.codeExportOffer }

        XCTAssertFalse(CodeExportTargets.offer(tab: tab)?.isReady ?? true)
        model.installPreviewState(
            stages: AggregationPreviewFixtures.designStages,
            page: nil,
            phase: .idle
        )
        XCTAssertTrue(CodeExportTargets.offer(tab: tab)?.isReady ?? false)
    }

    func testPaletteRegistersBothExportCommands() {
        PaletteCommandRegistry.reset()
        PaletteDefaultCommands.install()
        XCTAssertTrue(PaletteCommandRegistry.contains(id: "codeexport.pipeline"))
        XCTAssertTrue(PaletteCommandRegistry.contains(id: "codeexport.find"))
    }

    /// A palette with no tab context must offer neither row — the palette has no disabled state,
    /// so an unavailable command has to be absent, not dead.
    func testPaletteHidesBothRowsWithoutATab() {
        CodeExportTargets.reset()
        PaletteCommandRegistry.reset()
        PaletteDefaultCommands.install()
        let ids = PaletteCommandRegistry.available(in: PaletteContext()).map(\.id)
        XCTAssertFalse(ids.contains("codeexport.pipeline"), "\(ids)")
        XCTAssertFalse(ids.contains("codeexport.find"), "\(ids)")
    }

    // MARK: Shortcut

    /// ⌘⇧E now goes through `AppCommand.exportCode`, so the registry itself is the thing under
    /// test: exactly one menu-bound binding may hold that key, and it must be this command.
    func testExportShortcutIsRegisteredAndUnshadowed() {
        let holders = Shortcuts.all.filter { shortcut in
            shortcut.menuBound
                && shortcut.character == "e"
                && shortcut.modifiers.rawValue == EventModifiers([.command, .shift]).rawValue
        }
        XCTAssertEqual(holders.map(\.command), [AppCommand.exportCode], "⌘⇧E is claimed by \(holders)")
        XCTAssertEqual(Shortcuts.display(for: .exportCode), "⌘⇧E")
    }
}

// MARK: - Self-test suite

/// Runs every registered `aggregation` self-test through the real runner, so the same evidence
/// `swift run Kalki --selftest aggregation` prints is produced under `swift test` while
/// `Support/Registry.swift` (integrator-owned) has not yet been wired up.
final class AggregationSelfTestSuite: XCTestCase {

    func testAllAggregationSelfTestsPass() async throws {
        // Duplicates `swift run Kalki --selftest aggregation`; every case runs real pipelines
        // over the 1.2M-document orders collection, so it is opt-in.
        try TestEnv.skipUnlessHeavySuitesEnabled("Aggregation self-test suite")
        var lines: [String] = []
        let report = await SelfTestRunner.run(
            AggregationSelfTests.cases,
            area: AggregationSelfTests.area,
            emit: { line in
                lines.append(line)
                print(line)
            }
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

/// Renders every `aggregation` snapshot case and checks real pixels.
@MainActor
final class AggregationSnapshotTests: XCTestCase {

    private var directory: URL {
        KalkiVersions.sourceRoot.appendingPathComponent(".artifacts/snapshots", isDirectory: true)
    }

    func testEveryStateRendersSomethingReal() throws {
        let cases = AggregationSnapshots.cases
        XCTAssertGreaterThanOrEqual(cases.count, 25, "every AGG state needs a snapshot")

        var names: Set<String> = []
        for snapshot in cases {
            XCTAssertTrue(names.insert(snapshot.name).inserted, "duplicate snapshot name \(snapshot.name)")
            XCTAssertTrue(snapshot.name.hasPrefix("aggregation-"), "unexpected name \(snapshot.name)")

            let url = try SnapshotRunner.write(snapshot, to: directory)
            let pixels = try SnapshotRunner.inspect(imageData: Data(contentsOf: url))
            XCTAssertFalse(pixels.isBlank, "\(snapshot.name) rendered blank")
            XCTAssertGreaterThan(pixels.distinctColors, 20, "\(snapshot.name) rendered almost nothing")
            print("SNAPSHOT \(snapshot.name) \(pixels.width)x\(pixels.height) colors=\(pixels.distinctColors)")
        }
    }
}
