import Foundation
import Logging
import MongoCore
import MongoKitten

/// One live connection to one MongoDB deployment.
///
/// Everything that talks to a server goes through here: the state machine (CONN-7), read-only
/// enforcement (CONN-8), error classification (CONN-5) and the Decimal128 shim (``RawBSON``)
/// all live at this single choke point, so no feature can accidentally bypass them.
///
/// Commands are issued as raw BSON rather than through MongoKitten's builders. That is
/// deliberate: raw commands are the only way to pass `collation`, `maxTimeMS`, `$collStats`,
/// `collMod`, `renameCollection` and friends exactly as the server documents them, and it gives
/// one place to rewrite documents in both directions for decimal128.
public actor MongoSession {

    // MARK: - Identity

    /// The profile this session serves. Immutable for the session's lifetime.
    public nonisolated let target: MongoTarget

    /// Keychain secret injected into the URI at connect time. Never logged.
    private let secret: String?

    private let logger: Logger

    // MARK: - Connection state

    private var cluster: MongoCluster?
    private var currentState: SessionState = .disconnected
    private var observers: [UUID: AsyncStream<SessionState>.Continuation] = [:]
    private var reconnectTask: Task<Void, Never>?
    private var cachedServerInfo: ServerInfo?

    /// Cap for the reconnect backoff (CONN-7). 0.5 s, 1 s, 2 s, 4 s, 8 s, then 15 s.
    private static let maximumBackoffSeconds: Double = 15

    /// Rows scanned before a "capped" count gives up and reports `~` (QRY-4).
    public static let cappedCountLimit = 100_000

    /// The one NIO event loop group every cluster in the process runs on.
    ///
    /// `MongoCluster(lazyConnectingTo:)` otherwise allocates a private group per cluster, and
    /// `MongoCluster.disconnect()` closes the connections **without shutting the group down** —
    /// so each connect, each Test Connection and each of the up-to-5 reconnect attempts (CONN-7)
    /// would strand a thread for the life of the process. Sharing one group makes the cost flat
    /// no matter how many sessions CONN-7 opens.
    static let eventLoopGroup = MongoCluster._newEventLoopGroup()

    /// Builds a cluster on the shared group. The single place clusters are created.
    static func makeCluster(settings: ConnectionSettings, logger: Logger) throws -> MongoCluster {
        try MongoCluster(lazyConnectingTo: settings, logger: logger, eventLoopGroup: eventLoopGroup)
    }

    // MARK: - Init

    public init(target: MongoTarget, secret: String? = nil) {
        self.target = target
        self.secret = secret
        self.logger = Logger(label: "app.kalaki.session")
    }

    /// Contract form: takes any type that can describe itself as a ``MongoTarget`` — which
    /// `ConnectionProfile` (T02) does by implementing ``MongoConnectionDescribing``.
    public init(profile: some MongoConnectionDescribing, secret: String?) {
        self.init(target: profile.mongoTarget, secret: secret)
    }

    // MARK: - State (CONN-7)

    public var state: SessionState { currentState }

    /// Server identity learned during connect, so the status bar does not have to ask again.
    public var serverInfoIfKnown: ServerInfo? { cachedServerInfo }

    /// A live feed of state transitions. The current state is delivered immediately on
    /// subscribe, so a view that attaches late is never blank.
    public func stateStream() -> AsyncStream<SessionState> {
        AsyncStream { continuation in
            let id = UUID()
            observers[id] = continuation
            continuation.yield(currentState)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeObserver(id) }
            }
        }
    }

    private func removeObserver(_ id: UUID) {
        observers[id] = nil
    }

    private func setState(_ newState: SessionState) {
        guard newState != currentState else { return }
        currentState = newState
        for continuation in observers.values { continuation.yield(newState) }
    }

    // MARK: - Connect / disconnect

    /// Establishes the connection and loads ``ServerInfo``.
    ///
    /// Runs Kalaki's own DNS + TCP probe first so a refused port, a black-holed address and an
    /// unresolvable name produce three different errors instead of MongoKitten's single
    /// "no available hosts".
    public func connect() async throws {
        if case .connected = currentState, cluster != nil { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        setState(.connecting)

        do {
            let settings = try MongoURIRewriter.settings(for: target, secret: secret)

            if case .failed(let error) = await MongoReachabilityProbe.probe(
                settings: settings,
                timeoutMS: target.connectTimeoutMS
            ) {
                throw error
            }
            let cluster = try Self.makeCluster(settings: settings, logger: logger)
            self.cluster = cluster

            // Force the handshake, authentication and authorization to happen now, inside our
            // own deadline, so `connect()` returning means the connection is genuinely usable.
            do {
                let info = try await Self.loadServerInfo(pool: cluster, timeoutMS: target.connectTimeoutMS)
                cachedServerInfo = info
            } catch {
                throw await Self.refineConnectFailure(
                    MongoErrorClassifier.classify(error),
                    settings: settings,
                    timeoutMS: target.connectTimeoutMS
                )
            }
            setState(.connected)
        } catch {
            let kalaki = MongoErrorClassifier.classify(error)
            await teardownCluster()
            setState(.error(kalaki))
            throw kalaki
        }
    }

    /// Closes the pool and stops any reconnect attempt. Safe to call repeatedly.
    public func disconnect() async {
        reconnectTask?.cancel()
        reconnectTask = nil
        await teardownCluster()
        cachedServerInfo = nil
        setState(.disconnected)
    }

    private func teardownCluster() async {
        // Let any in-flight `killCursors` land first. Closing a tab and disconnecting in the same
        // breath otherwise pulls the socket out from under the kill and strands the cursor on the
        // server until its session times out.
        let kills = Array(outstandingCursorKills.values)
        outstandingCursorKills.removeAll()
        for kill in kills { await kill.value }

        if let cluster {
            await cluster.disconnect()
        }
        cluster = nil
    }

    /// Called when an operation failed in a way that means the pool is gone (CONN-7 / STATE-6).
    private func noteConnectionLost(_ error: KalakiError) {
        guard target.maximumReconnectAttempts > 0, reconnectTask == nil else { return }
        guard case .connected = currentState else { return }
        setState(.reconnecting(attempt: 1))
        reconnectTask = Task { [weak self] in
            await self?.runReconnectLoop()
        }
    }

    private func runReconnectLoop() async {
        var attempt = 1
        while attempt <= target.maximumReconnectAttempts, !Task.isCancelled {
            setState(.reconnecting(attempt: attempt))
            let backoff = min(Self.maximumBackoffSeconds, 0.5 * pow(2, Double(attempt - 1)))
            try? await Task.sleep(nanoseconds: UInt64(backoff * 1_000_000_000))
            if Task.isCancelled { break }

            await teardownCluster()
            do {
                let settings = try MongoURIRewriter.settings(for: target, secret: secret)
                let cluster = try Self.makeCluster(settings: settings, logger: logger)
                self.cluster = cluster
                cachedServerInfo = try await Self.loadServerInfo(
                    pool: cluster,
                    timeoutMS: target.connectTimeoutMS
                )
                reconnectTask = nil
                setState(.connected)
                return
            } catch {
                attempt += 1
            }
        }
        await teardownCluster()
        reconnectTask = nil
        if !Task.isCancelled {
            setState(.error(.network("Reconnection gave up after \(target.maximumReconnectAttempts) attempts.")))
        }
    }

    // MARK: - Command plumbing

    /// The live pool, connecting on demand (NAV-3 expands a connection lazily).
    private func requirePool() async throws -> MongoConnectionPool {
        if let cluster { return cluster }
        try await connect()
        guard let cluster else { throw KalakiError.network("The connection is not open.") }
        return cluster
    }

    /// Runs one command and returns its reply document, already decimal128-decoded.
    @discardableResult
    private func run(
        _ command: BSONDocument,
        database: String,
        writable: Bool = false,
        timeoutMS: Int? = nil
    ) async throws -> BSONDocument {
        // Deliberately not `Task.checkCancellation()`: NFR-3 requires every failure that leaves
        // this layer to already be a classified ``KalakiError``, never a raw driver or Swift error.
        if Task.isCancelled { throw KalakiError.cancelled }
        let pool = try await requirePool()
        do {
            let connection = try await Self.nextConnection(
                from: pool,
                writable: writable,
                timeoutMS: timeoutMS ?? target.socketTimeoutMS
            )
            return try await Self.execute(
                command,
                database: database,
                on: connection,
                timeoutMS: timeoutMS ?? target.socketTimeoutMS
            )
        } catch {
            let kalaki = MongoErrorClassifier.classify(error)
            if kalaki.indicatesLostConnection { noteConnectionLost(kalaki) }
            throw kalaki
        }
    }

    /// Checks out a connection from the pool **under Kalaki's own deadline**.
    ///
    /// This is not belt-and-braces. `MongoConnectionPool.next(for:)` runs the driver's own
    /// discovery: when the host stops answering without closing the socket — a sleeping laptop,
    /// a paused VM, a `SIGSTOP`ed mongod — it waits for MongoKitten's internal rediscovery
    /// timeout, measured at ~40 s on the dev server, no matter what `socketTimeoutMS` the profile
    /// asks for. Only ``execute(_:database:on:timeoutMS:)`` used to be inside a deadline, so the
    /// checkout that precedes it could blow the budget by twenty times and leave the UI spinning
    /// with a Cancel button that could not take effect.
    static func nextConnection(
        from pool: MongoConnectionPool,
        writable: Bool,
        timeoutMS: Int?
    ) async throws -> MongoConnection {
        try await withDeadline(milliseconds: timeoutMS) {
            try await pool.next(for: writable ? .writable : .basic)
        }
    }

    /// Executes a command on a specific connection, off the actor.
    ///
    /// Outgoing documents get sentinel binaries turned back into real decimal128 elements;
    /// incoming replies get the reverse treatment, so the whole app above this line sees one
    /// consistent representation.
    static func execute(
        _ command: BSONDocument,
        database: String,
        on connection: MongoConnection,
        timeoutMS: Int?
    ) async throws -> BSONDocument {
        let wireCommand = RawBSON.encodingDecimal128(command)
        let namespace = MongoNamespace(to: "$cmd", inDatabase: database)

        let reply = try await withDeadline(milliseconds: timeoutMS) {
            try await connection.execute(
                wireCommand,
                namespace: namespace,
                sessionId: connection.implicitSessionId
            )
        }

        guard let document = reply.documents.first else {
            throw KalakiError.server(code: nil, message: "The server sent an empty reply.")
        }
        let decoded = RawBSON.decodingDecimal128(document)
        try assertOK(decoded)
        return decoded
    }

    /// Throws a classified ``KalakiError`` when a reply is not `ok: 1`, or carries write errors.
    static func assertOK(_ reply: BSONDocument) throws {
        let ok = reply.double(atPath: "ok") ?? 0
        if ok != 1 {
            throw MongoErrorClassifier.fromServerReply(
                code: reply.int64(atPath: "code").map(Int.init),
                codeName: reply.string(atPath: "codeName"),
                message: reply.string(atPath: "errmsg") ?? "The server rejected the command."
            )
        }
        if let writeErrors = reply["writeErrors"] as? Document, !writeErrors.isEmpty,
           let first = writeErrors.values.first as? Document {
            throw MongoErrorClassifier.fromServerReply(
                code: first.int64(atPath: "code").map(Int.init),
                codeName: nil,
                message: first.string(atPath: "errmsg") ?? "The write was rejected."
            )
        }
        if let concernError = reply["writeConcernError"] as? Document {
            throw MongoErrorClassifier.fromServerReply(
                code: concernError.int64(atPath: "code").map(Int.init),
                codeName: nil,
                message: concernError.string(atPath: "errmsg") ?? "The write concern was not met."
            )
        }
    }

    /// CONN-8: the guard every mutating method calls first.
    private func requireWritable() throws {
        if target.isReadOnly { throw KalakiError.readOnlyProfile }
    }

    /// The two aggregation stages that write to a collection.
    ///
    /// Kept here rather than read from `AggregationOperator` so the ``Mongo`` layer stays
    /// independent of the feature layer: the service must be able to refuse a write pipeline even
    /// if it is handed one by something other than the aggregation builder.
    static let writeStageNames: Set<String> = ["$out", "$merge"]

    /// CONN-8, defence in depth: a pipeline is a mutation as soon as any stage is `$out` or
    /// `$merge`, whichever entry point it arrives through. Without this, a read-only profile
    /// could hand a write pipeline to ``aggregate(db:coll:pipeline:page:maxTimeMS:)`` and the only
    /// thing standing between it and the server would be the trailing `$limit` that happens to
    /// make MongoDB reject a non-final `$out`.
    static func containsWriteStage(_ pipeline: [BSONDocument]) -> Bool {
        pipeline.contains { stage in
            stage.keys.contains { writeStageNames.contains($0) }
        }
    }

    /// Throws ``KalakiError/readOnlyProfile`` when a read-only profile is asked to run a pipeline
    /// that writes.
    private func requireWritableIfPipelineWrites(_ pipeline: [BSONDocument]) throws {
        if Self.containsWriteStage(pipeline) { try requireWritable() }
    }

    // MARK: - Cursors

    /// Pulls documents out of a `{cursor: {…}}` reply, issuing `getMore` until `limit` is
    /// reached, then killing the cursor so nothing is orphaned server-side (NFR-3).
    ///
    /// The kill runs on **every** exit path, including cancellation and a mid-drain server error.
    /// Doing it only on the happy path leaks one server-side cursor per cancelled query — measured
    /// against the dev server, `serverStatus().metrics.cursor.open.total` went up by exactly one
    /// for each query the user stopped, and those cursors then sat there until the ten-minute
    /// server-side timeout reaped them.
    private func drain(
        _ reply: BSONDocument,
        database: String,
        limit: Int?,
        timeoutMS: Int?
    ) async throws -> [BSONDocument] {

        guard let cursor = reply["cursor"] as? Document else {
            throw KalakiError.server(code: nil, message: "The server reply did not contain a cursor.")
        }
        var documents = (cursor["firstBatch"] as? Document)?.values.compactMap { $0 as? Document } ?? []
        var cursorID = cursor.int64(atPath: "id") ?? 0
        let namespace = cursor.string(atPath: "ns") ?? ""
        let collection = namespace.split(separator: ".", maxSplits: 1).last.map(String.init) ?? ""
        // Captured now, not read again at kill time: a tab that is closed and its connection
        // disconnected in the same breath would otherwise find `cluster` already nil and skip the
        // kill, stranding the cursor until the server's own session timeout.
        let pool = cluster

        do {
            while cursorID != 0, limit == nil || documents.count < (limit ?? 0) {
                if Task.isCancelled { throw KalakiError.cancelled }
                var getMore: BSONDocument = ["getMore": Int(cursorID), "collection": collection]
                if let limit { getMore["batchSize"] = limit - documents.count }
                let next = try await run(getMore, database: database, timeoutMS: timeoutMS)
                guard let nextCursor = next["cursor"] as? Document else { break }
                let batch = (nextCursor["nextBatch"] as? Document)?.values.compactMap { $0 as? Document } ?? []
                documents.append(contentsOf: batch)
                cursorID = nextCursor.int64(atPath: "id") ?? 0
                if batch.isEmpty { break }
            }
        } catch {
            await killCursor(cursorID, collection: collection, database: database, pool: pool)
            throw error
        }

        await killCursor(cursorID, collection: collection, database: database, pool: pool)

        if let limit, documents.count > limit {
            documents = Array(documents.prefix(limit))
        }
        return documents
    }

    /// Closes one server-side cursor, best effort.
    ///
    /// Deliberately does **not** go through ``run(_:database:writable:timeoutMS:)``: that path
    /// throws ``KalakiError/cancelled`` the moment the surrounding task is cancelled, which is
    /// precisely the case where the cursor most needs killing. The command is issued from a
    /// detached task, which inherits no cancellation, so a user pressing Stop still releases the
    /// server's resources. A failure here is not reportable — the query the user cared about has
    /// already ended — and the server reaps unkilled cursors on its own timeout anyway.
    private func killCursor(
        _ cursorID: Int64,
        collection: String,
        database: String,
        pool: MongoConnectionPool?
    ) async {
        guard cursorID != 0, !collection.isEmpty, let pool else { return }
        let command: BSONDocument = [
            "killCursors": collection,
            "cursors": Document.array([Int(cursorID)]),
        ]
        let id = UUID()
        let task = Task.detached {
            guard let connection = try? await Self.nextConnection(from: pool, writable: false, timeoutMS: 2_000)
            else { return }
            _ = try? await Self.execute(command, database: database, on: connection, timeoutMS: 2_000)
        }
        outstandingCursorKills[id] = task
        await task.value
        outstandingCursorKills[id] = nil
    }

    /// Kill-cursor commands still on the wire, so ``teardownCluster()`` can let them land before
    /// it closes the sockets underneath them.
    private var outstandingCursorKills: [UUID: Task<Void, Never>] = [:]

    // MARK: - Catalogue reads (NAV-1, NAV-5, DBOV)

    /// Every database the user can see, with its on-disk size.
    public func listDatabases() async throws -> [DatabaseInfo] {
        let reply = try await run(["listDatabases": 1], database: "admin")
        guard let list = reply["databases"] as? Document else { return [] }
        return list.values.compactMap { entry in
            guard let document = entry as? Document, let name = document.string(atPath: "name") else { return nil }
            return DatabaseInfo(
                name: name,
                sizeOnDisk: document.int64(atPath: "sizeOnDisk") ?? 0,
                isEmpty: document.bool(atPath: "empty") ?? false
            )
        }
    }

    /// How many `$collStats` aggregations may be in flight at once while a database expands.
    ///
    /// Each one is a short round trip whose cost is almost entirely latency, so the width is set
    /// by how much of that latency we want to hide rather than by local CPU. Measured on the
    /// 200-collection `kalaki_perf_200` fixture (`PerformanceTests`): width 8 took ~1 020 ms,
    /// width 24 ~360 ms. Kept well under the driver's connection-pool ceiling so a sidebar
    /// expand can never starve the query the user is actually waiting on.
    static let statsFanOutWidth = 24

    /// Collections and views in `db`, each with `$collStats` merged in.
    ///
    /// Stats are fetched concurrently (bounded by ``statsFanOutWidth``), because a
    /// 200-collection database otherwise costs 200 serial round trips and blows the NFR-1
    /// expand budget.
    public func listCollections(db: String) async throws -> [CollectionInfo] {
        let reply = try await run(["listCollections": 1, "cursor": [:] as Document], database: db)
        let entries = try await drain(reply, database: db, limit: nil, timeoutMS: nil)

        var infos: [CollectionInfo] = entries.compactMap { entry in
            guard let name = entry.string(atPath: "name") else { return nil }
            let type = entry.string(atPath: "type") ?? "collection"
            let options = (entry["options"] as? Document) ?? [:]
            let kind: CollectionInfo.Kind
            if type == "view" { kind = .view }
            else if options["timeseries"] != nil || type == "timeseries" { kind = .timeseries }
            else { kind = .collection }
            return CollectionInfo(name: name, database: db, kind: kind, options: options)
        }
        infos.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        let pool = try await requirePool()
        let timeoutMS = target.socketTimeoutMS
        let statsTargets = infos.enumerated().filter { !$0.element.isView }.map { ($0.offset, $0.element.name) }

        let results: [(Int, CollectionStats?, String?)] = await withTaskGroup(
            of: (Int, CollectionStats?, String?).self
        ) { group in
            var running = 0
            var pending = statsTargets.makeIterator()
            var collected: [(Int, CollectionStats?, String?)] = []

            func addNext() {
                guard let (offset, name) = pending.next() else { return }
                running += 1
                group.addTask {
                    let outcome = await Self.collectionStats(
                        pool: pool,
                        database: db,
                        collection: name,
                        timeoutMS: timeoutMS
                    )
                    return (offset, outcome.stats, outcome.failure)
                }
            }

            for _ in 0 ..< Self.statsFanOutWidth { addNext() }
            while let result = await group.next() {
                collected.append(result)
                running -= 1
                addNext()
            }
            return collected
        }

        for (offset, stats, failure) in results {
            infos[offset].stats = stats
            infos[offset].statsError = failure
        }
        return infos
    }

    /// `$collStats` for one collection, off the actor so the fan-out is genuinely concurrent.
    static func collectionStats(
        pool: MongoConnectionPool,
        database: String,
        collection: String,
        timeoutMS: Int
    ) async -> (stats: CollectionStats?, failure: String?) {
        do {
            let connection = try await nextConnection(from: pool, writable: false, timeoutMS: timeoutMS)
            let command: BSONDocument = [
                "aggregate": collection,
                "pipeline": Document.array([
                    ["$collStats": ["storageStats": [:] as Document, "count": [:] as Document] as Document] as Document
                ]),
                "cursor": [:] as Document,
            ]
            let reply = try await execute(command, database: database, on: connection, timeoutMS: timeoutMS)
            guard let cursor = reply["cursor"] as? Document,
                  let batch = cursor["firstBatch"] as? Document,
                  let first = batch.values.first as? Document else {
                return (nil, "The server returned no statistics for this collection.")
            }
            return (
                CollectionStats(
                    documentCount: first.int64(atPath: "storageStats.count") ?? first.int64(atPath: "count") ?? 0,
                    averageObjectSize: first.int64(atPath: "storageStats.avgObjSize") ?? 0,
                    dataSize: first.int64(atPath: "storageStats.size") ?? 0,
                    storageSize: first.int64(atPath: "storageStats.storageSize") ?? 0,
                    indexCount: Int(first.int64(atPath: "storageStats.nindexes") ?? 0),
                    totalIndexSize: first.int64(atPath: "storageStats.totalIndexSize") ?? 0
                ),
                nil
            )
        } catch {
            return (nil, MongoErrorClassifier.classify(error).localizedDescription)
        }
    }

    // MARK: - Query (QRY-4)

    /// Runs a find and returns one page, timed with a monotonic clock.
    public func runQuery(_ query: QuerySpec) async throws -> QueryPage {
        let command = Self.findCommand(for: query)
        let clock = ContinuousClock()
        let start = clock.now
        let reply = try await run(command, database: query.db, timeoutMS: query.maxTimeMS.map { $0 + 1_000 })
        let elapsed = clock.now - start
        let documents = try await drain(reply, database: query.db, limit: query.limit, timeoutMS: query.maxTimeMS)
        return QueryPage(
            docs: documents,
            executionMS: Double(elapsed.components.seconds) * 1000
                + Double(elapsed.components.attoseconds) / 1e15,
            page: query.page
        )
    }

    /// The raw `find` command body, also used by `explain` and by the mongosh serializer tests.
    static func findCommand(for query: QuerySpec) -> BSONDocument {
        var command: BSONDocument = ["find": query.coll]
        command["filter"] = query.filter ?? [:] as Document
        if let projection = query.projection, !projection.isEmpty { command["projection"] = projection }
        if let sort = query.sort, !sort.isEmpty { command["sort"] = sort }
        if query.skip > 0 { command["skip"] = query.skip }
        command["limit"] = query.limit
        // No `singleBatch`: `limit` + a matching `batchSize` already return the whole page in the
        // first reply, and the server rejects `singleBatch` outright on a view whenever
        // `limit > 1` ("Option singleBatch not supported in aggregation"), which would break
        // DOC-1 on every view. `drain` closes any cursor the server still hands back.
        command["batchSize"] = query.limit
        if let collation = query.collation, !collation.isEmpty { command["collation"] = collation }
        if let maxTimeMS = query.maxTimeMS { command["maxTimeMS"] = maxTimeMS }
        return command
    }

    /// Counts matching documents, degrading from exact to estimated within `timeoutMS` (QRY-4).
    public func countDocuments(
        db: String,
        coll: String,
        filter: BSONDocument?,
        timeoutMS: Int = 5_000
    ) async throws -> CountResult {
        let clock = ContinuousClock()
        let start = clock.now
        func elapsed() -> Double {
            let duration = clock.now - start
            return Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        }

        let effectiveFilter = filter ?? [:]
        do {
            let command: BSONDocument = [
                "aggregate": coll,
                "pipeline": Document.array([
                    ["$match": effectiveFilter] as Document,
                    ["$count": "n"] as Document,
                ]),
                "cursor": [:] as Document,
                "maxTimeMS": timeoutMS,
            ]
            let reply = try await run(command, database: db, timeoutMS: timeoutMS + 1_000)
            let batch = (reply["cursor"] as? Document)?["firstBatch"] as? Document
            let value = (batch?.values.first as? Document)?.int64(atPath: "n") ?? 0
            return CountResult(value: value, isEstimate: false, strategy: .exact, elapsedMS: elapsed())
        } catch let error as KalakiError where error == .timeout {
            // Fall through to an estimate — QRY-4 explicitly allows the `~` form.
        }

        if effectiveFilter.isEmpty {
            let reply = try await run(["count": coll], database: db, timeoutMS: timeoutMS)
            return CountResult(
                value: reply.int64(atPath: "n") ?? 0,
                isEstimate: true,
                strategy: .metadata,
                elapsedMS: elapsed()
            )
        }

        let capped: BSONDocument = [
            "aggregate": coll,
            "pipeline": Document.array([
                ["$match": effectiveFilter] as Document,
                ["$limit": Self.cappedCountLimit] as Document,
                ["$count": "n"] as Document,
            ]),
            "cursor": [:] as Document,
            "maxTimeMS": timeoutMS,
        ]
        let reply = try await run(capped, database: db, timeoutMS: timeoutMS + 1_000)
        let batch = (reply["cursor"] as? Document)?["firstBatch"] as? Document
        let value = (batch?.values.first as? Document)?.int64(atPath: "n") ?? 0
        return CountResult(
            value: value,
            isEstimate: value >= Int64(Self.cappedCountLimit),
            strategy: .capped,
            elapsedMS: elapsed()
        )
    }

    /// Runs an aggregation, wrapping the caller's pipeline in the requested page window (AGG-4).
    public func aggregate(
        db: String,
        coll: String,
        pipeline: [BSONDocument],
        page: PageSpec = PageSpec(),
        maxTimeMS: Int? = nil
    ) async throws -> QueryPage {
        try requireWritableIfPipelineWrites(pipeline)

        var stages = pipeline
        if page.skip > 0 { stages.append(["$skip": page.skip]) }
        stages.append(["$limit": page.limit])

        var command: BSONDocument = [
            "aggregate": coll,
            "pipeline": Document.array(stages),
            "cursor": ["batchSize": page.limit] as Document,
        ]
        if let maxTimeMS { command["maxTimeMS"] = maxTimeMS }

        let clock = ContinuousClock()
        let start = clock.now
        let reply = try await run(command, database: db, timeoutMS: maxTimeMS.map { $0 + 1_000 })
        let documents = try await drain(reply, database: db, limit: page.limit, timeoutMS: maxTimeMS)
        let duration = clock.now - start
        return QueryPage(
            docs: documents,
            executionMS: Double(duration.components.seconds) * 1000
                + Double(duration.components.attoseconds) / 1e15,
            page: page
        )
    }

    /// `$sample` of `n` documents — the basis of schema analysis (SCHEMA-1) and autocomplete.
    public func sampleDocuments(db: String, coll: String, n: Int) async throws -> [BSONDocument] {
        let command: BSONDocument = [
            "aggregate": coll,
            "pipeline": Document.array([["$sample": ["size": n] as Document] as Document]),
            "cursor": ["batchSize": min(n, 1_000)] as Document,
        ]
        let reply = try await run(command, database: db)
        return try await drain(reply, database: db, limit: n, timeoutMS: nil)
    }

    /// Runs a pipeline whose final stage writes (`$out` / `$merge`), and reports how long it took
    /// and how many documents the destination holds afterwards (AGG-5).
    ///
    /// Separate from ``aggregate(db:coll:pipeline:page:maxTimeMS:)`` because that one appends the
    /// caller's page window as a trailing `$skip`/`$limit`, and MongoDB rejects any stage after
    /// `$out`/`$merge`. Nothing is appended here, and no cursor is drained: a write pipeline
    /// returns an empty first batch.
    public func runWritePipeline(
        db: String,
        coll: String,
        pipeline: [BSONDocument],
        destination: (database: String, collection: String)
    ) async throws -> (elapsedMS: Double, destinationCount: Int64?) {
        try requireWritable()

        let command: BSONDocument = [
            "aggregate": coll,
            "pipeline": Document.array(pipeline),
            "cursor": [:] as Document,
        ]
        let clock = ContinuousClock()
        let start = clock.now
        _ = try await run(command, database: db, writable: true, timeoutMS: writePipelineTimeoutMS)
        let duration = clock.now - start

        let count = try? await run(
            ["count": destination.collection],
            database: destination.database,
            timeoutMS: writePipelineTimeoutMS
        ).int64(atPath: "n")

        return (
            Double(duration.components.seconds) * 1_000
                + Double(duration.components.attoseconds) / 1e15,
            count ?? nil
        )
    }

    /// `create <name> { viewOn, pipeline }` — AGG-5 "Create View…".
    ///
    /// Not expressible through ``CreateCollectionOptions``, which has no `viewOn`/`pipeline`.
    public func createView(
        db: String,
        name: String,
        viewOn: String,
        pipeline: [BSONDocument]
    ) async throws {
        try requireWritable()
        _ = try await run(
            [
                "create": name,
                "viewOn": viewOn,
                "pipeline": Document.array(pipeline),
            ],
            database: db,
            writable: true
        )
    }

    /// A `$out` over a large collection is a server-side copy and can outlast a socket timeout
    /// tuned for interactive reads.
    private var writePipelineTimeoutMS: Int { max(target.socketTimeoutMS, 600_000) }

    /// `explain("executionStats")` for a find (EXPLAIN-1).
    public func explain(_ query: QuerySpec) async throws -> BSONDocument {
        var find = Self.findCommand(for: query)
        find["batchSize"] = nil
        return try await run(
            ["explain": find, "verbosity": "executionStats"],
            database: query.db
        )
    }

    /// `explain("executionStats")` for an aggregation (EXPLAIN-1 from the AGG tab).
    public func explainAggregate(
        db: String,
        coll: String,
        pipeline: [BSONDocument]
    ) async throws -> BSONDocument {
        try requireWritableIfPipelineWrites(pipeline)

        let aggregate: BSONDocument = [
            "aggregate": coll,
            "pipeline": Document.array(pipeline),
            "cursor": [:] as Document,
        ]
        return try await run(["explain": aggregate, "verbosity": "executionStats"], database: db)
    }

    // MARK: - Writes (CRUD-*, all gated by CONN-8)

    /// Number of documents put into a single `insert` command.
    ///
    /// `Document.array` re-encodes the whole array on every append, so the cost of building one
    /// `insert` payload grows with the square of its length. Measured against the dev server:
    /// 20 000 documents cost 187 s in one 10 000-document batch, 13 s in 1 000-document batches
    /// and 3.4 s in 250-document ones. Chunking here means no caller can accidentally hit the
    /// quadratic path.
    static let insertChunkSize = 250

    /// Inserts documents, returning the server's own counts.
    ///
    /// Large arrays are split into `insertChunkSize` commands. Ordered semantics are preserved:
    /// the chunks go out in order and the first server error stops the run, leaving the documents
    /// before it inserted — exactly what `ordered: true` does inside a single command.
    @discardableResult
    public func insert(db: String, coll: String, documents: [BSONDocument]) async throws -> WriteResult {
        try requireWritable()
        guard !documents.isEmpty else { return WriteResult() }
        var inserted = 0
        var index = documents.startIndex
        while index < documents.endIndex {
            try Task.checkCancellation()
            let end = documents.index(index, offsetBy: Self.insertChunkSize, limitedBy: documents.endIndex)
                ?? documents.endIndex
            let reply = try await run(
                ["insert": coll, "documents": Document.array(Array(documents[index ..< end])), "ordered": true],
                database: db,
                writable: true
            )
            inserted += Int(reply.int64(atPath: "n") ?? 0)
            index = end
        }
        return WriteResult(inserted: inserted)
    }

    /// Replaces a document by `_id` (CRUD-2).
    ///
    /// `expectedVersion`, when given, is merged into the query so the update only lands if the
    /// document still looks the way the editor loaded it — a zero-match result then means
    /// "someone else changed it", which is exactly the conflict warning CRUD-2 asks for.
    @discardableResult
    public func replaceByID(
        db: String,
        coll: String,
        id: Primitive,
        replacement: BSONDocument,
        expectedVersion: BSONDocument? = nil
    ) async throws -> WriteResult {
        try requireWritable()
        var query: BSONDocument = ["_id": id]
        if let expectedVersion {
            for pair in expectedVersion.pairs where pair.key != "_id" {
                query[pair.key] = pair.value
            }
        }
        let reply = try await run(
            [
                "update": coll,
                "updates": Document.array([
                    ["q": query, "u": replacement, "multi": false, "upsert": false] as Document
                ]),
            ],
            database: db,
            writable: true
        )
        return WriteResult(
            matched: Int(reply.int64(atPath: "n") ?? 0),
            modified: Int(reply.int64(atPath: "nModified") ?? 0)
        )
    }

    /// `$set` of individual fields on one document — the inline cell editor (CRUD-3).
    @discardableResult
    public func setFields(
        db: String,
        coll: String,
        id: Primitive,
        fields: BSONDocument
    ) async throws -> WriteResult {
        try requireWritable()
        let reply = try await run(
            [
                "update": coll,
                "updates": Document.array([
                    ["q": ["_id": id] as Document, "u": ["$set": fields] as Document, "multi": false] as Document
                ]),
            ],
            database: db,
            writable: true
        )
        return WriteResult(
            matched: Int(reply.int64(atPath: "n") ?? 0),
            modified: Int(reply.int64(atPath: "nModified") ?? 0)
        )
    }

    /// Deletes documents by `_id` — single or multi-selection (CRUD-4).
    @discardableResult
    public func deleteByIDs(db: String, coll: String, ids: [Primitive]) async throws -> WriteResult {
        try requireWritable()
        guard !ids.isEmpty else { return WriteResult() }
        let reply = try await run(
            [
                "delete": coll,
                "deletes": Document.array([
                    ["q": ["_id": ["$in": Document.array(ids)] as Document] as Document, "limit": 0] as Document
                ]),
            ],
            database: db,
            writable: true
        )
        return WriteResult(deleted: Int(reply.int64(atPath: "n") ?? 0))
    }

    /// Bulk update against the current filter (CRUD-5).
    @discardableResult
    public func updateMany(
        db: String,
        coll: String,
        filter: BSONDocument,
        update: BSONDocument
    ) async throws -> WriteResult {
        try requireWritable()
        let reply = try await run(
            [
                "update": coll,
                "updates": Document.array([["q": filter, "u": update, "multi": true] as Document]),
            ],
            database: db,
            writable: true
        )
        return WriteResult(
            matched: Int(reply.int64(atPath: "n") ?? 0),
            modified: Int(reply.int64(atPath: "nModified") ?? 0)
        )
    }

    /// Bulk delete against the current filter (CRUD-5).
    @discardableResult
    public func deleteMany(db: String, coll: String, filter: BSONDocument) async throws -> WriteResult {
        try requireWritable()
        let reply = try await run(
            ["delete": coll, "deletes": Document.array([["q": filter, "limit": 0] as Document])],
            database: db,
            writable: true
        )
        return WriteResult(deleted: Int(reply.int64(atPath: "n") ?? 0))
    }

    // MARK: - Namespace management (DBOV-4/5)

    public func createCollection(
        db: String,
        name: String,
        options: CreateCollectionOptions = CreateCollectionOptions()
    ) async throws {
        try requireWritable()
        var command: BSONDocument = ["create": name]
        for pair in options.commandFields().pairs { command[pair.key] = pair.value }
        try await run(command, database: db, writable: true)
    }

    public func dropCollection(db: String, coll: String) async throws {
        try requireWritable()
        try await run(["drop": coll], database: db, writable: true)
    }

    public func renameCollection(
        db: String,
        coll: String,
        toDatabase: String? = nil,
        toName: String,
        dropTarget: Bool = false
    ) async throws {
        try requireWritable()
        try await run(
            [
                "renameCollection": "\(db).\(coll)",
                "to": "\(toDatabase ?? db).\(toName)",
                "dropTarget": dropTarget,
            ],
            database: "admin",
            writable: true
        )
    }

    /// How often the clone progress poll may ask the server for the destination count.
    ///
    /// PRD §4 sets the floor for every polling loop that reaches a server at 2 s; a `count` on a
    /// collection that `$out` is actively writing is not a free read, so the floor applies here
    /// exactly as it does to the monitoring poller.
    static let progressPollIntervalSeconds: Double = 2

    /// Server-side copy via `$out`, reporting progress by polling the destination count
    /// (DBOV-5 "clone with progress").
    public func cloneCollection(
        db: String,
        coll: String,
        toName: String,
        onProgress: (@Sendable (Int64) -> Void)? = nil
    ) async throws {
        try requireWritable()
        let pool = try await requirePool()
        let timeoutMS = target.socketTimeoutMS

        let progressTask: Task<Void, Never>? = onProgress.map { report in
            Task {
                while !Task.isCancelled {
                    try? await Task.sleep(
                        nanoseconds: UInt64(Self.progressPollIntervalSeconds * 1_000_000_000)
                    )
                    if Task.isCancelled { return }
                    guard let connection = try? await Self.nextConnection(
                            from: pool, writable: false, timeoutMS: timeoutMS
                          ),
                          let reply = try? await Self.execute(
                            ["count": toName],
                            database: db,
                            on: connection,
                            timeoutMS: timeoutMS
                          ) else { continue }
                    report(reply.int64(atPath: "n") ?? 0)
                }
            }
        }
        defer { progressTask?.cancel() }

        let command: BSONDocument = [
            "aggregate": coll,
            "pipeline": Document.array([["$out": toName] as Document]),
            "cursor": [:] as Document,
        ]
        try await run(command, database: db, writable: true, timeoutMS: max(target.socketTimeoutMS, 600_000))

        if let onProgress {
            let reply = try await run(["count": toName], database: db)
            onProgress(reply.int64(atPath: "n") ?? 0)
        }
    }

    /// MongoDB has no "create database"; creating the first collection creates it (CTX-1).
    public func createDatabase(name: String, firstCollection: String) async throws {
        try requireWritable()
        try await run(["create": firstCollection], database: name, writable: true)
    }

    public func dropDatabase(name: String) async throws {
        try requireWritable()
        try await run(["dropDatabase": 1], database: name, writable: true)
    }

    // MARK: - Indexes (IDX-1/2/3)

    /// Indexes of a collection with `$indexStats` usage and `$collStats` sizes merged in.
    public func listIndexes(db: String, coll: String) async throws -> [IndexInfo] {
        let reply = try await run(["listIndexes": coll, "cursor": [:] as Document], database: db)
        let entries = try await drain(reply, database: db, limit: nil, timeoutMS: nil)

        var usage: [String: (count: Int64, since: Date?)] = [:]
        if let statsReply = try? await run(
            [
                "aggregate": coll,
                "pipeline": Document.array([["$indexStats": [:] as Document] as Document]),
                "cursor": [:] as Document,
            ],
            database: db
        ), let batch = (statsReply["cursor"] as? Document)?["firstBatch"] as? Document {
            for value in batch.values {
                guard let document = value as? Document, let name = document.string(atPath: "name") else { continue }
                usage[name] = (
                    document.int64(atPath: "accesses.ops") ?? 0,
                    document.value(atPath: "accesses.since") as? Date
                )
            }
        }

        var sizes: [String: Int64] = [:]
        if let statsReply = try? await run(
            [
                "aggregate": coll,
                "pipeline": Document.array([
                    ["$collStats": ["storageStats": [:] as Document] as Document] as Document
                ]),
                "cursor": [:] as Document,
            ],
            database: db
        ), let batch = (statsReply["cursor"] as? Document)?["firstBatch"] as? Document,
           let first = batch.values.first as? Document,
           let indexSizes = first.value(atPath: "storageStats.indexSizes") as? Document {
            for pair in indexSizes.pairs {
                switch pair.value {
                case let value as Int: sizes[pair.key] = Int64(value)
                case let value as Int32: sizes[pair.key] = Int64(value)
                case let value as Double: sizes[pair.key] = Int64(value)
                default: break
                }
            }
        }

        return entries.compactMap { entry in
            guard let name = entry.string(atPath: "name"),
                  let key = entry["key"] as? Document else { return nil }
            return IndexInfo(
                name: name,
                key: key,
                isUnique: entry.bool(atPath: "unique") ?? false,
                isSparse: entry.bool(atPath: "sparse") ?? false,
                isHidden: entry.bool(atPath: "hidden") ?? false,
                expireAfterSeconds: entry.int64(atPath: "expireAfterSeconds").map(Int.init),
                partialFilterExpression: entry["partialFilterExpression"] as? Document,
                collation: entry["collation"] as? Document,
                usageCount: usage[name]?.count,
                usageSince: usage[name]?.since,
                sizeBytes: sizes[name]
            )
        }
    }

    public func createIndex(
        db: String,
        coll: String,
        keys: BSONDocument,
        options: CreateIndexOptions = CreateIndexOptions()
    ) async throws {
        try requireWritable()
        var index: BSONDocument = ["key": keys, "name": options.name ?? Self.defaultIndexName(for: keys)]
        if options.unique { index["unique"] = true }
        if options.sparse { index["sparse"] = true }
        if options.hidden { index["hidden"] = true }
        if let seconds = options.expireAfterSeconds { index["expireAfterSeconds"] = seconds }
        if let partial = options.partialFilterExpression { index["partialFilterExpression"] = partial }
        if let collation = options.collation { index["collation"] = collation }

        try await run(
            ["createIndexes": coll, "indexes": Document.array([index])],
            database: db,
            writable: true
        )
    }

    /// MongoDB's own default name: `field_1_other_-1`.
    static func defaultIndexName(for keys: BSONDocument) -> String {
        keys.pairs.map { pair in
            let value: String
            switch pair.value {
            case let number as Int: value = String(number)
            case let number as Int32: value = String(number)
            case let number as Double: value = String(Int(number))
            case let text as String: value = text
            default: value = "1"
            }
            return "\(pair.key)_\(value)"
        }.joined(separator: "_")
    }

    public func dropIndex(db: String, coll: String, name: String) async throws {
        try requireWritable()
        try await run(["dropIndexes": coll, "index": name], database: db, writable: true)
    }

    public func setIndexHidden(db: String, coll: String, name: String, hidden: Bool) async throws {
        try requireWritable()
        try await run(
            ["collMod": coll, "index": ["name": name, "hidden": hidden] as Document],
            database: db,
            writable: true
        )
    }

    /// Applies a JSON-schema validator and its level/action (VALID-1).
    public func collMod(db: String, coll: String, validation: ValidationSpec) async throws {
        try requireWritable()
        var command: BSONDocument = ["collMod": coll]
        command["validator"] = validation.validator ?? [:] as Document
        command["validationLevel"] = validation.level
        command["validationAction"] = validation.action
        try await run(command, database: db, writable: true)
    }

    /// Reads the validator currently attached to a collection (VALID-1 loads the editor).
    public func validation(db: String, coll: String) async throws -> ValidationSpec {
        let reply = try await run(
            ["listCollections": 1, "filter": ["name": coll] as Document, "cursor": [:] as Document],
            database: db
        )
        let entries = try await drain(reply, database: db, limit: 1, timeoutMS: nil)
        let options = (entries.first?["options"] as? Document) ?? [:]
        return ValidationSpec(
            level: options.string(atPath: "validationLevel") ?? "strict",
            action: options.string(atPath: "validationAction") ?? "error",
            validator: options["validator"] as? Document
        )
    }

    // MARK: - Server info & monitoring (MON-1/2/3)

    /// `buildInfo` + `hello` + `serverStatus`, refreshed on demand.
    public func serverInfo() async throws -> ServerInfo {
        let pool = try await requirePool()
        let info = try await Self.loadServerInfo(pool: pool, timeoutMS: target.socketTimeoutMS)
        cachedServerInfo = info
        return info
    }

    /// Proves the connection is authorised for something, not merely open (CONN-5).
    ///
    /// `hello` and `buildInfo` are allowed to anonymous clients even on a server that enforces
    /// authentication, so a probe built only from those reports a cheerful success and the user
    /// discovers the problem on their first read. `listDatabases` with `authorizedDatabases: true`
    /// is the cheapest command an anonymous client is refused (code 13, "requires authentication")
    /// and every authenticated user is allowed — including one scoped to a single database, which
    /// gets an empty list rather than an error.
    static func assertAuthorized(connection: MongoConnection, timeoutMS: Int) async throws {
        _ = try await execute(
            ["listDatabases": 1, "nameOnly": true, "authorizedDatabases": true],
            database: "admin",
            on: connection,
            timeoutMS: timeoutMS
        )
    }

    /// Turns MongoKitten's blanket "no available hosts" into the real reason where possible.
    ///
    /// `MongoCluster` collapses a failed SCRAM exchange into `cannotConnect / noAvailableHosts`,
    /// which classifies as a network error and would tell the user to check their firewall when
    /// their password is simply wrong. Kalaki's own TCP probe has already proved the host answers,
    /// so a single `MongoConnection.connect` — which performs the same handshake and surfaces the
    /// authentication error properly — is run to find out which it really is.
    ///
    /// Known cost: the public `MongoConnection.connect(settings:)` has no `eventLoopGroup`
    /// parameter (only the internal overload does), so unlike ``makeCluster`` this cannot run on
    /// ``eventLoopGroup`` — it allocates a single-thread group that `close()` does not shut down.
    /// It runs only after a connect has already failed *and* Kalaki's TCP probe proved the host
    /// answers, so the cost is one thread per genuinely-failed handshake, not per connect.
    /// Fixing it properly needs MongoKitten to expose the group on the public overload.
    static func refineConnectFailure(
        _ original: KalakiError,
        settings: ConnectionSettings,
        timeoutMS: Int
    ) async -> KalakiError {
        guard case .network = original else { return original }
        do {
            let connection = try await withDeadline(milliseconds: timeoutMS) {
                try await MongoConnection.connect(settings: settings)
            }
            await connection.close()
            return original
        } catch {
            let refined = MongoErrorClassifier.classify(error)
            if case .network = refined { return original }
            return refined
        }
    }

    /// Off-actor loader shared by `connect`, the reconnect loop and `serverInfo()`.
    static func loadServerInfo(pool: MongoConnectionPool, timeoutMS: Int) async throws -> ServerInfo {
        let connection = try await nextConnection(from: pool, writable: false, timeoutMS: timeoutMS)
        try await assertAuthorized(connection: connection, timeoutMS: timeoutMS)
        let hello = try await execute(["hello": 1], database: "admin", on: connection, timeoutMS: timeoutMS)
        let build = try await execute(["buildInfo": 1], database: "admin", on: connection, timeoutMS: timeoutMS)
        let status = try? await execute(["serverStatus": 1], database: "admin", on: connection, timeoutMS: timeoutMS)

        let setName = hello.string(atPath: "setName")
        let hosts = ((hello["hosts"] as? Document)?.values.compactMap { $0 as? String }) ?? []
        let passives = ((hello["passives"] as? Document)?.values.compactMap { $0 as? String }) ?? []
        let arbiters = ((hello["arbiters"] as? Document)?.values.compactMap { $0 as? String }) ?? []
        let primary = hello.string(atPath: "primary")

        var members: [ServerInfo.Member] = hosts.map { host in
            ServerInfo.Member(host: host, state: host == primary ? "PRIMARY" : "SECONDARY")
        }
        members += passives.map { ServerInfo.Member(host: $0, state: "PASSIVE") }
        members += arbiters.map { ServerInfo.Member(host: $0, state: "ARBITER") }

        let topology: ServerInfo.Topology
        if hello.string(atPath: "msg") == "isdbgrid" { topology = .sharded }
        else if setName != nil { topology = .replicaSet }
        else { topology = .standalone }

        return ServerInfo(
            version: build.string(atPath: "version") ?? "unknown",
            gitVersion: build.string(atPath: "gitVersion"),
            topology: topology,
            setName: setName,
            primary: primary,
            hosts: hosts.isEmpty ? [hello.string(atPath: "me") ?? ""].filter { !$0.isEmpty } : hosts,
            members: members,
            uptimeSeconds: status?.double(atPath: "uptime"),
            localTime: hello.value(atPath: "localTime") as? Date,
            maxWireVersion: status == nil ? nil : hello.int64(atPath: "maxWireVersion").map(Int.init),
            isWritablePrimary: hello.bool(atPath: "isWritablePrimary") ?? hello.bool(atPath: "ismaster") ?? true
        )
    }

    /// One `serverStatus` sample for MON-2.
    public func serverStatus() async throws -> ServerStatusSnapshot {
        let reply = try await run(["serverStatus": 1], database: "admin")
        return ServerStatusSnapshot(
            sampledAt: Date(),
            uptimeSeconds: reply.double(atPath: "uptime") ?? 0,
            opcountersInsert: reply.int64(atPath: "opcounters.insert") ?? 0,
            opcountersQuery: reply.int64(atPath: "opcounters.query") ?? 0,
            opcountersUpdate: reply.int64(atPath: "opcounters.update") ?? 0,
            opcountersDelete: reply.int64(atPath: "opcounters.delete") ?? 0,
            opcountersGetMore: reply.int64(atPath: "opcounters.getmore") ?? 0,
            opcountersCommand: reply.int64(atPath: "opcounters.command") ?? 0,
            connectionsCurrent: Int(reply.int64(atPath: "connections.current") ?? 0),
            connectionsAvailable: Int(reply.int64(atPath: "connections.available") ?? 0),
            memoryResidentMB: Int(reply.int64(atPath: "mem.resident") ?? 0),
            memoryVirtualMB: Int(reply.int64(atPath: "mem.virtual") ?? 0),
            networkBytesIn: reply.int64(atPath: "network.bytesIn") ?? 0,
            networkBytesOut: reply.int64(atPath: "network.bytesOut") ?? 0
        )
    }

    /// Operations currently running on the server (MON-3).
    public func currentOps() async throws -> [CurrentOperation] {
        let command: BSONDocument = [
            "aggregate": 1,
            "pipeline": Document.array([
                ["$currentOp": ["allUsers": true, "idleConnections": false] as Document] as Document
            ]),
            "cursor": [:] as Document,
        ]
        let reply = try await run(command, database: "admin")
        let entries = try await drain(reply, database: "admin", limit: nil, timeoutMS: nil)
        return entries.compactMap { entry in
            guard let opid = entry.int64(atPath: "opid") else { return nil }
            return CurrentOperation(
                opid: Int(opid),
                type: entry.string(atPath: "type") ?? "op",
                namespace: entry.string(atPath: "ns") ?? "",
                operation: entry.string(atPath: "op") ?? "",
                runningSeconds: entry.double(atPath: "secs_running") ?? 0,
                client: entry.string(atPath: "client"),
                appName: entry.string(atPath: "appName")
            )
        }
    }

    /// Kills a running operation. Treated as a mutation: read-only profiles may not do it
    /// (CONN-8 explicitly lists "kill op").
    public func killOp(_ opid: Int) async throws {
        try requireWritable()
        try await run(["killOp": 1, "op": opid], database: "admin", writable: true)
    }

    // MARK: - Connection test (CONN-5)

    /// Phased connection probe used by the edit sheet.
    ///
    /// Never throws — the failure is part of the result — and is cancellable: cancelling the
    /// enclosing task returns a `.cancelled` result at whatever phase it had reached.
    public func test() async -> TestResult {
        let clock = ContinuousClock()
        let start = clock.now
        func elapsed() -> Double {
            let duration = clock.now - start
            return Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        }

        var phase = TestPhase.resolving
        do {
            let settings = try MongoURIRewriter.settings(for: target, secret: secret)

            if Task.isCancelled { return TestResult(succeeded: false, phaseReached: phase, elapsedMS: elapsed(), error: .cancelled) }

            phase = .connecting
            if case .failed(let error) = await MongoReachabilityProbe.probe(
                settings: settings,
                timeoutMS: target.connectTimeoutMS
            ) {
                return TestResult(succeeded: false, phaseReached: phase, elapsedMS: elapsed(), error: error)
            }

            if Task.isCancelled { return TestResult(succeeded: false, phaseReached: phase, elapsedMS: elapsed(), error: .cancelled) }

            phase = .authenticating
            let cluster = try Self.makeCluster(settings: settings, logger: logger)
            defer { Task { await cluster.disconnect() } }

            phase = .handshaking
            let info: ServerInfo
            do {
                info = try await Self.loadServerInfo(pool: cluster, timeoutMS: target.connectTimeoutMS)
            } catch {
                let refined = await Self.refineConnectFailure(
                    MongoErrorClassifier.classify(error),
                    settings: settings,
                    timeoutMS: target.connectTimeoutMS
                )
                let failedPhase: TestPhase = refined.isAuthenticationProblem ? .authenticating : phase
                return TestResult(
                    succeeded: false,
                    phaseReached: failedPhase,
                    elapsedMS: elapsed(),
                    error: refined
                )
            }
            return TestResult(
                succeeded: true,
                phaseReached: .finished,
                elapsedMS: elapsed(),
                serverInfo: info
            )
        } catch {
            return TestResult(
                succeeded: false,
                phaseReached: phase,
                elapsedMS: elapsed(),
                error: MongoErrorClassifier.classify(error)
            )
        }
    }
}

// MARK: - Deadlines

/// Races `operation` against a deadline, throwing ``KalakiError/timeout`` if the deadline wins and
/// ``KalakiError/cancelled`` if the surrounding task is cancelled first.
///
/// MongoKitten's awaits are not interruptible by task cancellation — they resolve NIO promises —
/// so every server call in Kalaki is wrapped in this. It is what makes "every server operation is
/// cancellable" (§4) and the CONN-5 timeout classification true rather than aspirational.
///
/// # Why this is not a `withThrowingTaskGroup`
///
/// The obvious implementation races the operation against `Task.sleep` in a task group and lets
/// the first result win. It does not work: a task group **implicitly awaits every child before it
/// returns**, and `cancelAll()` does nothing to a child parked on an unresolved NIO promise. So
/// when the server stops answering without closing the socket — a sleeping laptop, a paused VM, a
/// `SIGSTOP`ed mongod — the group returned the timeout only once the driver's own ~40 s
/// rediscovery finally gave up. Measured on the dev server: a 2 000 ms budget took 39.96 s to
/// surface, with the Cancel button in the UI unable to do anything about it.
///
/// Resolving a continuation from whichever task finishes first, and never awaiting the loser, is
/// what actually bounds the wall clock. The abandoned operation task finishes on its own later
/// and its result is dropped.
func withDeadline<T: Sendable>(
    milliseconds: Int?,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    guard let milliseconds, milliseconds > 0 else { return try await operation() }

    let box = DeadlineBox<T>()
    let priority = Task.currentPriority

    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            box.attach(continuation)
            box.setWork(
                Task.detached(priority: priority) {
                    do { box.finish(.success(try await operation())) }
                    catch { box.finish(.failure(error)) }
                }
            )
            box.setTimer(
                Task.detached(priority: priority) {
                    try? await Task.sleep(nanoseconds: UInt64(milliseconds) * 1_000_000)
                    box.finish(.failure(KalakiError.timeout))
                }
            )
        }
    } onCancel: {
        box.finish(.failure(KalakiError.cancelled))
    }
}

/// Single-shot delivery for ``withDeadline(milliseconds:operation:)``.
///
/// Three producers race to complete one continuation — the operation, the deadline timer and the
/// cancellation handler — and exactly one of them must win. The lock is held only around the
/// bookkeeping, never across `resume`, so no producer can deadlock another.
///
/// `attach` can arrive *after* a result when the cancellation handler fires before the
/// continuation has been installed (a task cancelled before `withDeadline` suspends), which is why
/// an early result is parked in `pending`.
private final class DeadlineBox<T: Sendable>: @unchecked Sendable {

    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var pending: Result<T, Error>?
    private var work: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var isFinished = false

    func attach(_ continuation: CheckedContinuation<T, Error>) {
        lock.lock()
        if let pending {
            self.pending = nil
            lock.unlock()
            continuation.resume(with: pending)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func setWork(_ task: Task<Void, Never>) {
        lock.lock()
        let alreadyFinished = isFinished
        if !alreadyFinished { work = task }
        lock.unlock()
        if alreadyFinished { task.cancel() }
    }

    func setTimer(_ task: Task<Void, Never>) {
        lock.lock()
        let alreadyFinished = isFinished
        if !alreadyFinished { timer = task }
        lock.unlock()
        if alreadyFinished { task.cancel() }
    }

    /// Delivers `result` if nothing has been delivered yet; later calls are dropped.
    func finish(_ result: Result<T, Error>) {
        lock.lock()
        if isFinished {
            lock.unlock()
            return
        }
        isFinished = true
        let waiting = continuation
        continuation = nil
        if waiting == nil { pending = result }
        let pendingWork = work
        let pendingTimer = timer
        work = nil
        timer = nil
        lock.unlock()

        waiting?.resume(with: result)
        pendingTimer?.cancel()
        // The operation task is asked to stop, but it is never awaited: MongoKitten will not
        // honour the cancellation while it is parked on a NIO promise, and waiting for it is
        // exactly the bug this type exists to fix.
        if case .failure = result { pendingWork?.cancel() }
    }
}
