import Foundation
import MongoKitten

/// End-to-end self-tests for the service layer, run headlessly against the live dev servers.
///
///     swift run Kalki --selftest mongo
///
/// Registration: the integrator adds `+ MongoSelfTests.cases` to `Registry.selfTests`.
/// Everything here talks to a real server — the seeded 1.2 M-document `shop.orders`, the
/// all-BSON-types `playground.mixed_types`, the auth-enforcing instance and the three
/// deliberately-broken endpoints. Nothing is mocked and nothing is skipped.
enum MongoSelfTests {

    static let area = "mongo"

    /// Scratch database for the mutating half. Dropped by the case that creates it.
    static let scratchDatabase = "kalki_test_t03_selftest"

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
            applicationName: "Kalki selftest",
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
            + writeCases + classificationCases + sshTunnelCases
            + changeStreamCases + profilerCases
    }

    // MARK: SSH tunnel (CONN-4)

    /// Live coverage of the tunnel, against the sshd on `127.0.0.1:22`.
    ///
    /// This machine has no key that loopback accepts and Kalki is not allowed to create one or
    /// touch `authorized_keys`, so the end-to-end *success* path cannot be proven here. What can
    /// be proven — and is, by actually spawning `/usr/bin/ssh` — is that a real failure is
    /// classified correctly, blamed on the tunnel rather than on MongoDB, and leaves no orphan.
    private static var sshTunnelCases: [SelfTestCase] {
        [
            SelfTestCase(area: area, name: "ssh-tunnel-auth-failure-is-classified") {
                try expect(
                    FileManager.default.isExecutableFile(atPath: ProcessTunnel.executablePath),
                    "\(ProcessTunnel.executablePath) is missing"
                )
                try expect(
                    LoopbackPort.accepts(port: 22, timeoutMS: 500),
                    "no sshd is listening on 127.0.0.1:22"
                )
                let before = SSHChildReaper.liveCount
                let config = SSHTunnelConfig(
                    host: "127.0.0.1",
                    port: 22,
                    user: "kalki-selftest-no-such-user",
                    authentication: .agent,
                    remotes: [SSHEndpoint(host: "127.0.0.1", port: 27_017)],
                    connectTimeoutSeconds: 5,
                    readinessTimeoutSeconds: 20
                )
                do {
                    let handle = try await ProcessTunnel.shared.open(config)
                    await handle.close()
                    throw SelfTestFailure("a tunnel opened with credentials loopback must reject")
                } catch let failure as SSHTunnelFailure {
                    try expectEqual(failure.kind, .authenticationFailed, "failure kind")
                    try expect(
                        failure.detail.hasPrefix("SSH tunnel:"),
                        "the user must be told this was the tunnel: '\(failure.detail)'"
                    )
                    guard case .auth = failure.kalkiError else {
                        throw SelfTestFailure("expected KalkiError.auth, got \(failure.kalkiError)")
                    }
                }
                try await Task.sleep(nanoseconds: 400_000_000)
                try expectEqual(SSHChildReaper.liveCount, before, "ssh children left behind")
            },

            SelfTestCase(area: area, name: "ssh-tunnel-failure-reaches-the-session-state") {
                // The whole point of the lane: a bastion that cannot be reached must surface as a
                // tunnel problem on the session, not as "server unreachable".
                let target = MongoTarget(
                    name: "bastion-selftest",
                    uri: DevServers.standalone,
                    defaultDatabase: "admin",
                    connectTimeoutMS: 4_000,
                    maximumReconnectAttempts: 0,
                    ssh: SSHTunnelOptions(
                        host: "nope.invalid",
                        user: "kalki",
                        authKind: .privateKey
                    )
                )
                let session = MongoSession(target: target)
                do {
                    try await session.connect()
                    await session.disconnect()
                    throw SelfTestFailure("connecting through an unresolvable bastion succeeded")
                } catch let error as KalkiError {
                    let text = error.errorDescription ?? ""
                    try expect(
                        text.contains("SSH tunnel:"),
                        "a tunnel failure must name the tunnel: '\(text)'"
                    )
                }
                let state = await session.state
                guard case .error(let published) = state else {
                    throw SelfTestFailure("session state was \(state), expected .error")
                }
                try expect(
                    (published.errorDescription ?? "").contains("SSH tunnel:"),
                    "published state lost the tunnel attribution: \(published)"
                )
                await session.disconnect()
            },

            SelfTestCase(area: area, name: "ssh-tunnel-refuses-tls-and-srv") {
                for uri in [
                    "mongodb://mongo.internal:27017/?tls=true",
                    "mongodb+srv://cluster.example.com/shop",
                ] {
                    do {
                        _ = try MongoURIRewriter.tunnelPlan(for: uri)
                        throw SelfTestFailure("\(uri) was accepted for tunnelling")
                    } catch let failure as SSHTunnelFailure {
                        try expectEqual(failure.kind, .unsupportedCombination, "kind for \(uri)")
                        try expect(
                            failure.detail.hasPrefix("SSH tunnel:"),
                            "refusal copy for \(uri): '\(failure.detail)'"
                        )
                    }
                }
            },

            SelfTestCase(area: area, name: "ssh-tunnel-plans-the-live-replica-set") {
                // The real rs0 seed list from DevServers — three members, therefore three
                // forwards and a pin, with the user warned about it.
                let plan = try MongoURIRewriter.tunnelPlan(for: DevServers.replicaSet)
                try expectEqual(plan.remotes.count, 3, "forwards for the rs0 seed list")
                try expect(plan.pinsToOneNode, "a tunnelled replica set must be pinned")
                try expect(!plan.notes.isEmpty, "pinning must be explained to the user")

                let locals = try (0 ..< 3).map { _ in
                    SSHEndpoint(host: "127.0.0.1", port: try LoopbackPort.reserve())
                }
                try expectEqual(Set(locals.map(\.port)).count, 3, "distinct local ports")

                let rewritten = try MongoURIRewriter.rebindingHosts(
                    DevServers.replicaSet,
                    to: locals,
                    pinToOneNode: plan.pinsToOneNode
                )
                try expect(
                    rewritten.contains("directConnection=true"),
                    "rewritten URI must pin the node: \(rewritten)"
                )
                try expect(
                    !rewritten.contains("replicaSet="),
                    "directConnection and replicaSet must not both be set: \(rewritten)"
                )
                try expect(
                    rewritten.contains("127.0.0.1:\(locals[0].port)"),
                    "rewritten URI must dial the forward: \(rewritten)"
                )
            },

            SelfTestCase(area: area, name: "ssh-tunnel-keeps-secrets-out-of-argv") {
                // `ps` shows every process's arguments to every user on the machine, so a secret
                // here would be a credential leak, not just untidy.
                let secret = "kalki-selftest-secret-\(UUID().uuidString)"
                let forwards = [
                    SSHTunnelHandle.Forward(
                        remote: SSHEndpoint(host: "mongo.internal", port: 27_017),
                        local: SSHEndpoint(host: "127.0.0.1", port: 51_999)
                    )
                ]
                for authentication in [
                    SSHTunnelConfig.Authentication.password(secret),
                    .privateKey(path: "/tmp/id_ed25519", passphrase: secret),
                ] {
                    let config = SSHTunnelConfig(
                        host: "bastion",
                        user: "kalki",
                        authentication: authentication,
                        remotes: [SSHEndpoint(host: "mongo.internal", port: 27_017)]
                    )
                    let argv = ProcessTunnel.arguments(for: config, forwards: forwards).joined(separator: " ")
                    try expect(!argv.contains(secret), "a secret reached argv: \(argv)")
                    try expect(
                        !config.redactedDescription.contains(secret),
                        "a secret reached the log description"
                    )
                }
            },
        ]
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
                } catch let error as KalkiError {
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
                    } catch let error as KalkiError {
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
                        } catch KalkiError.readOnlyProfile {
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
                let uri = "mongodb://kalki:definitely-not-the-password@127.0.0.1:27021/?authSource=admin"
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
                    _ = try await session.insert(db: "shop", coll: "orders", documents: [["_id": "kalki-t03-probe"]])
                    await session.disconnect()
                    throw SelfTestFailure("the read-only server user was allowed to write")
                } catch let error as KalkiError {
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
                    } catch let error as KalkiError {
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

    // MARK: Change streams (live tail)

    /// Scratch database for the change-stream cases. Never `shop`: a tail holds a server-side
    /// cursor and these cases insert, update and delete to make events happen.
    static let streamScratchDatabase = "kalki_test_t03_changestream"

    /// Scratch database for the profiler cases. Never `shop`, and never left profiling.
    static let profilerScratchDatabase = "kalki_test_t03_profiler"

    /// `metrics.cursor.open.total` — the server's own count of open cursors, which is how a leaked
    /// change stream is proved rather than assumed.
    static func openCursorTotal(_ session: MongoSession) async throws -> Int64 {
        try await session.rawServerStatus().int64(atPath: "metrics.cursor.open.total") ?? 0
    }

    /// Waits for a condition that becomes true asynchronously, failing rather than hanging.
    static func poll(
        seconds: Double,
        _ label: String,
        until condition: () async throws -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if try await condition() { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw SelfTestFailure("\(label) (waited \(seconds) s)")
    }

    /// Collects `count` events, or fails after `timeoutSeconds`.
    ///
    /// Racing the read against a sleeper matters: a change stream that never delivers would
    /// otherwise park the whole self-test run forever instead of reporting a failure.
    static func collect(
        _ stream: AsyncThrowingStream<ChangeEvent, Error>,
        count: Int,
        timeoutSeconds: Double = 20
    ) async throws -> [ChangeEvent] {
        try await withThrowingTaskGroup(of: [ChangeEvent].self) { group in
            group.addTask {
                var events: [ChangeEvent] = []
                for try await event in stream {
                    events.append(event)
                    if events.count >= count { break }
                }
                return events
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                throw SelfTestFailure("fewer than \(count) change events arrived in \(timeoutSeconds) s")
            }
            defer { group.cancelAll() }
            return try await group.next() ?? []
        }
    }

    /// Opens a tail, waits for its cursor to exist on the server, performs `write`, and returns
    /// the events plus what the cursor looked like while it was running.
    ///
    /// The stream is local to this function on purpose: when it returns, the consumer is gone,
    /// which is exactly the cancellation path a closed tab takes.
    static func tail(
        session: MongoSession,
        db: String,
        coll: String,
        options: ChangeStreamWatchOptions,
        count: Int,
        write: () async throws -> Void
    ) async throws -> (events: [ChangeEvent], cursorID: Int64, cursorsDuring: Int64) {
        let stream = try await session.watch(db: db, coll: coll, options: options)
        try await poll(seconds: 10, "the change-stream cursor never opened") {
            await !session.openChangeStreamCursorIDs.isEmpty
        }
        let cursorID = try expectUnwrap(await session.openChangeStreamCursorIDs.first, "cursor id")
        let during = try await openCursorTotal(session)
        // Only write once the cursor exists: a change stream starts "now", so an insert that
        // lands first is legitimately never reported and the case would fail for the wrong reason.
        try await write()
        let events = try await collect(stream, count: count)
        return (events, cursorID, during)
    }

    private static var changeStreamCases: [SelfTestCase] {
        [
            SelfTestCase(area: area, name: "change-stream-refuses-a-standalone") {
                // The dev standalone has no oplog. The user must be told that, not handed the
                // server's own "$changeStream is only supported on replica sets".
                try await withSession { session in
                    do {
                        _ = try await session.watch(
                            db: DevServers.Seeded.playground,
                            coll: "empty_collection"
                        )
                        throw SelfTestFailure("a standalone opened a change stream")
                    } catch let error as KalkiError {
                        try expectEqual(
                            ChangeStreamFault.from(error),
                            .requiresReplicaSet,
                            "classification of a standalone watch"
                        )
                        let message = try expectUnwrap(error.errorDescription, "error message")
                        try expect(
                            message.localizedCaseInsensitiveContains("replica set"),
                            "the message must say why: '\(message)'"
                        )
                    }
                }
            },

            SelfTestCase(area: area, name: "change-stream-delivers-insert-update-delete") {
                try await withSession(uri: DevServers.replicaSet) { session in
                    let db = streamScratchDatabase
                    try? await session.dropDatabase(name: db)
                    try await session.createCollection(db: db, name: "events")

                    let baseline = try await openCursorTotal(session)
                    var options = ChangeStreamWatchOptions()
                    options.fullDocument = .updateLookup
                    options.maxAwaitTimeMS = 300

                    let outcome = try await tail(
                        session: session,
                        db: db,
                        coll: "events",
                        options: options,
                        count: 3
                    ) {
                        _ = try await session.insert(
                            db: db,
                            coll: "events",
                            documents: [["_id": "e1", "status": "new"]]
                        )
                        _ = try await session.setFields(
                            db: db,
                            coll: "events",
                            id: "e1",
                            fields: ["status": "done"]
                        )
                        _ = try await session.deleteByIDs(db: db, coll: "events", ids: ["e1"])
                    }

                    try expectEqual(outcome.events.count, 3, "events received")
                    try expect(outcome.cursorsDuring > baseline,
                               "the server did not report the tail's cursor as open")

                    let insert = outcome.events[0]
                    try expectEqual(insert.operation, .insert, "first operation")
                    try expectEqual(insert.namespace?.database, db, "event database")
                    try expectEqual(insert.namespace?.collection, "events", "event collection")
                    try expectEqual(
                        insert.fullDocument?.string(atPath: "status"),
                        "new",
                        "fullDocument of the insert"
                    )
                    try expectEqual(
                        insert.documentKey?["_id"] as? String,
                        "e1",
                        "documentKey of the insert"
                    )
                    try expect(insert.clusterTime != nil, "the insert carried no clusterTime")
                    try expect(!insert.resumeToken.raw.isEmpty, "the insert carried no resume token")

                    let update = outcome.events[1]
                    try expectEqual(update.operation, .update, "second operation")
                    try expectEqual(
                        update.updateDescription?.updatedFields.string(atPath: "status"),
                        "done",
                        "updated field"
                    )
                    try expectEqual(
                        update.fullDocument?.string(atPath: "status"),
                        "done",
                        "updateLookup post-image"
                    )

                    let delete = outcome.events[2]
                    try expectEqual(delete.operation, .delete, "third operation")
                    try expectEqual(
                        delete.documentKey?["_id"] as? String,
                        "e1",
                        "documentKey of the delete"
                    )
                    try expect(delete.fullDocument == nil, "a delete cannot carry a fullDocument")

                    // Tokens must be strictly ordered — a live tail sorts by them.
                    try expect(
                        insert.resumeToken != update.resumeToken
                            && update.resumeToken != delete.resumeToken,
                        "two events shared a resume token"
                    )

                    // NFR-3: stopping the tail must release the cursor, both in Kalki's own
                    // bookkeeping and on the server.
                    try await poll(seconds: 5, "the session still lists an open change-stream cursor") {
                        await session.openChangeStreamCursorIDs.isEmpty
                    }
                    try await poll(seconds: 10, "cursor \(outcome.cursorID) was leaked on the server") {
                        try await openCursorTotal(session) <= baseline
                    }
                    try expectEqual(await session.liveChangeStreamCount, 0, "live tails after cancel")

                    try await session.dropDatabase(name: db)
                }
            },

            SelfTestCase(area: area, name: "change-stream-resumes-from-its-token") {
                // The whole point of a resume token: changes that happen while nothing is
                // watching must still be delivered when the tail comes back.
                try await withSession(uri: DevServers.replicaSet) { session in
                    let db = streamScratchDatabase
                    try? await session.dropDatabase(name: db)
                    try await session.createCollection(db: db, name: "resume")

                    var options = ChangeStreamWatchOptions()
                    options.maxAwaitTimeMS = 300

                    let first = try await tail(
                        session: session,
                        db: db,
                        coll: "resume",
                        options: options,
                        count: 1
                    ) {
                        _ = try await session.insert(
                            db: db, coll: "resume", documents: [["_id": "r1"]]
                        )
                    }
                    let token = try expectUnwrap(first.events.first?.resumeToken, "first token")

                    // Nothing is watching for these two.
                    _ = try await session.insert(
                        db: db,
                        coll: "resume",
                        documents: [["_id": "r2"], ["_id": "r3"]]
                    )

                    let resumed = try await tail(
                        session: session,
                        db: db,
                        coll: "resume",
                        options: options.resuming(after: token),
                        count: 2
                    ) {
                        // No write needed: a resumed stream replays what it missed.
                    }
                    try expectEqual(resumed.events.count, 2, "replayed events")
                    try expectEqual(
                        resumed.events.map { $0.documentKey?["_id"] as? String },
                        ["r2", "r3"],
                        "replayed document keys, in oplog order"
                    )
                    try expect(
                        resumed.events.allSatisfy { $0.resumeToken != token },
                        "a resumed stream must not re-deliver the event it resumed after"
                    )

                    try await session.dropDatabase(name: db)
                }
            },

            SelfTestCase(area: area, name: "change-stream-is-torn-down-by-disconnect") {
                // A tail holds its own non-pooled connection, so closing the session has to stop
                // it explicitly or the cursor and the Task both outlive the connection.
                let session = MongoSession(target: target(uri: DevServers.replicaSet, name: "rs0"))
                do {
                    try await session.connect()
                    let db = streamScratchDatabase
                    try? await session.dropDatabase(name: db)
                    try await session.createCollection(db: db, name: "teardown")

                    let baseline = try await openCursorTotal(session)
                    var options = ChangeStreamWatchOptions()
                    options.maxAwaitTimeMS = 300
                    let stream = try await session.watch(db: db, coll: "teardown", options: options)
                    try await poll(seconds: 10, "the change-stream cursor never opened") {
                        await !session.openChangeStreamCursorIDs.isEmpty
                    }
                    try expect(try await openCursorTotal(session) > baseline,
                               "the server never reported the tail's cursor")

                    await session.disconnect()
                    try expectEqual(await session.liveChangeStreamCount, 0, "live tails after disconnect")

                    // The consumer is still holding the stream; it must end, not hang.
                    let events = try await withThrowingTaskGroup(of: Int.self) { group in
                        group.addTask {
                            var seen = 0
                            for try await _ in stream { seen += 1 }
                            return seen
                        }
                        group.addTask {
                            try await Task.sleep(nanoseconds: 15_000_000_000)
                            throw SelfTestFailure("the stream did not end when the session disconnected")
                        }
                        defer { group.cancelAll() }
                        return try await group.next() ?? 0
                    }
                    try expectEqual(events, 0, "events after disconnect")

                    // Reconnect to check the server's side, since the old pool is gone.
                    try await session.connect()
                    try await poll(seconds: 10, "the tail's cursor outlived the session") {
                        try await openCursorTotal(session) <= baseline
                    }
                    try await session.dropDatabase(name: db)
                    await session.disconnect()
                } catch {
                    await session.disconnect()
                    throw error
                }
            },
        ]
    }

    // MARK: Profiler

    private static var profilerCases: [SelfTestCase] {
        [
            SelfTestCase(area: area, name: "profiler-round-trip-in-a-scratch-database") {
                try await withSession { session in
                    let db = profilerScratchDatabase
                    try? await session.dropDatabase(name: db)
                    try await session.createCollection(db: db, name: "widgets")

                    let documents: [Document] = (0 ..< 500).map { ["_id": $0, "value": $0] }
                    _ = try await session.insert(db: db, coll: "widgets", documents: documents)

                    let before = try await session.profilingStatus(db: db)
                    try expectEqual(before.database, db, "status database")
                    try expect(before.slowMS > 0, "slowms was \(before.slowMS)")

                    // Level 2 on a scratch database only, and never with slowms or sampleRate —
                    // those two are server-wide and this run must leave the server as it found it.
                    let previous = try await session.setProfilingLevel(db: db, level: .all)
                    try expectEqual(previous.level, before.level, "the reply reports the old level")

                    do {
                        let live = try await session.profilingStatus(db: db)
                        try expectEqual(live.level, .all, "level after enabling")
                        try expect(live.isRecording, "level 2 must count as recording")

                        // An unindexed equality match over 500 documents: one row back, the whole
                        // collection read — the shape the efficiency figure exists to expose.
                        _ = try await session.runQuery(
                            QuerySpec(db: db, coll: "widgets", filter: ["value": 499], limit: 10)
                        )

                        var entries: [ProfilerEntry] = []
                        try await poll(seconds: 10, "no profiler entry appeared for \(db).widgets") {
                            entries = try await session.profilerEntries(db: db, limit: 50)
                            return entries.contains { $0.ns == "\(db).widgets" && $0.op == "query" }
                        }
                        let query = try expectUnwrap(
                            entries.first { $0.ns == "\(db).widgets" && $0.op == "query" },
                            "the profiled find"
                        )
                        try expectEqual(query.nreturned, 1, "documents returned")
                        try expectEqual(query.docsExamined, 500, "documents examined")
                        try expectEqual(query.keysExamined, 0, "keys examined by a collection scan")
                        try expect(query.efficiency.isCollectionScan, "the scan was not detected")
                        try expectEqual(query.efficiency.verdict, .severe, "efficiency verdict")
                        try expect(
                            query.planSummary?.contains("COLLSCAN") ?? false,
                            "planSummary was \(query.planSummary ?? "nil")"
                        )
                        try expect(query.millis >= 0, "millis was \(query.millis)")
                        try expect(!query.command.isEmpty, "the entry carried no command")
                        try expect(query.client?.isEmpty == false, "client was not recorded")
                        // `appName` is deliberately not asserted: MongoKitten builds its handshake
                        // with `clientDetails: nil` (`MongoClient/Cluster.swift`), so it never
                        // sends `MongoTarget.applicationName` to the server and no Kalki
                        // connection is ever named in `system.profile` or `$currentOp`. The
                        // decoder reads the field because the server does write it for clients
                        // that send one; nothing on this connection can make it appear.
                        try expect(query.appName == nil,
                                   "MongoKitten started sending appName — assert it properly now")

                        // Newest first, and Kalki's own reads of system.profile stay out of the way.
                        let all = try await session.profilerEntries(db: db, limit: 100)
                        try expect(
                            all.allSatisfy { $0.ns != "\(db).system.profile" },
                            "the profiler is reporting its own reads"
                        )
                        try expect(
                            zip(all, all.dropFirst()).allSatisfy { $0.ts >= $1.ts },
                            "entries are not newest-first"
                        )

                        // A filter narrows the result to exactly one namespace.
                        let filtered = try await session.profilerEntries(
                            db: db,
                            filter: ["ns": "\(db).widgets"],
                            limit: 50
                        )
                        try expect(!filtered.isEmpty, "a filtered read returned nothing")
                        try expect(
                            filtered.allSatisfy { $0.ns == "\(db).widgets" },
                            "the filter was not applied"
                        )
                    } catch {
                        // Teardown runs whatever happened: a self-test that leaves level 2 on is
                        // a self-test that changed the server.
                        _ = try? await session.setProfilingLevel(db: db, level: before.level)
                        try? await session.dropDatabase(name: db)
                        throw error
                    }

                    let restored = try await session.setProfilingLevel(db: db, level: before.level)
                    try expectEqual(restored.level, .all, "the reply reports the level being replaced")
                    try expectEqual(
                        try await session.profilingStatus(db: db).level,
                        before.level,
                        "level after restoring"
                    )
                    try await session.dropDatabase(name: db)
                }
            },

            SelfTestCase(area: area, name: "profiler-is-empty-when-never-enabled") {
                // `system.profile` does not exist until profiling is first switched on. That is an
                // empty profiler, not an error.
                try await withSession { session in
                    let db = profilerScratchDatabase + "_untouched"
                    try? await session.dropDatabase(name: db)
                    try await session.createDatabase(name: db, firstCollection: "seed")
                    do {
                        let status = try await session.profilingStatus(db: db)
                        try expectEqual(status.level, .off, "a fresh database must not be profiling")
                        let entries = try await session.profilerEntries(db: db, limit: 10)
                        try expect(entries.isEmpty, "got \(entries.count) entries from a missing system.profile")
                    } catch {
                        try? await session.dropDatabase(name: db)
                        throw error
                    }
                    try await session.dropDatabase(name: db)
                }
            },

            SelfTestCase(area: area, name: "profiler-level-is-blocked-on-a-read-only-profile") {
                // CONN-8: turning the profiler on writes to server configuration and outlives the
                // app, so it is a mutation however much it looks like a diagnostic.
                try await withSession(readOnly: true) { session in
                    do {
                        _ = try await session.setProfilingLevel(db: DevServers.Seeded.playground, level: .all)
                        throw SelfTestFailure("a read-only profile switched server profiling on")
                    } catch KalkiError.readOnlyProfile {
                        // Reading the setting is still allowed.
                        let status = try await session.profilingStatus(db: DevServers.Seeded.playground)
                        try expect(status.slowMS > 0, "a read-only profile could not read the setting")
                    }
                }
            },
        ]
    }
}
