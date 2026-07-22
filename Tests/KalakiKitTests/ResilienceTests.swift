import Foundation
import MongoCore
import MongoKitten
import XCTest

@testable import KalakiKit

/// T31 — NFR-3 resilience drills, run against a **real** disposable `mongod` these tests start,
/// freeze, `kill -9` and restart.
///
/// The shared dev servers on 27017 / 27018-20 / 27021 are never killed here: other agents depend
/// on them and ORCHESTRATION §5 forbids it. The kill drills therefore use their own server on
/// ``DrillServer/port`` with its own dbpath, so a `kill -9` is genuinely a `kill -9` of a real
/// mongod without collateral damage. The two exceptions are deliberate and non-destructive:
/// the cursor-leak drill only *reads* `shop` on 27017, and the failover drill uses
/// `replSetStepDown` on `rs0`, which is the only way to exercise a real election.
final class ResilienceTests: XCTestCase {

    // MARK: - Disposable server under test

    /// A mongod this suite owns completely: it may be frozen, killed and restarted at will.
    enum DrillServer {

        static let port = 27097
        static let uri = "mongodb://127.0.0.1:\(port)"
        static let database = "kalaki_test_resilience"

        static var dataPath: String { NSHomeDirectory() + "/.kalaki-dev/data/resilience" }
        static var logPath: String { NSHomeDirectory() + "/.kalaki-dev/logs/resilience.log" }

        static func uri(database: String) -> String { uri + "/" + database }

        /// Runs a shell command and returns its trimmed stdout.
        @discardableResult
        static func shell(_ command: String) -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = ["-lc", command]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = Pipe()
            do { try process.run() } catch { return "" }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// PID of the mongod listening on ``port``, or `nil` when nothing is listening.
        static func pid() -> Int32? {
            Int32(shell("lsof -nP -iTCP:\(port) -sTCP:LISTEN -t 2>/dev/null | head -1"))
        }

        static var mongod: String {
            let found = shell("command -v mongod")
            return found.isEmpty ? "/opt/homebrew/bin/mongod" : found
        }

        /// Starts the server if it is not already listening, and waits until it answers.
        @discardableResult
        static func start() -> Bool {
            if tcpAnswers() { return true }
            shell("mkdir -p '\(dataPath)' '\(NSHomeDirectory())/.kalaki-dev/logs'")
            shell("rm -f '\(dataPath)/mongod.lock'")
            shell("""
                '\(mongod)' --dbpath '\(dataPath)' --port \(port) --bind_ip 127.0.0.1 \
                            --logpath '\(logPath)' --fork
                """)
            return waitUntilReachable(timeout: 40)
        }

        /// `kill -9`: no clean shutdown, sockets die mid-flight. The drill the PRD asks for.
        static func kill9() {
            guard let pid = pid() else { return }
            kill(pid, SIGKILL)
            _ = waitUntilUnreachable(timeout: 15)
        }

        /// Freezes the process. The socket stays open but nothing is ever answered — which is
        /// exactly what a sleeping laptop looks like from the client side: a black hole, not a
        /// reset.
        static func freeze() -> Int32? {
            guard let pid = pid() else { return nil }
            kill(pid, SIGSTOP)
            return pid
        }

        static func thaw(_ pid: Int32) { kill(pid, SIGCONT) }

        static func waitUntilReachable(timeout: TimeInterval) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if tcpAnswers() { return true }
                usleep(200_000)
            }
            return tcpAnswers()
        }

        static func waitUntilUnreachable(timeout: TimeInterval) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if !tcpAnswers() { return true }
                usleep(100_000)
            }
            return !tcpAnswers()
        }

        /// True when a TCP connect to the port succeeds. Deliberately not a mongosh call: the
        /// freeze drill needs "port open but dead" to be distinguishable from "gone".
        static func tcpAnswers() -> Bool {
            let descriptor = socket(AF_INET, SOCK_STREAM, 0)
            guard descriptor >= 0 else { return false }
            defer { close(descriptor) }
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = UInt16(port).bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let result = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                    Darwin.connect(descriptor, raw, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            return result == 0
        }
    }

    // MARK: - Helpers

    private func drillTarget(
        name: String,
        uri: String = DrillServer.uri,
        database: String? = DrillServer.database,
        connectTimeoutMS: Int = 3_000,
        socketTimeoutMS: Int = 8_000,
        reconnectAttempts: Int = 5
    ) -> MongoTarget {
        MongoTarget(
            name: name,
            uri: uri,
            defaultDatabase: database,
            connectTimeoutMS: connectTimeoutMS,
            socketTimeoutMS: socketTimeoutMS,
            applicationName: "KalakiResilienceDrill",
            maximumReconnectAttempts: reconnectAttempts
        )
    }

    /// Fills `collection` on the drill server, over a driver connection that is closed again so
    /// the drill's own session is the only client left.
    private func seedDrill(collection: String, count: Int) async throws {
        let db = try await MongoDatabase.connect(to: DrillServer.uri(database: DrillServer.database))
        try? await db[collection].drop()
        var documents: [Document] = []
        documents.reserveCapacity(500)
        for index in 0 ..< count {
            documents.append([
                "_id": index,
                "name": "row-\(index)",
                "payload": String(repeating: "x", count: 256),
                "bucket": index % 7,
            ])
            if documents.count == 500 {
                _ = try await db[collection].insertMany(documents)
                documents.removeAll(keepingCapacity: true)
            }
        }
        if !documents.isEmpty { _ = try await db[collection].insertMany(documents) }
        await HarnessProbe.disconnect(db)
    }

    /// `serverStatus().metrics.cursor.open.total` read over a private driver connection, so the
    /// probe itself never contributes a cursor to the number it is measuring.
    private func openCursorTotal(uri: String) async throws -> Int64 {
        let db = try await MongoDatabase.connect(to: uri + "/admin")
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

    override func setUp() async throws {
        try await super.setUp()
        // Skipped before the drill server is started, so a default `swift test` never pays for it.
        try TestEnv.skipUnlessHeavySuitesEnabled("ResilienceTests")
        XCTAssertTrue(DrillServer.start(), "the drill mongod on \(DrillServer.port) would not start")
    }

    override func tearDown() async throws {
        _ = DrillServer.start()
        try await super.tearDown()
    }

    // MARK: - Drill 1 — kill -9 mid-query

    /// Killing the server underneath a running query must produce a classified ``KalakiError``
    /// (never a raw driver error, never a hang), must not leave the session claiming `.connected`,
    /// and the session must come back once the server returns.
    func testKillMinusNineMidQueryClassifiesAndRecovers() async throws {
        try await seedDrill(collection: "wide", count: 3_000)

        let session = MongoSession(target: drillTarget(name: "kill-mid-query"))
        try await session.connect()
        let connected = await session.state
        XCTAssertEqual(connected, .connected)

        // A per-document JavaScript predicate slow enough that the kill lands mid-flight.
        let query = QuerySpec(
            db: DrillServer.database,
            coll: "wide",
            filter: ["$where": "var x = 0; for (var i = 0; i < 40000; i++) { x += i; } return true;"],
            limit: 3_000,
            maxTimeMS: 30_000
        )
        async let outcome: Result<QueryPage, Error> = {
            do { return .success(try await session.runQuery(query)) } catch { return .failure(error) }
        }()

        try await Task.sleep(nanoseconds: 500_000_000)
        DrillServer.kill9()

        var queryFailure: Error?
        if case .failure(let error) = await outcome {
            queryFailure = error
            XCTAssertTrue(
                error is KalakiError,
                "a killed server must surface a classified KalakiError, got \(type(of: error)): \(error)"
            )
        }

        let afterKill = await session.state
        XCTAssertNotEqual(
            afterKill,
            .connected,
            "the session still claimed .connected after kill -9 (query failed with "
                + "\(queryFailure.map { String(describing: $0) } ?? "no error"))"
        )

        XCTAssertTrue(DrillServer.start())

        var recovered = false
        for _ in 0 ..< 60 {
            if let count = try? await session.countDocuments(
                db: DrillServer.database,
                coll: "wide",
                filter: nil,
                timeoutMS: 3_000
            ), count.value > 0 {
                recovered = true
                break
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        XCTAssertTrue(recovered, "the session never recovered after the server came back")
        let finalState = await session.state
        XCTAssertEqual(finalState, .connected)
        await session.disconnect()
    }

    // MARK: - Drill 2 — kill -9 mid-import

    /// A `kill -9` in the middle of a real ``ImportEngine`` run must end with a classified,
    /// human-readable failure and honest counts — never a crash, never a hang, never a summary
    /// that claims rows landed when the server was already dead.
    func testKillMinusNineMidImportEndsWithClassifiedFailure() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-resilience-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let file = directory.appendingPathComponent("rows.ndjson")
        var lines: [String] = []
        lines.reserveCapacity(120_000)
        let padding = String(repeating: "y", count: 240)
        for index in 0 ..< 120_000 {
            lines.append(#"{"_id": \#(index), "name": "row-\#(index)", "pad": "\#(padding)"}"#)
        }
        try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)

        let session = MongoSession(target: drillTarget(name: "kill-mid-import"))
        try await session.connect()
        try? await session.dropCollection(db: DrillServer.database, coll: "imported")

        var options = ImportOptions()
        options.format = .ndjson
        options.mode = .insert
        options.batchSize = 200
        options.stopsOnError = false

        let request = ImportRequest(
            url: file,
            database: DrillServer.database,
            collection: "imported",
            options: options
        )

        async let outcome: Result<ImportSummary, Error> = {
            do {
                return .success(
                    try await ImportEngine.run(session: session, request: request, progress: { _ in })
                )
            } catch {
                return .failure(error)
            }
        }()

        try await Task.sleep(nanoseconds: 900_000_000)
        DrillServer.kill9()

        switch await outcome {
        case .success(let summary):
            // The engine may finish by recording per-row failures instead of throwing, as long as
            // it reports them rather than silently claiming success.
            XCTAssertTrue(
                summary.failed > 0 || summary.wasCancelled || summary.inserted < summary.rowsRead,
                "the import claimed a clean run of \(summary.inserted) rows after the server was killed"
            )
            for error in summary.errors.prefix(3) {
                XCTAssertFalse(error.message.isEmpty, "an import row error carried no message")
            }
        case .failure(let error):
            XCTAssertTrue(
                error is KalakiError || error is CancellationError,
                "the import surfaced an unclassified \(type(of: error)): \(error)"
            )
        }

        XCTAssertTrue(DrillServer.start())

        // Proof the kill really landed mid-import rather than before it started: rows are on the
        // server, and fewer than the file holds.
        var landed: Int64 = -1
        for _ in 0 ..< 40 {
            if let count = try? await session.countDocuments(
                db: DrillServer.database,
                coll: "imported",
                filter: nil,
                timeoutMS: 5_000
            ) {
                landed = count.value
                break
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        XCTAssertGreaterThan(landed, 0, "the import never reached the server before the kill")
        XCTAssertLessThan(landed, 120_000, "the import somehow finished before the server was killed")

        await session.disconnect()
    }

    // MARK: - Drill 3 — kill -9 mid index build

    func testKillMinusNineMidIndexBuildClassifiesAndCatalogueRecovers() async throws {
        try await seedDrill(collection: "indexed", count: 40_000)

        let session = MongoSession(target: drillTarget(name: "kill-mid-index"))
        try await session.connect()

        async let outcome: Result<Void, Error> = {
            do {
                try await session.createIndex(
                    db: DrillServer.database,
                    coll: "indexed",
                    keys: ["payload": 1, "name": -1, "bucket": 1]
                )
                return .success(())
            } catch {
                return .failure(error)
            }
        }()

        try await Task.sleep(nanoseconds: 120_000_000)
        DrillServer.kill9()

        if case .failure(let error) = await outcome {
            XCTAssertTrue(
                error is KalakiError,
                "the index build surfaced an unclassified \(type(of: error)): \(error)"
            )
        }

        XCTAssertTrue(DrillServer.start())

        var indexes: [IndexInfo] = []
        for _ in 0 ..< 60 {
            if let list = try? await session.listIndexes(db: DrillServer.database, coll: "indexed") {
                indexes = list
                break
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        XCTAssertFalse(indexes.isEmpty, "listIndexes never recovered after the server came back")
        XCTAssertTrue(indexes.contains { $0.name == "_id_" })
        await session.disconnect()
    }

    // MARK: - Drill 4 — laptop sleep during a connection

    /// SIGSTOP is what sleep looks like to a client: the port still accepts, but no byte ever
    /// comes back. Kalaki must hit its own deadline and classify the failure instead of blocking a
    /// task forever, and must work again once the machine wakes.
    func testFrozenServerTimesOutAndRecoversOnWake() async throws {
        let session = MongoSession(
            target: drillTarget(name: "sleep-drill", connectTimeoutMS: 2_000, socketTimeoutMS: 2_000)
        )
        try await session.connect()

        guard let pid = DrillServer.freeze() else {
            return XCTFail("could not find the drill mongod to freeze")
        }
        var thawed = false
        defer { if !thawed { DrillServer.thaw(pid) } }

        let clock = ContinuousClock()
        let start = clock.now
        var caught: Error?
        do { _ = try await session.serverStatus() } catch { caught = error }
        let duration = clock.now - start
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18

        XCTAssertNotNil(caught, "a frozen server must not produce a successful reply")
        XCTAssertTrue(caught is KalakiError, "the frozen server produced \(String(describing: caught))")
        XCTAssertLessThan(seconds, 10, "the call hung for \(seconds)s against a 2 s budget")

        DrillServer.thaw(pid)
        thawed = true

        var recovered = false
        for _ in 0 ..< 40 {
            if (try? await session.serverStatus()) != nil { recovered = true; break }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        XCTAssertTrue(recovered, "the session never recovered after the server was thawed")
        await session.disconnect()
    }

    // MARK: - Drill 5 — 30 rapid tab open/close cycles

    /// STATE-9 / NFR-3, shell half: opening and closing tabs as fast as the main actor allows must
    /// leave no tab, no materialised view and no registered close guard behind.
    @MainActor
    func testThirtyRapidTabOpenCloseCyclesLeaveNoState() async throws {
        let profile = ConnectionProfile(
            name: "tab-cycles",
            environment: .dev,
            uriString: DrillServer.uri(database: DrillServer.database)
        )
        let harness = WorkspaceSelfTests.makeHarness(profiles: [profile])
        defer { Task { await harness.tearDown() } }

        harness.hub.open(profile.mongoTarget)

        for index in 0 ..< 30 {
            harness.model.openTab(
                kind: .documents,
                target: TabTarget(
                    connectionID: profile.id,
                    database: DrillServer.database,
                    collection: "cycle-\(index)"
                ),
                inNewTab: true
            )
            let opened = try XCTUnwrap(harness.model.tabs.last, "tab \(index) was never opened")
            harness.model.tabActions.registerCloseGuard(for: opened.id) { .close }
            harness.model.closeTab(id: opened.id)
        }

        XCTAssertTrue(
            harness.model.tabs.isEmpty,
            "\(harness.model.tabs.count) tabs survived 30 open/close cycles"
        )
        XCTAssertTrue(
            harness.model.materialisedTabs.isEmpty,
            "\(harness.model.materialisedTabs.count) materialised tab views leaked"
        )
        XCTAssertNil(harness.model.activeTabID)
        XCTAssertFalse(
            harness.model.tabActions.hasUnsavedWork(tab: UUID()),
            "the action hub answered for a tab that does not exist"
        )
    }

    /// The same drill with real work behind it: 30 ``DocumentsModel`` start/stop cycles, each one
    /// firing a real query, count and stats fan-out and being torn down ~60 ms later. Every cycle
    /// must be cancelled by `stop()`, and the server's open-cursor count must be back at baseline.
    ///
    /// Run against the drill server rather than 27017 on purpose: `metrics.cursor.open.total` is a
    /// process-wide gauge, and on the shared server the other agents' traffic makes the number
    /// meaningless. Here Kalaki is the only client, so the count is an exact measurement.
    func testThirtyRapidDocumentTabCyclesLeaveNoCursors() async throws {
        try await seedDrill(collection: "cycles", count: 20_000)

        let baseline = try await openCursorTotal(uri: DrillServer.uri)

        for _ in 0 ..< 30 {
            let context = try await MainActor.run { try makeDocumentsContext(collection: "cycles") }
            await MainActor.run { context.model.start() }
            try await Task.sleep(nanoseconds: 60_000_000)
            await MainActor.run { context.model.stop() }
            await context.session.disconnect()
            context.dispose()
        }

        try await Task.sleep(nanoseconds: 2_000_000_000)
        let after = try await openCursorTotal(uri: DrillServer.uri)
        XCTAssertLessThanOrEqual(
            after,
            baseline,
            "open cursors went \(baseline) → \(after) across 30 tab cycles — cursors were leaked"
        )
    }

    /// A real ``DocumentsModel`` wired to the drill server, with isolated defaults and storage.
    @MainActor
    private func makeDocumentsContext(collection: String) throws -> DocumentsContext {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-t31-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let suiteName = "kalaki.t31.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName), "isolated defaults")
        let settings = SettingsStore(defaults: defaults)
        let history = HistoryStore(
            directory: directory,
            fileName: "history.json",
            retentionLimit: { [weak settings] in settings?.historyRetention.limit }
        )
        let toasts = ToastCenter()
        toasts.autoDismissSeconds = 3_600

        var profile = ConnectionProfile(
            name: "t31-drill",
            environment: .dev,
            uriString: DrillServer.uri(database: DrillServer.database)
        )
        profile.advanced.connectTimeoutMS = 8_000
        profile.advanced.socketTimeoutMS = 30_000

        let session = MongoSession(profile: profile, secret: nil)
        let model = DocumentsModel(
            tabID: UUID(),
            target: TabTarget(
                connectionID: profile.id,
                database: DrillServer.database,
                collection: collection
            ),
            database: DrillServer.database,
            collection: collection,
            session: session,
            profile: profile,
            settings: settings,
            history: history,
            toasts: toasts
        )
        return DocumentsContext(model: model, session: session, directory: directory, suiteName: suiteName)
    }

    private struct DocumentsContext: @unchecked Sendable {
        let model: DocumentsModel
        let session: MongoSession
        let directory: URL
        let suiteName: String

        func dispose() {
            UserDefaults.standard.removeSuite(named: suiteName)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    // MARK: - Drill 6 — two windows, one connection, same document

    /// CRUD-2: two windows share one ``MongoSession`` through the hub. When both edit the same
    /// document, the second save must be refused as a conflict rather than silently overwriting.
    func testTwoWindowsMutatingSameDocumentDetectConflict() async throws {
        let collection = "shared_doc"
        try await seedDrill(collection: collection, count: 1)

        let profile = drillTarget(name: "two-windows")
        let hub = await SessionHub()
        let sessionA = await hub.open(profile)
        let sessionB = await hub.open(profile)
        XCTAssertTrue(sessionA === sessionB, "the hub handed two windows two different pools")

        try await sessionA.connect()

        let loaded = try await sessionA.runQuery(
            QuerySpec(db: DrillServer.database, coll: collection, filter: ["_id": 0], limit: 1)
        ).docs.first
        let original = try XCTUnwrap(loaded, "the seeded document was not readable")

        var editedByA = original
        editedByA["name"] = "changed-by-A"
        let resultA = try await sessionA.replaceByID(
            db: DrillServer.database,
            coll: collection,
            id: 0,
            replacement: editedByA,
            expectedVersion: original
        )
        XCTAssertEqual(resultA.matched, 1)

        // Window B still holds the stale version — its save must match nothing.
        var editedByB = original
        editedByB["name"] = "changed-by-B"
        let resultB = try await sessionB.replaceByID(
            db: DrillServer.database,
            coll: collection,
            id: 0,
            replacement: editedByB,
            expectedVersion: original
        )
        XCTAssertEqual(resultB.matched, 0, "the stale window overwrote a document it had not seen")

        let onServer = try await sessionA.runQuery(
            QuerySpec(db: DrillServer.database, coll: collection, filter: ["_id": 0], limit: 1)
        ).docs.first
        XCTAssertEqual(onServer?["name"] as? String, "changed-by-A")

        await hub.close(id: profile.id)
    }

    // MARK: - Drill 7 — no leaked cursors, including cancelled work

    /// NFR-3: after paging, sampling, a catalogue fan-out and a **cancelled** query, the server's
    /// open-cursor count must be back where it started. A cancelled `getMore` loop is the classic
    /// way to strand one.
    func testCursorsReturnToBaselineIncludingCancelledQueries() async throws {
        let session = MongoSession(
            target: drillTarget(
                name: "cursor-leak",
                uri: DevServers.standalone,
                database: DevServers.Seeded.shop,
                connectTimeoutMS: 8_000,
                socketTimeoutMS: 30_000
            )
        )
        try await session.connect()

        try await Task.sleep(nanoseconds: 1_000_000_000)
        let baseline = try await openCursorTotal(uri: DevServers.standalone)

        for page in 0 ..< 5 {
            _ = try await session.runQuery(
                QuerySpec(
                    db: DevServers.Seeded.shop,
                    coll: DevServers.Seeded.ordersCollection,
                    sort: ["_id": 1],
                    skip: page * 200,
                    limit: 200
                )
            )
        }
        _ = try await session.sampleDocuments(db: DevServers.Seeded.shop, coll: "customers", n: 500)
        _ = try await session.listCollections(db: DevServers.Seeded.shop)

        // A query cancelled mid-drain: the cursor is open server-side when the task dies.
        let cancellable = Task {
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
        cancellable.cancel()
        _ = try? await cancellable.value

        try await Task.sleep(nanoseconds: 2_000_000_000)
        let after = try await openCursorTotal(uri: DevServers.standalone)
        XCTAssertLessThanOrEqual(
            after,
            baseline,
            "open cursors went \(baseline) → \(after) — a cursor was leaked server-side"
        )
        await session.disconnect()
    }

    // MARK: - The registered self-test suite, executed for real

    /// Runs `ResilienceSelfTests.cases` through the real ``SelfTestRunner``, so
    /// `swift test --filter Resilience` proves exactly what `--selftest resilience` proves once
    /// the integrator wires the area into `Support/Registry.swift`.
    func testRegisteredSelfTestSuitePasses() async throws {
        var lines: [String] = []
        let report = await SelfTestRunner.run(
            ResilienceSelfTests.cases,
            area: ResilienceSelfTests.area,
            emit: { lines.append($0) }
        )
        XCTAssertEqual(
            report.failedCount,
            0,
            "resilience self-tests failed:\n" + lines.joined(separator: "\n")
        )
        XCTAssertGreaterThanOrEqual(report.total, 5)
    }

    // MARK: - Drill 8 — replica set failover

    /// CONN-7 against a real election: stepping the primary down on `rs0` must not wedge the
    /// session, and reads must work again once a new primary is elected.
    func testReplicaSetFailoverReconnects() async throws {
        let session = MongoSession(
            target: drillTarget(
                name: "rs-failover",
                uri: DevServers.replicaSet,
                database: "admin",
                connectTimeoutMS: 8_000,
                socketTimeoutMS: 15_000
            )
        )
        try await session.connect()

        let before = try await session.serverInfo()
        XCTAssertEqual(before.topology, .replicaSet)
        XCTAssertEqual(before.members.count, 3, "rs0 did not report 3 members")
        let firstPrimary = try XCTUnwrap(before.primary, "rs0 had no primary before the drill")

        // `replSetStepDown` closes the client's connection by design, so an error here is expected
        // and is itself part of what the session has to survive.
        // `rs.stepDown` is only valid on the primary, so the shell is pointed at the set (not at a
        // fixed port) and mongosh routes to whichever member currently holds it.
        let stepDown = DrillServer.shell(
            "mongosh --quiet '\(DevServers.replicaSet)' --eval "
                + "'try { rs.stepDown(30); print(\"stepped down\") } catch (e) { print(\"stepdown: \" + e) }'"
        )
        XCTAssertTrue(
            stepDown.contains("stepped down") || stepDown.contains("network error")
                || stepDown.contains("connection") || stepDown.contains("PRIMARY"),
            "the step-down did not run; mongosh said: \(stepDown)"
        )

        var observations: [String] = []
        var newPrimary: String?
        for _ in 0 ..< 60 {
            try await Task.sleep(nanoseconds: 1_000_000_000)
            do {
                let info = try await session.serverInfo()
                let primary = info.primary ?? ""
                observations.append(primary.isEmpty ? "(none)" : primary)
                if !primary.isEmpty {
                    newPrimary = primary
                    if primary != firstPrimary { break }
                }
            } catch {
                observations.append("error: \(error)")
            }
        }
        let elected = try XCTUnwrap(
            newPrimary,
            "the session never saw a primary again after the step-down; saw \(observations)"
        )
        XCTAssertNotEqual(
            elected,
            firstPrimary,
            "no new primary was elected within 60 s; saw \(observations)"
        )

        let state = await session.state
        XCTAssertEqual(state, .connected, "the session did not return to .connected after failover")

        // And the session is genuinely usable again, not merely optimistic about its own state.
        let databases = try await session.listDatabases()
        XCTAssertFalse(databases.isEmpty)
        await session.disconnect()
    }
}
