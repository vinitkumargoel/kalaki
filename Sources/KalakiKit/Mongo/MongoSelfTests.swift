import Foundation
import MongoKitten

/// End-to-end self-tests for the service layer, run headlessly against the live dev servers.
///
///     swift run Kalaki --selftest mongo
///
/// Registration: the integrator adds `+ MongoSelfTests.cases` to `Registry.selfTests`.
/// Everything here talks to a real server — the seeded 1.2 M-document `shop.orders`, the
/// all-BSON-types `playground.mixed_types`, the auth-enforcing instance and the three
/// deliberately-broken endpoints. Nothing is mocked and nothing is skipped.
enum MongoSelfTests {

    static let area = "mongo"

    /// Scratch database for the mutating half. Dropped by the case that creates it.
    static let scratchDatabase = "kalaki_test_t03_selftest"

    // MARK: - Session factories

    static func target(
        uri: String,
        name: String = "selftest",
        readOnly: Bool = false,
        connectTimeoutMS: Int = 8_000
    ) -> MongoTarget {
        MongoTarget(
            name: name,
            uri: uri,
            isReadOnly: readOnly,
            defaultDatabase: "admin",
            connectTimeoutMS: connectTimeoutMS,
            socketTimeoutMS: 30_000,
            applicationName: "Kalaki selftest",
            maximumReconnectAttempts: 0
        )
    }

    /// Opens a session against the seeded standalone server, runs `body`, always disconnects.
    static func withSession<T>(
        uri: String = DevServers.standalone,
        readOnly: Bool = false,
        _ body: (MongoSession) async throws -> T
    ) async throws -> T {
        let session = MongoSession(target: target(uri: uri, readOnly: readOnly))
        do {
            try await session.connect()
            let value = try await body(session)
            await session.disconnect()
            return value
        } catch {
            await session.disconnect()
            throw error
        }
    }

    // MARK: - Cases

    static var cases: [SelfTestCase] {
        connectionCases + hubCases + readCases + decimalCases + parserCases
            + writeCases + classificationCases
    }

    // MARK: Session hub (CONN-7 — several live connections at once)

    private static var hubCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "hub-two-simultaneous-connections") {
                let hub = SessionHub()
                let standalone = target(uri: DevServers.standalone, name: "dev")
                let replicaSet = target(uri: DevServers.replicaSet, name: "rs0")

                _ = try await hub.connect(standalone)
                _ = try await hub.connect(replicaSet)

                try expectEqual(hub.connections.count, 2, "open connections")
                try expectEqual(hub.connectedCount, 2, "connected connections")
                try expectEqual(hub.activeConnectionID, replicaSet.id, "the last connect becomes active")

                let devInfo = try expectUnwrap(hub.connection(id: standalone.id)?.serverInfo, "dev serverInfo")
                let rsInfo = try expectUnwrap(hub.connection(id: replicaSet.id)?.serverInfo, "rs0 serverInfo")
                try expectEqual(devInfo.topology, .standalone, "dev topology")
                try expectEqual(rsInfo.topology, .replicaSet, "rs0 topology")

                // Both sessions must be independently usable through the hub.
                let devSession = try expectUnwrap(hub.session(id: standalone.id), "dev session")
                let count = try await devSession.countDocuments(
                    db: "shop", coll: "orders", filter: nil, timeoutMS: 5_000
                )
                try expect(count.value >= 1_200_000, "hub session read \(count.value) orders")

                await hub.close(id: replicaSet.id)
                try expectEqual(hub.connections.count, 1, "connections after closing one")
                try expectEqual(hub.activeConnectionID, standalone.id, "active id falls back to the survivor")

                await hub.closeAll()
                try expect(hub.isEmpty, "closeAll left \(hub.connections.count) connections")
                try expect(hub.activeConnectionID == nil, "closeAll left an active id")
            },

            SelfTestCase.mainActor(area: area, name: "hub-reuses-one-session-per-profile") {
                let hub = SessionHub()
                let dev = target(uri: DevServers.standalone, name: "dev")
                let first = hub.open(dev)
                let second = hub.open(dev)
                try expect(first === second, "the hub handed out two sessions for one profile")
                try expectEqual(hub.connections.count, 1, "duplicate rows in the hub")
                await hub.closeAll()
            },

            SelfTestCase.mainActor(area: area, name: "hub-publishes-failure-state") {
                let hub = SessionHub()
                let broken = target(uri: DevServers.refused, name: "broken", connectTimeoutMS: 3_000)
                do {
                    _ = try await hub.connect(broken)
                    throw SelfTestFailure("connecting to a closed port succeeded")
                } catch let error as KalakiError {
                    guard case .network = error else {
                        throw SelfTestFailure("expected .network, got \(error)")
                    }
                }
                // The row must survive the failure carrying the classified error (STATE-3/STATE-6).
                let state = hub.state(id: broken.id)
                guard case .error(let published) = state else {
                    throw SelfTestFailure("hub state was \(state), expected .error")
                }
                guard case .network = published else {
                    throw SelfTestFailure("hub published \(published), expected .network")
                }
                await hub.closeAll()
            },

            SelfTestCase.mainActor(area: area, name: "hub-accepts-a-connection-profile") {
                // Proves the T02 → T03 bridge: a real ConnectionProfile is a valid MongoTarget.
                let profile = ConnectionProfile(
                    name: "Local dev",
                    uri: try MongoURI(parsing: DevServers.standalone)
                )
                let session = MongoSession(profile: profile, secret: nil)
                try await session.connect()
                let databases = try await session.listDatabases()
                await session.disconnect()
                try expect(databases.contains { $0.name == "shop" }, "profile-driven session saw no shop database")
                try expectEqual(profile.mongoTarget.uri, DevServers.standalone, "target URI from the profile")
            },
        ]
    }

    // MARK: Connection & server info

    private static var connectionCases: [SelfTestCase] {
        [
            SelfTestCase(area: area, name: "connect-and-state-stream") {
                let session = MongoSession(target: target(uri: DevServers.standalone))
                var seen: [SessionState] = []
                let stream = await session.stateStream()
                let collector = Task {
                    for await state in stream {
                        seen.append(state)
                        if state == .connected { break }
                    }
                    return seen
                }
                try await session.connect()
                let states = await collector.value
                await session.disconnect()
                try expect(states.contains(.connected), "state stream never reported .connected, saw \(states)")
                try expect(states.first == .disconnected || states.first == .connecting,
                           "stream must replay the current state first, got \(String(describing: states.first))")
            },

            SelfTestCase(area: area, name: "server-info-standalone") {
                let info = try await withSession { try await $0.serverInfo() }
                try expect(!info.version.isEmpty, "buildInfo returned no version")
                try expectEqual(info.topology, .standalone, "topology of the dev server")
            },

            SelfTestCase(area: area, name: "server-info-replica-set") {
                let session = MongoSession(target: target(uri: DevServers.replicaSet, name: "rs0"))
                do {
                    try await session.connect()
                    let info = try await session.serverInfo()
                    await session.disconnect()
                    try expectEqual(info.topology, .replicaSet, "topology of rs0")
                    try expectEqual(info.setName, "rs0", "replica set name")
                    try expect(info.members.count >= 3, "expected 3 members, got \(info.members.count)")
                    try expect(info.primary != nil, "hello reported no primary")
                } catch {
                    await session.disconnect()
                    throw error
                }
            },

            SelfTestCase(area: area, name: "test-connection-success-pill") {
                let session = MongoSession(target: target(uri: DevServers.standalone))
                let result = await session.test()
                await session.disconnect()
                try expect(result.succeeded, "test() failed: \(result.error?.localizedDescription ?? "?")")
                try expectEqual(result.phaseReached, .finished, "phase reached")
                try expect(result.successPillText?.hasPrefix("✓ MongoDB ") == true,
                           "success pill was '\(result.successPillText ?? "nil")'")
            },

            SelfTestCase(area: area, name: "server-status-and-current-ops") {
                try await withSession { session in
                    let status = try await session.serverStatus()
                    try expect(status.uptimeSeconds > 0, "serverStatus uptime was \(status.uptimeSeconds)")
                    try expect(status.connectionsCurrent > 0, "no current connections reported")
                    try expect(status.opcountersTotal > 0, "opcounters were all zero")
                    let ops = try await session.currentOps()
                    try expect(!ops.isEmpty, "currentOp returned nothing, not even our own aggregation")
                }
            },
        ]
    }

    // MARK: Reads against the 1.2 M-document collection

    private static var readCases: [SelfTestCase] {
        [
            SelfTestCase(area: area, name: "list-databases") {
                let databases = try await withSession { try await $0.listDatabases() }
                let names = Set(databases.map(\.name))
                for expected in ["shop", "analytics", "logs", "playground"] {
                    try expect(names.contains(expected), "seeded database '\(expected)' missing")
                }
                let shop = try expectUnwrap(databases.first { $0.name == "shop" }, "shop entry")
                try expect(shop.sizeOnDisk > 0, "shop reported sizeOnDisk \(shop.sizeOnDisk)")
            },

            SelfTestCase(area: area, name: "list-collections-with-stats") {
                let collections = try await withSession { try await $0.listCollections(db: "shop") }
                let orders = try expectUnwrap(collections.first { $0.name == "orders" }, "shop.orders")
                let stats = try expectUnwrap(orders.stats, "orders $collStats")
                try expect(stats.documentCount >= 1_200_000,
                           "orders has \(stats.documentCount) docs, expected ≥ 1.2 M")
                try expect(stats.indexCount >= 1, "orders reported \(stats.indexCount) indexes")
                try expect(stats.storageSize > 0, "orders storageSize was 0")
                let view = try expectUnwrap(collections.first { $0.isView }, "a view in shop")
                try expect(view.stats == nil, "views must not carry $collStats")
            },

            SelfTestCase(area: area, name: "paged-find-1.2m") {
                try await withSession { session in
                    let query = QuerySpec(
                        db: "shop",
                        coll: "orders",
                        sort: ["_id": 1],
                        skip: 1_000,
                        limit: 50,
                        maxTimeMS: 20_000
                    )
                    let first = try await session.runQuery(query)
                    try expectEqual(first.docs.count, 50, "page size")
                    try expect(first.executionMS > 0, "execution time was not measured")

                    var next = query
                    next.page = query.page.next()
                    let second = try await session.runQuery(next)
                    try expectEqual(second.docs.count, 50, "second page size")
                    let firstIDs = Set(first.docs.compactMap { BSONBridge.display($0["_id"] ?? Null()) })
                    let secondIDs = Set(second.docs.compactMap { BSONBridge.display($0["_id"] ?? Null()) })
                    try expect(firstIDs.isDisjoint(with: secondIDs), "pages overlapped — skip is broken")
                }
            },

            SelfTestCase(area: area, name: "count-exact-and-estimated") {
                try await withSession { session in
                    let estimated = try await session.countDocuments(
                        db: "shop", coll: "orders", filter: nil, timeoutMS: 1
                    )
                    try expect(estimated.value >= 1_200_000, "metadata count was \(estimated.value)")
                    try expectEqual(estimated.strategy, .metadata, "strategy for an unfiltered fast count")
                    try expect(estimated.isEstimate, "metadata counts must be flagged as estimates")

                    let exact = try await session.countDocuments(
                        db: "shop",
                        coll: "orders",
                        filter: try BSONBridge.parseRelaxed("{ status: 'delivered' }"),
                        timeoutMS: 30_000
                    )
                    try expectEqual(exact.strategy, .exact, "strategy for a filtered count")
                    try expect(!exact.isEstimate, "an exact count must not be flagged as an estimate")
                    try expect(exact.value > 0, "no delivered orders found — the seed looks wrong")
                    try expect(exact.value < 1_200_000, "filtered count matched everything")
                }
            },

            SelfTestCase(area: area, name: "aggregate-group-by-status") {
                try await withSession { session in
                    let page = try await session.aggregate(
                        db: "shop",
                        coll: "orders",
                        pipeline: [
                            ["$group": ["_id": "$status", "n": ["$sum": 1] as Document] as Document],
                            ["$sort": ["n": -1] as Document],
                        ],
                        page: PageSpec(skip: 0, limit: 10),
                        maxTimeMS: 60_000
                    )
                    try expect(!page.docs.isEmpty, "$group returned nothing")
                    let total = page.docs.reduce(Int64(0)) { $0 + ($1.int64(atPath: "n") ?? 0) }
                    try expect(total >= 1_200_000, "grouped totals came to \(total)")
                }
            },

            SelfTestCase(area: area, name: "explain-execution-stats") {
                try await withSession { session in
                    let plan = try await session.explain(
                        QuerySpec(db: "shop", coll: "orders", filter: ["status": "delivered"], limit: 10)
                    )
                    try expect(plan["queryPlanner"] != nil, "explain had no queryPlanner")
                    try expect(plan["executionStats"] != nil, "explain had no executionStats")
                    let stage = plan.string(atPath: "queryPlanner.winningPlan.stage")
                        ?? plan.string(atPath: "queryPlanner.winningPlan.queryPlan.stage")
                    try expect(stage != nil, "explain had no winning-plan stage")
                }
            },

            SelfTestCase(area: area, name: "list-indexes-with-usage") {
                let indexes = try await withSession { try await $0.listIndexes(db: "shop", coll: "orders") }
                try expect(indexes.count >= 1, "orders reported no indexes")
                let idIndex = try expectUnwrap(indexes.first { $0.isDefaultIDIndex }, "_id_ index")
                try expect(idIndex.sizeBytes ?? 0 > 0, "_id_ index had no size")
                try expect(indexes.allSatisfy { $0.usageCount != nil }, "$indexStats usage was not merged")
            },

            SelfTestCase(area: area, name: "sample-documents") {
                let sample = try await withSession { try await $0.sampleDocuments(db: "shop", coll: "orders", n: 25) }
                try expectEqual(sample.count, 25, "$sample size")
                try expect(sample.allSatisfy { $0["_id"] != nil }, "a sampled document had no _id")
            },

            SelfTestCase(area: area, name: "validation-round-trip-read") {
                let spec = try await withSession { try await $0.validation(db: "shop", coll: "reviews") }
                try expect(spec.validator != nil, "shop.reviews should carry a validator")
                try expect(["off", "moderate", "strict"].contains(spec.level), "validationLevel '\(spec.level)'")
            },
        ]
    }

    // MARK: Decimal128 against live data

    private static var decimalCases: [SelfTestCase] {
        [
            SelfTestCase(area: area, name: "decimal128-playground-exact") {
                try await withSession { session in
                    let page = try await session.runQuery(
                        QuerySpec(db: "playground", coll: "mixed_types", limit: 5)
                    )
                    let document = try expectUnwrap(page.docs.first, "playground.mixed_types document")

                    let expected = [
                        "dec": "1234.56789012345678901234",
                        "decNeg": "-1E-15",
                        "decBig": "9.999999999999999999999999999999999E+6144",
                    ]
                    for (field, text) in expected {
                        let value = try expectUnwrap(document[field], "field '\(field)'")
                        try expectEqual(BSONBridge.typeName(value), "dec", "type of '\(field)'")
                        try expectEqual(BSONBridge.display(value), text, "rendering of '\(field)'")
                    }
                }
            },

            SelfTestCase(area: area, name: "decimal128-orders-total-plain") {
                try await withSession { session in
                    let page = try await session.runQuery(
                        QuerySpec(db: "shop", coll: "orders", projection: ["total": 1], limit: 200)
                    )
                    try expectEqual(page.docs.count, 200, "sample size")
                    for document in page.docs {
                        let value = try expectUnwrap(document["total"], "orders.total")
                        try expectEqual(BSONBridge.typeName(value), "dec", "orders.total type")
                        let text = BSONBridge.display(value)
                        try expect(!text.contains("Decimal128"), "fallback rendering leaked: \(text)")
                        try expect(!text.contains("E"), "scientific drift on an ordinary total: \(text)")
                        try expect(text.range(of: "^-?[0-9]+(\\.[0-9]+)?$", options: .regularExpression) != nil,
                                   "'\(text)' is not a plain decimal string")
                    }
                }
            },

            SelfTestCase(area: area, name: "decimal128-filter-round-trip") {
                try await withSession { session in
                    // Read one real total, then find it again by NumberDecimal equality: proves the
                    // sentinel survives the trip out to the server as a genuine decimal128.
                    let page = try await session.runQuery(
                        QuerySpec(db: "shop", coll: "orders", projection: ["total": 1], limit: 1)
                    )
                    let document = try expectUnwrap(page.docs.first, "one order")
                    let text = BSONBridge.display(try expectUnwrap(document["total"], "total"))

                    let filter = try BSONBridge.parseRelaxed("{ total: NumberDecimal(\"\(text)\") }")
                    let matched = try await session.runQuery(
                        QuerySpec(db: "shop", coll: "orders", filter: filter, projection: ["total": 1], limit: 1)
                    )
                    try expect(!matched.docs.isEmpty, "NumberDecimal(\"\(text)\") matched nothing on the server")
                    try expectEqual(
                        BSONBridge.display(try expectUnwrap(matched.docs[0]["total"], "matched total")),
                        text,
                        "round-tripped decimal"
                    )
                }
            },

            SelfTestCase(area: area, name: "extended-json-round-trip") {
                try await withSession { session in
                    let page = try await session.runQuery(
                        QuerySpec(db: "playground", coll: "mixed_types", limit: 1)
                    )
                    let document = try expectUnwrap(page.docs.first, "mixed_types document")
                    for flavor in [JSONFlavor.relaxed, .canonical, .shell] {
                        let text = BSONBridge.extendedJSON(document, flavor: flavor, pretty: true)
                        try expect(!text.isEmpty, "\(flavor) rendering was empty")
                        try expect(!text.contains("not recoverable"), "\(flavor) leaked the driver stub")
                    }
                    let shell = BSONBridge.extendedJSON(document, flavor: .shell, pretty: false)
                    let reparsed = try BSONBridge.parseRelaxed(shell)
                    try expectEqual(
                        BSONBridge.display(try expectUnwrap(reparsed["dec"], "reparsed dec")),
                        "1234.56789012345678901234",
                        "decimal survived a shell round trip"
                    )
                }
            },
        ]
    }

    // MARK: Parser (QRY-3)

    private static var parserCases: [SelfTestCase] {
        [
            SelfTestCase(area: area, name: "parse-relaxed-full-syntax") {
                let text = """
                {
                  _id: ObjectId("68a1f0c2ab12cd34ef563b9e"),   // unquoted key + comment
                  status: 'paid',
                  placedAt: { $gte: ISODate("2024-01-01T00:00:00Z") },
                  total: { $lte: NumberDecimal("199.99") },
                  qty: NumberLong(9007199254740992),
                  sku: /^SKU-[0-9]+$/i,
                  tags: ["a", "b",],
                }
                """
                let document = try BSONBridge.parseRelaxed(text)
                try expect(document["_id"] is ObjectId, "ObjectId() did not produce an ObjectId")
                try expectEqual(document["status"] as? String, "paid", "single-quoted string")
                try expect((document["placedAt"] as? Document)?["$gte"] is Date, "ISODate() did not produce a Date")
                let total = try expectUnwrap((document["total"] as? Document)?["$lte"], "$lte value")
                try expectEqual(BSONBridge.display(total), "199.99", "NumberDecimal value")
                try expectEqual(document["qty"] as? Int, 9_007_199_254_740_992, "NumberLong value")
                try expectEqual((document["sku"] as? RegularExpression)?.options, "i", "regex flags")
                try expectEqual((document["tags"] as? Document)?.count, 2, "trailing comma in an array")
            },

            SelfTestCase(area: area, name: "parse-errors-carry-positions") {
                let expectations: [(String, Int)] = [
                    ("{ a: }", 5),
                    ("{ a 1 }", 4),
                    ("{ a: 'unterminated }", 5),
                    ("{ a: 1, ", 0),
                ]
                for (text, position) in expectations {
                    do {
                        _ = try BSONBridge.parseRelaxed(text)
                        throw SelfTestFailure("'\(text)' parsed but should not have")
                    } catch let error as KalakiError {
                        guard case .parse(_, let reported) = error else {
                            throw SelfTestFailure("'\(text)' produced \(error) instead of a parse error")
                        }
                        try expectEqual(reported, position, "caret position for '\(text)'")
                    }
                }
            },

            SelfTestCase(area: area, name: "mongosh-command-serialisation") {
                let query = QuerySpec(
                    db: "shop",
                    coll: "orders",
                    filter: try BSONBridge.parseRelaxed("{ status: 'paid', total: { $gt: NumberDecimal('100') } }"),
                    sort: ["placedAt": -1],
                    skip: 50,
                    limit: 50,
                    maxTimeMS: 5_000
                )
                let command = BSONBridge.mongoshCommand(for: query)
                try expect(command.hasPrefix("db.orders.find("), "command was '\(command)'")
                try expect(command.contains("NumberDecimal(\"100\")"), "decimal was not shell-encoded: \(command)")
                try expect(command.contains(".sort({\"placedAt\":-1})"), "sort clause missing: \(command)")
                try expect(command.contains(".skip(50).limit(50)"), "paging clause missing: \(command)")
                try expect(command.contains(".maxTimeMS(5000)"), "maxTimeMS clause missing: \(command)")
            },
        ]
    }

    // MARK: Writes and read-only enforcement

    private static var writeCases: [SelfTestCase] {
        [
            SelfTestCase(area: area, name: "read-only-blocks-every-mutation") {
                try await withSession(readOnly: true) { session in
                    var blocked = 0
                    func assertBlocked(_ label: String, _ body: () async throws -> Void) async throws {
                        do {
                            try await body()
                            throw SelfTestFailure("\(label) was allowed on a read-only profile")
                        } catch KalakiError.readOnlyProfile {
                            blocked += 1
                        }
                    }
                    let scratch = scratchDatabase
                    try await assertBlocked("insert") { _ = try await session.insert(db: scratch, coll: "c", documents: [["a": 1]]) }
                    try await assertBlocked("replaceByID") { _ = try await session.replaceByID(db: scratch, coll: "c", id: 1, replacement: ["a": 2]) }
                    try await assertBlocked("setFields") { _ = try await session.setFields(db: scratch, coll: "c", id: 1, fields: ["a": 2]) }
                    try await assertBlocked("deleteByIDs") { _ = try await session.deleteByIDs(db: scratch, coll: "c", ids: [1]) }
                    try await assertBlocked("updateMany") { _ = try await session.updateMany(db: scratch, coll: "c", filter: [:], update: ["$set": ["a": 1] as Document]) }
                    try await assertBlocked("deleteMany") { _ = try await session.deleteMany(db: scratch, coll: "c", filter: [:]) }
                    try await assertBlocked("createCollection") { try await session.createCollection(db: scratch, name: "c") }
                    try await assertBlocked("dropCollection") { try await session.dropCollection(db: scratch, coll: "c") }
                    try await assertBlocked("renameCollection") { try await session.renameCollection(db: scratch, coll: "c", toName: "d") }
                    try await assertBlocked("cloneCollection") { try await session.cloneCollection(db: scratch, coll: "c", toName: "d") }
                    try await assertBlocked("createDatabase") { try await session.createDatabase(name: scratch, firstCollection: "c") }
                    try await assertBlocked("dropDatabase") { try await session.dropDatabase(name: scratch) }
                    try await assertBlocked("createIndex") { try await session.createIndex(db: scratch, coll: "c", keys: ["a": 1]) }
                    try await assertBlocked("dropIndex") { try await session.dropIndex(db: scratch, coll: "c", name: "a_1") }
                    try await assertBlocked("setIndexHidden") { try await session.setIndexHidden(db: scratch, coll: "c", name: "a_1", hidden: true) }
                    try await assertBlocked("collMod") { try await session.collMod(db: scratch, coll: "c", validation: ValidationSpec()) }
                    try await assertBlocked("killOp") { try await session.killOp(1) }
                    try await assertBlocked("runWritePipeline") {
                        _ = try await session.runWritePipeline(
                            db: scratch,
                            coll: "c",
                            pipeline: [["$out": "d"]],
                            destination: (database: scratch, collection: "d")
                        )
                    }
                    try await assertBlocked("createView") {
                        try await session.createView(db: scratch, name: "v", viewOn: "c", pipeline: [])
                    }
                    // A write pipeline handed to the *read* entry points must be refused locally
                    // rather than travelling to the server (CONN-8 defence in depth).
                    try await assertBlocked("aggregate($out)") {
                        _ = try await session.aggregate(
                            db: scratch,
                            coll: "c",
                            pipeline: [["$limit": 1], ["$out": "d"]]
                        )
                    }
                    try await assertBlocked("aggregate($merge)") {
                        _ = try await session.aggregate(
                            db: scratch,
                            coll: "c",
                            pipeline: [["$merge": ["into": "d"] as Document]]
                        )
                    }
                    try await assertBlocked("explainAggregate($out)") {
                        _ = try await session.explainAggregate(
                            db: scratch,
                            coll: "c",
                            pipeline: [["$out": "d"]]
                        )
                    }
                    try expectEqual(blocked, 22, "mutating methods blocked by CONN-8")

                    // A read pipeline is still allowed on a read-only profile.
                    _ = try await session.aggregate(
                        db: DevServers.Seeded.playground,
                        coll: "empty_collection",
                        pipeline: [["$match": [:] as Document]]
                    )

                    // Reads must still work on a read-only profile.
                    let databases = try await session.listDatabases()
                    try expect(!databases.isEmpty, "a read-only profile could not list databases")
                }
            },

            SelfTestCase(area: area, name: "crud-round-trip-in-scratch-db") {
                try await withSession { session in
                    let db = scratchDatabase
                    try? await session.dropDatabase(name: db)

                    try await session.createDatabase(name: db, firstCollection: "seed")
                    try await session.createCollection(db: db, name: "widgets")

                    let widgets: [Document] = try (1 ... 20).map { index in
                        [
                            "_id": index,
                            "name": "widget-\(index)",
                            "price": try BSONBridge.makeDecimal128("\(index).50"),
                        ] as Document
                    }
                    let inserted = try await session.insert(db: db, coll: "widgets", documents: widgets)
                    try expectEqual(inserted.inserted, 20, "inserted count")

                    let page = try await session.runQuery(
                        QuerySpec(db: db, coll: "widgets", sort: ["_id": 1], limit: 5)
                    )
                    try expectEqual(page.docs.count, 5, "page size")
                    try expectEqual(
                        BSONBridge.display(try expectUnwrap(page.docs[0]["price"], "price")),
                        "1.50",
                        "decimal survived insert + read"
                    )

                    let updated = try await session.setFields(db: db, coll: "widgets", id: 1, fields: ["name": "renamed"])
                    try expectEqual(updated.modified, 1, "setFields modified count")

                    let replaced = try await session.replaceByID(
                        db: db, coll: "widgets", id: 2, replacement: ["_id": 2, "name": "replaced"]
                    )
                    try expectEqual(replaced.modified, 1, "replaceByID modified count")

                    let conflicted = try await session.replaceByID(
                        db: db,
                        coll: "widgets",
                        id: 2,
                        replacement: ["_id": 2, "name": "conflict"],
                        expectedVersion: ["name": "stale-value"]
                    )
                    try expectEqual(conflicted.matched, 0, "stale precondition must match nothing (CRUD-2)")

                    let bulk = try await session.updateMany(
                        db: db, coll: "widgets", filter: ["_id": ["$gt": 10] as Document],
                        update: ["$set": ["bulk": true] as Document]
                    )
                    try expectEqual(bulk.modified, 10, "updateMany modified count")

                    try await session.createIndex(
                        db: db, coll: "widgets", keys: ["name": 1],
                        options: {
                            var options = CreateIndexOptions()
                            options.unique = true
                            return options
                        }()
                    )
                    var indexes = try await session.listIndexes(db: db, coll: "widgets")
                    try expect(indexes.contains { $0.name == "name_1" && $0.isUnique }, "unique index not created")

                    try await session.setIndexHidden(db: db, coll: "widgets", name: "name_1", hidden: true)
                    indexes = try await session.listIndexes(db: db, coll: "widgets")
                    try expect(indexes.contains { $0.name == "name_1" && $0.isHidden }, "index was not hidden")

                    try await session.dropIndex(db: db, coll: "widgets", name: "name_1")
                    indexes = try await session.listIndexes(db: db, coll: "widgets")
                    try expect(!indexes.contains { $0.name == "name_1" }, "index was not dropped")

                    try await session.collMod(
                        db: db, coll: "widgets",
                        validation: ValidationSpec(
                            level: "moderate",
                            action: "warn",
                            validator: try BSONBridge.parseRelaxed("{ name: { $type: 'string' } }")
                        )
                    )
                    let validation = try await session.validation(db: db, coll: "widgets")
                    try expectEqual(validation.level, "moderate", "validationLevel after collMod")
                    try expectEqual(validation.action, "warn", "validationAction after collMod")

                    try await session.cloneCollection(db: db, coll: "widgets", toName: "widgets_copy")
                    let cloned = try await session.countDocuments(db: db, coll: "widgets_copy", filter: nil)
                    try expectEqual(cloned.value, 20, "cloned document count")

                    try await session.renameCollection(db: db, coll: "widgets_copy", toName: "widgets_renamed")
                    let collections = try await session.listCollections(db: db)
                    try expect(collections.contains { $0.name == "widgets_renamed" }, "rename did not take effect")

                    let deleted = try await session.deleteByIDs(db: db, coll: "widgets", ids: [1, 2, 3])
                    try expectEqual(deleted.deleted, 3, "deleteByIDs count")

                    let purged = try await session.deleteMany(db: db, coll: "widgets", filter: [:])
                    try expectEqual(purged.deleted, 17, "deleteMany count")

                    try await session.dropCollection(db: db, coll: "widgets")
                    try await session.dropDatabase(name: db)
                    let remaining = try await session.listDatabases()
                    try expect(!remaining.contains { $0.name == db }, "scratch database was not dropped")
                }
            },
        ]
    }

    // MARK: Error classification (CONN-5)

    private static var classificationCases: [SelfTestCase] {
        [
            SelfTestCase(area: area, name: "classify-connection-refused") {
                let result = await MongoSession(
                    target: target(uri: DevServers.refused, connectTimeoutMS: 3_000)
                ).test()
                try expect(!result.succeeded, "connecting to a closed port succeeded")
                guard case .network(let message)? = result.error else {
                    throw SelfTestFailure("expected .network, got \(String(describing: result.error))")
                }
                try expect(message.localizedCaseInsensitiveContains("refused"),
                           "message should say the connection was refused: '\(message)'")
            },

            SelfTestCase(area: area, name: "classify-unroutable-timeout") {
                let result = await MongoSession(
                    target: target(uri: DevServers.timingOut, connectTimeoutMS: 1_500)
                ).test()
                try expect(!result.succeeded, "connecting to a black hole succeeded")
                try expectEqual(result.error, .timeout, "classification of an unroutable address")
                try expect(result.elapsedMS < 6_000,
                           "the probe took \(Int(result.elapsedMS)) ms — the deadline is not being honoured")
            },

            SelfTestCase(area: area, name: "classify-bad-dns") {
                let result = await MongoSession(
                    target: target(uri: DevServers.badDNS, connectTimeoutMS: 5_000)
                ).test()
                try expect(!result.succeeded, "an unresolvable host resolved")
                guard case .network(let message)? = result.error else {
                    throw SelfTestFailure("expected .network, got \(String(describing: result.error))")
                }
                try expect(message.localizedCaseInsensitiveContains("resolve"),
                           "message should mention resolution: '\(message)'")
            },

            SelfTestCase(area: area, name: "classify-auth-required-no-credentials") {
                let result = await MongoSession(
                    target: target(uri: DevServers.authMissingCredentials, connectTimeoutMS: 5_000)
                ).test()
                try expect(!result.succeeded, "an unauthenticated connection to the auth server succeeded")
                switch result.error {
                case .auth, .permissionDenied:
                    break
                default:
                    throw SelfTestFailure("expected an auth failure, got \(String(describing: result.error))")
                }
            },

            SelfTestCase(area: area, name: "classify-wrong-password") {
                let uri = "mongodb://kalaki:definitely-not-the-password@127.0.0.1:27021/?authSource=admin"
                let result = await MongoSession(target: target(uri: uri, connectTimeoutMS: 5_000)).test()
                try expect(!result.succeeded, "a wrong password was accepted")
                guard case .auth = result.error else {
                    throw SelfTestFailure("expected .auth, got \(String(describing: result.error))")
                }
            },

            SelfTestCase(area: area, name: "classify-reader-write-denied") {
                let session = MongoSession(
                    target: target(uri: DevServers.authReader, name: "reader", connectTimeoutMS: 5_000)
                )
                do {
                    try await session.connect()
                    _ = try await session.insert(db: "shop", coll: "orders", documents: [["_id": "kalaki-t03-probe"]])
                    await session.disconnect()
                    throw SelfTestFailure("the read-only server user was allowed to write")
                } catch let error as KalakiError {
                    await session.disconnect()
                    guard case .permissionDenied(let message) = error else {
                        throw SelfTestFailure("expected .permissionDenied, got \(error)")
                    }
                    try expect(!message.isEmpty, "permission-denied message was empty")
                }
            },

            SelfTestCase(area: area, name: "reader-reads-in-scope-denied-outside") {
                // `reader` holds `read` on `shop` only, and the auth instance carries no seed
                // data — so an in-scope read succeeds with zero rows, and an out-of-scope read
                // must classify as .permissionDenied rather than as an auth or network failure.
                let session = MongoSession(
                    target: target(uri: DevServers.authReader, name: "reader", connectTimeoutMS: 5_000)
                )
                do {
                    try await session.connect()
                    let page = try await session.runQuery(QuerySpec(db: "shop", coll: "orders", limit: 3))
                    try expect(page.docs.isEmpty, "the auth instance should hold no seed data")

                    do {
                        _ = try await session.runQuery(QuerySpec(db: "config", coll: "settings", limit: 1))
                        throw SelfTestFailure("reader read outside its scope")
                    } catch let error as KalakiError {
                        guard case .permissionDenied = error else {
                            throw SelfTestFailure("expected .permissionDenied, got \(error)")
                        }
                    }
                    await session.disconnect()
                } catch {
                    await session.disconnect()
                    throw error
                }
            },
        ]
    }
}
