import Foundation
import MongoCore
import MongoKitten

/// T31 — NFR-3 resilience regression guards, run inside the real app process:
///
///     swift run Kalaki --selftest resilience
///
/// Registration: the integrator adds `+ ResilienceSelfTests.cases` to `Registry.selfTests`.
///
/// These are the cheap, deterministic half of the T31 resilience work — the half that is safe to
/// run on every build because it needs no server to be killed. The destructive drills
/// (`kill -9` mid-query / mid-import / mid-index-build, `SIGSTOP` for laptop sleep, replica-set
/// step-down, 30 rapid tab cycles) live in `Tests/KalakiKitTests/ResilienceTests.swift`, which
/// starts and kills its own disposable mongod on port 27097.
///
/// Each case here guards a defect that was found and fixed by those drills, so a regression is
/// caught by `--selftest` without anyone having to kill a database.
enum ResilienceSelfTests {

    static let area = "resilience"

    /// Scratch database for the conflict case. Dropped by the case that creates it.
    private static let scratchDatabase = DevServers.scratchDatabase(forTask: "t31")

    static var cases: [SelfTestCase] {
        [
            // MARK: Deadlines really bound the wall clock
            //
            // Found by the laptop-sleep drill: with the operation and the timer raced inside a
            // `withThrowingTaskGroup`, the group's implicit await on the uncancellable driver call
            // meant a 2 000 ms budget took 39.96 s to surface. Nothing about a black-holed host is
            // special to the driver, so this endpoint reproduces it without a `SIGSTOP`.
            SelfTestCase(area: area, name: "deadline-bounds-an-unroutable-host") {
                let session = MongoSession(
                    target: MongoTarget(
                        name: "black-hole",
                        uri: DevServers.timingOut,
                        connectTimeoutMS: 1_500,
                        socketTimeoutMS: 1_500,
                        maximumReconnectAttempts: 0
                    )
                )
                let clock = ContinuousClock()
                let start = clock.now
                let result = await session.test()
                let duration = clock.now - start
                let seconds = Double(duration.components.seconds)
                    + Double(duration.components.attoseconds) / 1e18
                await session.disconnect()

                try expect(!result.succeeded, "an unroutable address must not connect")
                try expectEqual(result.error, .timeout, "classification")
                try expect(
                    seconds < 8,
                    "the 1.5 s budget took \(String(format: "%.1f", seconds)) s to surface"
                )
            },

            // MARK: A connection that dies mid-query is a lost connection
            //
            // Found by the `kill -9` mid-query drill: MongoKitten reports this as
            // `MongoError(kind: .queryFailure, reason: .connectionClosed)`, which classified as
            // `.server(code: nil, …)`. `.server` is not `indicatesLostConnection`, so CONN-7 never
            // started reconnecting, the sidebar dot stayed green over a dead server, and the user
            // was told "Server error" about a server that no longer existed.
            SelfTestCase(area: area, name: "closed-connection-classifies-as-a-lost-network") {
                let closed = MongoErrorClassifier.classify(
                    MongoCore.MongoError(.queryFailure, reason: .connectionClosed)
                )
                guard case .network = closed else {
                    throw SelfTestFailure("a closed connection classified as \(closed)")
                }
                try expect(
                    closed.indicatesLostConnection,
                    "a closed connection must trigger the CONN-7 reconnect, got \(closed)"
                )

                for reason in [MongoCore.MongoError.Reason.noAvailableHosts, .handshakeFailed, .invalidReplyType] {
                    let classified = MongoErrorClassifier.classify(
                        MongoCore.MongoError(.queryFailure, reason: reason)
                    )
                    guard case .network = classified else {
                        throw SelfTestFailure("\(reason) classified as \(classified), expected .network")
                    }
                }
            },

            // MARK: A cancelled query does not strand a cursor
            //
            // Found by the cursor drill: `drain` killed the cursor only on its happy path, so every
            // query the user stopped left one open server-side until the session timeout reaped it.
            SelfTestCase(area: area, name: "cancelled-query-releases-its-cursor") {
                let session = MongoSession(
                    target: MongoTarget(
                        name: "cursor-guard",
                        uri: DevServers.standalone,
                        defaultDatabase: DevServers.Seeded.shop,
                        connectTimeoutMS: 8_000,
                        socketTimeoutMS: 30_000
                    )
                )
                try await session.connect()
                defer { Task { await session.disconnect() } }

                let baseline = try await openCursorTotal()

                let work = Task {
                    try await session.runQuery(
                        QuerySpec(
                            db: DevServers.Seeded.shop,
                            coll: DevServers.Seeded.ordersCollection,
                            sort: ["_id": -1],
                            limit: 40_000
                        )
                    )
                }
                try await Task.sleep(nanoseconds: 150_000_000)
                work.cancel()
                _ = try? await work.value

                var settled = false
                var observed = baseline
                for _ in 0 ..< 20 {
                    try await Task.sleep(nanoseconds: 500_000_000)
                    observed = try await openCursorTotal()
                    if observed <= baseline { settled = true; break }
                }
                try expect(
                    settled,
                    "open cursors stayed at \(observed) against a baseline of \(baseline) — "
                        + "the cancelled query stranded a cursor"
                )
            },

            // MARK: Two windows on one connection
            //
            // The hub must hand both windows the same session (one pool, not two), and a stale
            // save must be refused rather than silently overwriting the other window's work.
            SelfTestCase.mainActor(area: area, name: "two-windows-share-a-session-and-refuse-stale-saves") {
                let hub = SessionHub()
                let profile = MongoTarget(
                    name: "t31-two-windows",
                    uri: DevServers.standalone,
                    defaultDatabase: scratchDatabase,
                    connectTimeoutMS: 8_000,
                    socketTimeoutMS: 30_000
                )
                let windowA = hub.open(profile)
                let windowB = hub.open(profile)
                try expect(windowA === windowB, "the hub opened two pools for one connection")

                try await windowA.connect()
                let collection = "conflict"
                try? await windowA.dropCollection(db: scratchDatabase, coll: collection)
                _ = try await windowA.insert(
                    db: scratchDatabase,
                    coll: collection,
                    documents: [["_id": 1, "name": "original"]]
                )

                let loaded = try await windowA.runQuery(
                    QuerySpec(db: scratchDatabase, coll: collection, filter: ["_id": 1], limit: 1)
                ).docs.first
                let original = try expectUnwrap(loaded, "the seeded document")

                var byA = original
                byA["name"] = "changed-by-A"
                let saveA = try await windowA.replaceByID(
                    db: scratchDatabase,
                    coll: collection,
                    id: 1,
                    replacement: byA,
                    expectedVersion: original
                )
                try expectEqual(saveA.matched, 1, "window A's save")

                var byB = original
                byB["name"] = "changed-by-B"
                let saveB = try await windowB.replaceByID(
                    db: scratchDatabase,
                    coll: collection,
                    id: 1,
                    replacement: byB,
                    expectedVersion: original
                )
                try expectEqual(saveB.matched, 0, "the stale window's save must match nothing")

                let onServer = try await windowA.runQuery(
                    QuerySpec(db: scratchDatabase, coll: collection, filter: ["_id": 1], limit: 1)
                ).docs.first
                try expectEqual(onServer?["name"] as? String, "changed-by-A", "surviving value")

                try await windowA.dropDatabase(name: scratchDatabase)
                await hub.close(id: profile.id)
            },

            // MARK: Closing a tab really stops its work
            //
            // The 30-cycle drill's shell half: `stop()` must leave nothing running, so churning
            // tabs cannot pile up queries against the server.
            SelfTestCase.mainActor(area: area, name: "stopping-a-documents-tab-cancels-its-work") {
                let harness = try DocumentsSelfTests.makeHarness()
                harness.model.start()
                try await Task.sleep(nanoseconds: 80_000_000)
                harness.model.stop()

                var isRunning = true
                var phase = harness.model.phase
                for _ in 0 ..< 40 {
                    phase = harness.model.phase
                    if case .running = phase { isRunning = true } else { isRunning = false }
                    if !isRunning { break }
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                try expect(
                    !isRunning,
                    "the tab was still \(String(describing: phase)) four seconds after stop()"
                )
                await harness.tearDown()
            },
        ]
    }

    // MARK: - Probe

    /// `serverStatus().metrics.cursor.open.total` over a private driver connection, so the probe
    /// never contributes a cursor to the number it is measuring.
    private static func openCursorTotal() async throws -> Int64 {
        let db = try await MongoDatabase.connect(to: DevServers.standalone + "/admin")
        let connection = try await db.pool.next(for: .basic)
        let reply = try await connection.execute(
            ["serverStatus": 1],
            namespace: .administrativeCommand,
            sessionId: connection.implicitSessionId
        )
        let value = reply.documents.first?.int64(atPath: "metrics.cursor.open.total") ?? -1
        await HarnessProbe.disconnect(db)
        return value
    }
}
