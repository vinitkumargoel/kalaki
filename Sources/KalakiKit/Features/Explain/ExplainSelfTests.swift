import Foundation
import MongoKitten

/// End-to-end self-tests for the Explain tab, run against the live dev server through the real
/// view model (EXPLAIN-1/2).
///
///     swift run Kalaki --selftest explain
///
/// Registration: the integrator adds `+ ExplainSelfTests.cases` to `Registry.selfTests`.
///
/// Read-only cases work against the seeded `shop.orders` — which has both indexed
/// (`status_1_placedAt_-1`, `placedAt_-1`) and unindexed (`customer.tier`) query paths, so
/// IXSCAN and COLLSCAN are both real. The one case that creates an index does it in
/// `kalaki_test_t23`, which is dropped afterwards. `shop` is never modified.
enum ExplainSelfTests {

    static let area = "explain"

    /// Scratch database for the index-creation case. Never `shop`.
    static let scratchDatabase = DevServers.scratchDatabase(forTask: "t23")
    static let scratchCollection = "explain_orders"

    /// Seeded `shop.orders` fields with and without an index behind them.
    static let indexedFilter: BSONDocument = ["status": "pending"]
    static let unindexedFilter: BSONDocument = ["customer.tier": "gold"]
    static let indexedIndexName = "status_1_placedAt_-1"

    // MARK: - Harness

    static func profile(
        name: String = "t23-explain",
        uri: String = DevServers.standalone,
        readOnly: Bool = false
    ) -> ConnectionProfile {
        var profile = ConnectionProfile(name: name, environment: .dev, uriString: uri)
        profile.isReadOnly = readOnly
        profile.advanced.connectTimeoutMS = 8_000
        profile.advanced.socketTimeoutMS = 60_000
        return profile
    }

    @MainActor
    struct Harness {
        let model: ExplainModel
        let session: MongoSession
        let toasts: ToastCenter

        func tearDown() async {
            model.stop()
            await session.disconnect()
        }
    }

    @MainActor
    static func makeHarness(source: ExplainSource, profile seed: ConnectionProfile? = nil) -> Harness {
        let profile = seed ?? Self.profile()
        let session = MongoSession(profile: profile, secret: nil)
        let toasts = ToastCenter()
        toasts.autoDismissSeconds = 3_600
        let model = ExplainModel(
            session: session,
            profile: profile,
            target: TabTarget(
                connectionID: profile.id,
                database: source.database,
                collection: source.collection
            ),
            source: source,
            toasts: toasts
        )
        return Harness(model: model, session: session, toasts: toasts)
    }

    /// Runs the model's explain and joins it, then asserts the phase is terminal.
    @MainActor
    static func runAndWait(_ model: ExplainModel) async throws {
        model.run()
        await model.awaitRun()
        if let failure = model.phase.failureText {
            throw SelfTestFailure("explain failed: \(failure)")
        }
    }

    @MainActor
    static func plan(of model: ExplainModel) throws -> ExplainPlan {
        try expectUnwrap(model.plan, "parsed plan")
    }

    static func findSource(
        database: String = DevServers.Seeded.shop,
        collection: String = DevServers.Seeded.ordersCollection,
        filter: BSONDocument,
        sort: BSONDocument? = nil,
        limit: Int = 20
    ) -> ExplainSource {
        .find(QuerySpec(db: database, coll: collection, filter: filter, sort: sort, limit: limit))
    }

    // MARK: - Cases

    static var cases: [SelfTestCase] {
        planCases + aggregationCases + failureCases + wiringCases
    }

    // MARK: Plans

    private static var planCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "indexed-filter-produces-ixscan") {
                let harness = makeHarness(
                    source: findSource(filter: indexedFilter, sort: ["placedAt": -1])
                )
                defer { Task { await harness.tearDown() } }
                try await runAndWait(harness.model)

                let plan = try plan(of: harness.model)
                try expect(
                    plan.stages.contains { $0.name == "IXSCAN" },
                    "no IXSCAN stage in \(plan.stages.map(\.name))"
                )
                try expect(!plan.hasCollectionScan, "an indexed query must not report a COLLSCAN")
                try expectEqual(plan.primaryIndexName, indexedIndexName, "index used")
                try expect(
                    (plan.metrics.keysExamined ?? 0) > 0,
                    "an IXSCAN must examine keys, got \(String(describing: plan.metrics.keysExamined))"
                )
                try expect(plan.summary.contains("IXSCAN"), "summary reads \(plan.summary)")
                try expect(
                    plan.namespace == "\(DevServers.Seeded.shop).\(DevServers.Seeded.ordersCollection)",
                    "namespace: \(String(describing: plan.namespace))"
                )
            },

            SelfTestCase.mainActor(area: area, name: "unindexed-filter-produces-collscan-banner") {
                let harness = makeHarness(source: findSource(filter: unindexedFilter))
                defer { Task { await harness.tearDown() } }
                try await runAndWait(harness.model)

                let plan = try plan(of: harness.model)
                try expect(plan.hasCollectionScan, "expected a COLLSCAN, got \(plan.stages.map(\.name))")
                try expectEqual(plan.primaryIndexName, nil, "a COLLSCAN uses no index")
                try expectEqual(plan.metrics.keysExamined, 0, "keys examined by a COLLSCAN")
                try expect(
                    harness.model.collectionScanMessage.contains("Full collection scan"),
                    "banner copy: \(harness.model.collectionScanMessage)"
                )
                try expect(
                    harness.model.collectionScanDetail.contains("examined"),
                    "banner detail must quote the live examined count: \(harness.model.collectionScanDetail)"
                )
            },

            SelfTestCase.mainActor(area: area, name: "metrics-match-the-server-reply") {
                let harness = makeHarness(source: findSource(filter: indexedFilter, limit: 25))
                defer { Task { await harness.tearDown() } }
                try await runAndWait(harness.model)

                let plan = try plan(of: harness.model)
                let raw = plan.raw
                try expectEqual(
                    plan.metrics.nReturned,
                    raw.int64(atPath: "executionStats.nReturned"),
                    "nReturned"
                )
                try expectEqual(
                    plan.metrics.docsExamined,
                    raw.int64(atPath: "executionStats.totalDocsExamined"),
                    "totalDocsExamined"
                )
                try expectEqual(
                    plan.metrics.keysExamined,
                    raw.int64(atPath: "executionStats.totalKeysExamined"),
                    "totalKeysExamined"
                )
                try expect(plan.metrics.executionSucceeded, "executionSuccess")
                let returned = try expectUnwrap(plan.metrics.nReturned, "nReturned")
                try expect(returned > 0 && returned <= 25, "limit 25 honoured, got \(returned)")
                try expect(
                    plan.metrics.examinedToReturnedRatio != nil,
                    "the examined:returned ratio must be computable"
                )
            },

            SelfTestCase.mainActor(area: area, name: "rejected-plans-are-parsed") {
                // Both `status_1_placedAt_-1` and `placedAt_-1` can serve this query, so the
                // planner really has a plan to reject.
                let harness = makeHarness(
                    source: findSource(
                        filter: [
                            "status": "pending",
                            "placedAt": ["$gte": Date(timeIntervalSince1970: 1_700_000_000)] as BSONDocument,
                        ]
                    )
                )
                defer { Task { await harness.tearDown() } }
                try await runAndWait(harness.model)

                let plan = try plan(of: harness.model)
                try expect(
                    !plan.rejectedPlans.isEmpty,
                    "expected at least one rejected plan for a two-index query"
                )
                let rejected = try expectUnwrap(plan.rejectedPlans.first, "first rejected plan")
                try expect(
                    rejected.summary.contains("IXSCAN"),
                    "a rejected index plan should mention IXSCAN, got \(rejected.summary)"
                )
                try expect(
                    !rejected.indexNames.isEmpty,
                    "a rejected index plan should name its index"
                )
            },

            SelfTestCase.mainActor(area: area, name: "creating-an-index-turns-collscan-into-ixscan") {
                let profile = profile()
                let session = MongoSession(profile: profile, secret: nil)
                defer { Task { await session.disconnect() } }

                try? await session.dropCollection(db: scratchDatabase, coll: scratchCollection)
                try await session.createCollection(db: scratchDatabase, name: scratchCollection)
                let documents: [BSONDocument] = (0 ..< 500).map { index in
                    ["tier": index % 5 == 0 ? "gold" : "bronze", "n": index]
                }
                _ = try await session.insert(db: scratchDatabase, coll: scratchCollection, documents: documents)

                let harness = makeHarness(
                    source: findSource(
                        database: scratchDatabase,
                        collection: scratchCollection,
                        filter: ["tier": "gold"],
                        limit: 500
                    ),
                    profile: profile
                )
                do {
                    try await runAndWait(harness.model)
                    let before = try plan(of: harness.model)
                    try expect(before.hasCollectionScan, "expected COLLSCAN before the index exists")

                    var options = CreateIndexOptions()
                    options.name = "tier_1"
                    try await session.createIndex(
                        db: scratchDatabase,
                        coll: scratchCollection,
                        keys: ["tier": 1],
                        options: options
                    )

                    try await runAndWait(harness.model)
                    let after = try plan(of: harness.model)
                    try expect(
                        !after.hasCollectionScan,
                        "after createIndex the plan still scans: \(after.stages.map(\.name))"
                    )
                    try expectEqual(after.primaryIndexName, "tier_1", "index used after createIndex")
                    try expect(
                        (after.metrics.keysExamined ?? 0) > 0,
                        "the IXSCAN must examine keys"
                    )
                    harness.model.stop()
                    try? await session.dropDatabase(name: scratchDatabase)
                } catch {
                    harness.model.stop()
                    try? await session.dropDatabase(name: scratchDatabase)
                    throw error
                }
            },

            SelfTestCase.mainActor(area: area, name: "re-run-refreshes-the-plan") {
                let harness = makeHarness(source: findSource(filter: indexedFilter))
                defer { Task { await harness.tearDown() } }
                try await runAndWait(harness.model)
                let first = try expectUnwrap(harness.model.ranAt, "first run timestamp")

                harness.model.rerun()
                await harness.model.awaitRun()
                let second = try expectUnwrap(harness.model.ranAt, "second run timestamp")
                try expect(second >= first, "re-run must refresh the timestamp")
                try expectEqual(harness.model.phase, .loaded, "phase after re-run")
                try expect(harness.model.tabStatusText?.isEmpty == false, "status line after re-run")
            },

            SelfTestCase.mainActor(area: area, name: "raw-json-renders-and-copies") {
                let harness = makeHarness(source: findSource(filter: indexedFilter))
                defer { Task { await harness.tearDown() } }
                try await runAndWait(harness.model)

                let rendered = harness.model.rawJSON()
                try expect(!rendered.lines.isEmpty, "raw explain JSON rendered no lines")
                let text = rendered.lines.map(\.text).joined()
                try expect(
                    text.contains("executionStats") || text.contains("queryPlanner"),
                    "raw JSON does not look like an explain reply"
                )
                harness.model.copyRawJSON()
                try expect(
                    harness.toasts.toasts.contains { $0.message.contains("Copied the explain output") },
                    "copying the explain output must confirm itself"
                )
            },
        ]
    }

    // MARK: Aggregation

    private static var aggregationCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "aggregation-explain-three-stages") {
                let pipeline: [BSONDocument] = [
                    ["$match": ["status": "pending"] as BSONDocument],
                    ["$group": ["_id": "$customer.tier", "n": ["$sum": 1] as BSONDocument] as BSONDocument],
                    ["$sort": ["n": -1] as BSONDocument],
                ]
                let harness = makeHarness(
                    source: .aggregate(
                        db: DevServers.Seeded.shop,
                        coll: DevServers.Seeded.ordersCollection,
                        pipeline: pipeline
                    )
                )
                defer { Task { await harness.tearDown() } }
                try await runAndWait(harness.model)

                let plan = try plan(of: harness.model)
                try expectEqual(plan.kind, .aggregate, "explain kind")
                let names = plan.stages.map(\.name)
                try expect(names.contains("$cursor"), "no $cursor stage in \(names)")
                try expect(names.contains("$group"), "no $group stage in \(names)")
                try expect(names.contains("$sort"), "no $sort stage in \(names)")
                try expect(
                    names.contains("IXSCAN") || names.contains("COLLSCAN"),
                    "the $cursor stage must expose its underlying scan, got \(names)"
                )
                try expect(
                    (plan.metrics.nReturned ?? 0) > 0,
                    "the pipeline returned nothing: \(String(describing: plan.metrics.nReturned))"
                )
                try expect(
                    harness.model.source.kindText.contains("3 stages"),
                    "header should say how many stages: \(harness.model.source.kindText)"
                )
            },

            SelfTestCase.mainActor(area: area, name: "aggregation-handoff-is-picked-up") {
                let profile = profile()
                let session = MongoSession(profile: profile, secret: nil)
                defer { Task { await session.disconnect() } }
                let target = TabTarget(
                    connectionID: profile.id,
                    database: DevServers.Seeded.shop,
                    collection: DevServers.Seeded.ordersCollection
                )
                let pipeline: [BSONDocument] = [["$match": ["status": "paid"] as BSONDocument]]

                AggregationExplainHandoff.shared.reset()
                AggregationExplainHandoff.shared.stage(pipeline: pipeline, for: target)
                try expect(
                    AggregationExplainHandoff.shared.peek(for: target) != nil,
                    "the staged pipeline must be readable before the tab opens"
                )

                let model = ExplainModel(
                    session: session,
                    profile: profile,
                    target: target,
                    source: .defaultFind(
                        database: target.database ?? "",
                        collection: target.collection ?? "",
                        limit: 20
                    )
                )
                model.start()
                await model.awaitRun()
                guard case .aggregate(_, _, let taken) = model.source else {
                    throw SelfTestFailure("start() did not adopt the staged pipeline: \(model.source)")
                }
                try expectEqual(taken.count, 1, "staged stage count")
                try expect(
                    AggregationExplainHandoff.shared.peek(for: target) == nil,
                    "the hand-off must be consumed exactly once"
                )
                try expectEqual(model.phase, .loaded, "phase after adopting the pipeline")
                model.stop()
            },

            SelfTestCase.mainActor(area: area, name: "query-bar-handoff-is-picked-up") {
                let profile = profile()
                let session = MongoSession(profile: profile, secret: nil)
                defer { Task { await session.disconnect() } }
                let target = TabTarget(
                    connectionID: profile.id,
                    database: DevServers.Seeded.shop,
                    collection: DevServers.Seeded.ordersCollection
                )
                let spec = QuerySpec(
                    db: DevServers.Seeded.shop,
                    coll: DevServers.Seeded.ordersCollection,
                    filter: unindexedFilter,
                    limit: 10
                )
                QueryExplainHandoff.shared.stage(spec, for: target)

                let model = ExplainModel(
                    session: session,
                    profile: profile,
                    target: target,
                    source: .defaultFind(database: DevServers.Seeded.shop, collection: "orders", limit: 20)
                )
                model.start()
                await model.awaitRun()
                guard case .find(let taken) = model.source else {
                    throw SelfTestFailure("start() did not adopt the staged spec: \(model.source)")
                }
                try expectEqual(taken.limit, 10, "the staged spec's limit")
                try expectEqual(model.phase, .loaded, "phase after adopting the spec")
                let plan = try expectUnwrap(model.plan, "plan")
                try expect(plan.hasCollectionScan, "the staged unindexed filter must still scan")
                model.stop()
            },
        ]
    }

    // MARK: Failures (STATE-3)

    private static var failureCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "unsupported-pipeline-surfaces-the-server-error") {
                let harness = makeHarness(
                    source: .aggregate(
                        db: DevServers.Seeded.shop,
                        coll: DevServers.Seeded.ordersCollection,
                        pipeline: [["$notARealStage": [:] as BSONDocument]]
                    )
                )
                defer { Task { await harness.tearDown() } }
                harness.model.run()
                await harness.model.awaitRun()

                let message = try expectUnwrap(harness.model.phase.failureText, "failure text")
                try expect(
                    message.contains("$notARealStage") || message.lowercased().contains("unrecognized"),
                    "the server's own words must reach the banner, got: \(message)"
                )
                try expect(
                    harness.model.failureDetail != nil,
                    "the raw server detail must be kept for the Details disclosure"
                )
                try expectEqual(harness.model.plan, nil, "a failed explain must not leave a stale plan")
            },

            SelfTestCase.mainActor(area: area, name: "unreachable-server-classifies-as-network") {
                let profile = profile(name: "t23-explain-refused", uri: DevServers.refused)
                let session = MongoSession(profile: profile, secret: nil)
                let model = ExplainModel(
                    session: session,
                    profile: profile,
                    target: TabTarget(connectionID: profile.id, database: "shop", collection: "orders"),
                    source: findSource(filter: [:])
                )
                model.run()
                await model.awaitRun()
                model.stop()
                await session.disconnect()

                let message = try expectUnwrap(model.phase.failureText, "failure text")
                try expect(
                    message.contains("unreachable") || message.contains("Server unreachable"),
                    "a refused port must classify as a network failure, got: \(message)"
                )
            },
        ]
    }

    // MARK: Wiring

    private static var wiringCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "tab-kind-is-installed") {
                ExplainModule.install()
                try expect(TabContentRegistry.isRegistered(.explain), "the Explain tab kind is not registered")
                try expect(TabKind.explain.isOfferable, "TabKind.explain must be offerable once installed")
            },

            SelfTestCase.mainActor(area: area, name: "parser-handles-a-planner-only-reply") {
                // `explain` with `queryPlanner` verbosity carries no executionStats; the tab must
                // still draw the plan shape rather than showing nothing.
                let reply: BSONDocument = [
                    "queryPlanner": [
                        "namespace": "shop.orders",
                        "winningPlan": [
                            "stage": "FETCH",
                            "inputStage": [
                                "stage": "IXSCAN",
                                "indexName": "status_1",
                                "keyPattern": ["status": 1] as BSONDocument,
                            ] as BSONDocument,
                        ] as BSONDocument,
                    ] as BSONDocument,
                ]
                let plan = ExplainParser.parse(reply)
                try expectEqual(plan.stages.count, 2, "stage count")
                try expectEqual(plan.stages.first?.name, "FETCH", "root stage")
                try expectEqual(plan.primaryIndexName, "status_1", "index name")
                try expectEqual(plan.metrics.nReturned, nil, "no execution stats to report")
                try expectEqual(plan.summary, "IXSCAN → FETCH", "summary")
            },
        ]
    }
}
