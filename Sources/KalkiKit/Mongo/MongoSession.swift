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

    /// SSH password or key passphrase (CONN-4). Supplied by the caller, or read from the Keychain
    /// on first use so an existing call site that only knows about the MongoDB password still
    /// gets a working tunnel. Never logged, never put in an ssh argument.
    private var sshSecret: String?
    private var hasResolvedSSHSecret: Bool

    private let logger: Logger

    // MARK: - Connection state

    private var cluster: MongoCluster?
    private var currentState: SessionState = .disconnected
    private var observers: [UUID: AsyncStream<SessionState>.Continuation] = [:]
    private var reconnectTask: Task<Void, Never>?
    private var cachedServerInfo: ServerInfo?

    // MARK: - SSH tunnel state (CONN-4)

    /// The live tunnel, when the profile asks for one. Owned by the session rather than by
    /// ``SessionHub`` because ``runReconnectLoop()`` has to be able to re-open it: a hub-owned
    /// tunnel could be torn down but never rebuilt from inside the retry.
    private var tunnel: SSHTunnelHandle?
    private var tunnelWatcher: Task<Void, Never>?
    /// The loopback-rebound connection string the driver actually dials. `nil` when there is no
    /// tunnel, in which case ``MongoTarget/uri`` is used unchanged.
    private var tunnelledURI: String?
    private var tunnelNotes: [String] = []
    /// Injected by tests and self-tests; production uses ``ProcessTunnel/shared``.
    private var tunnelProvider: SSHTunnelProviding = ProcessTunnel.shared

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

    public init(target: MongoTarget, secret: String? = nil, sshSecret: String? = nil) {
        self.target = target
        self.secret = secret
        self.sshSecret = sshSecret
        self.hasResolvedSSHSecret = sshSecret != nil
        self.logger = Logger(label: "com.kalkidb.session")
    }

    /// Contract form: takes any type that can describe itself as a ``MongoTarget`` — which
    /// `ConnectionProfile` (T02) does by implementing ``MongoConnectionDescribing``.
    public init(profile: some MongoConnectionDescribing, secret: String?, sshSecret: String? = nil) {
        self.init(target: profile.mongoTarget, secret: secret, sshSecret: sshSecret)
    }

    /// Swaps the tunnel implementation. Only tests and self-tests call this — production always
    /// uses ``ProcessTunnel``, and a future `NIOSSHTunnel` would be installed here.
    func useTunnelProvider(_ provider: SSHTunnelProviding) {
        tunnelProvider = provider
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
    /// Runs Kalki's own DNS + TCP probe first so a refused port, a black-holed address and an
    /// unresolvable name produce three different errors instead of MongoKitten's single
    /// "no available hosts".
    public func connect() async throws {
        if case .connected = currentState, cluster != nil { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        setState(.connecting)

        do {
            // Checked before anything else touches the network: the bundled driver only performs
            // SCRAM-SHA-1/-256, so X.509, LDAP, Kerberos and AWS IAM would otherwise either reach
            // MongoKitten's own opaque `unsupportedAuthenticationMechanism` seconds into a
            // handshake, or — the worse failure mode — connect without ever authenticating at
            // all. This is the single chokepoint every connect passes through (``SessionHub``
            // calls nothing but this), so gating here covers the editor's Test Connection button
            // and every real connect the same way.
            if let mechanism = target.unsupportedAuthMechanism {
                throw KalkiError.auth(
                    "\(mechanism.title) authentication is not implemented by the bundled "
                        + "MongoKitten driver, which performs SCRAM-SHA-1 and SCRAM-SHA-256 only. "
                        + "Nothing was sent to the server. Edit the connection and switch to "
                        + "Username / Password (SCRAM) to connect today."
                )
            }

            // The tunnel comes first: everything after this line dials 127.0.0.1, and a tunnel
            // failure must be reported as a tunnel failure rather than as an unreachable server.
            let settings = try await settingsForConnect()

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
            let kalki = MongoErrorClassifier.classify(error)
            await teardownCluster()
            // `settingsForConnect()` may already have opened the tunnel before the reachability
            // probe or `loadServerInfo` threw — an authenticated ssh child and its loopback
            // listener must not survive a failed connect any more than they survive a deliberate
            // `disconnect()`, or the row sits in `.error` state with production still reachable
            // through it until something else happens to retry or close it.
            await teardownTunnel()
            setState(.error(kalki))
            throw kalki
        }
    }

    /// Closes the pool and stops any reconnect attempt. Safe to call repeatedly.
    public func disconnect() async {
        // Live tails hold their own non-pooled connections, which `cluster.disconnect()` below
        // does not reach. Stopping them first is what keeps a closed connection from leaving a
        // server-side change-stream cursor and a running Task behind.
        cancelAllChangeStreams()
        reconnectTask?.cancel()
        reconnectTask = nil
        await teardownCluster()
        await teardownTunnel()
        cachedServerInfo = nil
        setState(.disconnected)
    }

    // MARK: - SSH tunnel (CONN-4)

    /// Sentences the connection surface shows about this session — currently only the replica-set
    /// pinning warning a tunnel forces. Empty for a direct connection.
    public var notes: [String] { tunnelNotes }

    /// True once a tunnel is open and serving.
    public var isTunnelled: Bool { tunnel != nil }

    /// `kalki@bastion:22`, for the status surface. `nil` when this session is direct.
    public nonisolated var tunnelSummary: String? { target.ssh?.summary }

    /// Builds the settings to connect with, opening the tunnel first when the profile has one.
    ///
    /// The rewritten URI is kept in ``tunnelledURI`` so a reconnect re-uses the same shape, and
    /// so ``MongoTarget/uri`` stays the record of what the user actually configured.
    private func settingsForConnect() async throws -> ConnectionSettings {
        guard let options = target.ssh else {
            tunnelledURI = nil
            tunnelNotes = []
            return try MongoURIRewriter.settings(for: target, secret: secret)
        }

        let plan = try MongoURIRewriter.tunnelPlan(for: target.uri)
        let handle = try await openTunnel(options: options, plan: plan)
        let rewritten = try MongoURIRewriter.rebindingHosts(
            target.uri,
            to: handle.localEndpoints,
            pinToOneNode: plan.pinsToOneNode
        )
        tunnelledURI = rewritten
        tunnelNotes = plan.notes
        return try MongoURIRewriter.settings(for: target, secret: secret, overrideURI: rewritten)
    }

    /// Opens the tunnel and starts watching it for an unexpected death.
    private func openTunnel(
        options: SSHTunnelOptions,
        plan: MongoURIRewriter.TunnelPlan
    ) async throws -> SSHTunnelHandle {
        await teardownTunnel()

        let config = SSHTunnelConfig(
            host: options.host,
            port: options.port,
            user: options.user,
            authentication: try authentication(for: options),
            remotes: plan.remotes,
            connectTimeoutSeconds: max(5, target.connectTimeoutMS / 1000),
            readinessTimeoutSeconds: max(15, Double(target.connectTimeoutMS) / 1000 * 3)
        )
        logger.info("Opening SSH tunnel \(config.redactedDescription)")

        let handle: SSHTunnelHandle
        do {
            handle = try await tunnelProvider.open(config)
        } catch let failure as SSHTunnelFailure {
            throw failure.kalkiError
        }
        tunnel = handle

        tunnelWatcher = Task { [weak self] in
            for await event in handle.events {
                guard case .died(let error) = event else { continue }
                await self?.noteTunnelLost(error)
            }
        }
        return handle
    }

    /// Chooses the ssh authentication method, pulling the secret from the Keychain when the
    /// caller did not pass one.
    ///
    /// A password profile with no password is **not** silently downgraded to agent auth: that is
    /// exactly the class of bug this whole lane exists to remove, so it fails with copy that says
    /// what to do.
    private func authentication(for options: SSHTunnelOptions) throws -> SSHTunnelConfig.Authentication {
        let secretForSSH = resolvedSSHSecret()
        switch options.authKind {
        case .password:
            guard let secretForSSH, !secretForSSH.isEmpty else {
                throw KalkiError.auth(
                    "SSH tunnel: this connection uses a password for \(options.summary), but no "
                        + "password is stored in the Keychain. Open the connection and enter it again."
                )
            }
            return .password(secretForSSH)
        case .privateKey:
            guard let path = options.privateKeyPath, !path.isEmpty else {
                // No identity file named: let ssh-agent and ~/.ssh/config decide, which is what a
                // user with a hardware key or a ProxyJump host expects.
                return .agent
            }
            return .privateKey(path: (path as NSString).expandingTildeInPath, passphrase: secretForSSH)
        }
    }

    /// The SSH secret, read from the Keychain once if the caller did not supply it.
    ///
    /// Reading here rather than at every call site keeps the tunnel working for the existing
    /// `MongoSession(profile:secret:)` entry point, which predates SSH support.
    private func resolvedSSHSecret() -> String? {
        if hasResolvedSSHSecret { return sshSecret }
        hasResolvedSSHSecret = true
        let field: KeychainVault.Field = target.ssh?.authKind == .password ? .sshPassword : .keyPassphrase
        sshSecret = KeychainVault.secret(for: KeychainVault.key(profileID: target.id, field: field))
        return sshSecret
    }

    private func teardownTunnel() async {
        tunnelWatcher?.cancel()
        tunnelWatcher = nil
        if let tunnel {
            await tunnel.close()
        }
        tunnel = nil
        tunnelledURI = nil
    }

    /// The tunnel died under a live connection (CONN-7).
    ///
    /// The user must be told it was the *tunnel*, not the database: those two have completely
    /// different fixes, and "connection lost" against a healthy server sends people hunting for a
    /// problem that is not there.
    private func noteTunnelLost(_ error: KalkiError) async {
        guard tunnel != nil else { return }
        tunnel = nil
        tunnelledURI = nil
        await teardownCluster()

        guard target.maximumReconnectAttempts > 0, reconnectTask == nil else {
            setState(.error(error))
            return
        }
        // Publish the cause before the retry state so an observer that only keeps the latest
        // value still had a chance to record why the session dropped.
        setState(.error(error))
        setState(.reconnecting(attempt: 1))
        reconnectTask = Task { [weak self] in
            await self?.runReconnectLoop()
        }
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
    private func noteConnectionLost(_ error: KalkiError) {
        guard target.maximumReconnectAttempts > 0, reconnectTask == nil else { return }
        guard case .connected = currentState else { return }
        setState(.reconnecting(attempt: 1))
        reconnectTask = Task { [weak self] in
            await self?.runReconnectLoop()
        }
    }

    private func runReconnectLoop() async {
        var attempt = 1
        var lastFailure: KalkiError?
        while attempt <= target.maximumReconnectAttempts, !Task.isCancelled {
            setState(.reconnecting(attempt: attempt))
            let backoff = min(Self.maximumBackoffSeconds, 0.5 * pow(2, Double(attempt - 1)))
            try? await Task.sleep(nanoseconds: UInt64(backoff * 1_000_000_000))
            if Task.isCancelled { break }

            await teardownCluster()
            do {
                // A tunnelled session cannot reconnect through a dead tunnel, so the tunnel is
                // rebuilt first — `settingsForConnect()` re-opens it and re-derives the loopback
                // ports, which will not be the same ones as last time.
                if target.ssh != nil, tunnel == nil {
                    logger.info("Reconnect attempt \(attempt): re-opening the SSH tunnel first")
                }
                let settings = try await settingsForConnect()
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
                lastFailure = MongoErrorClassifier.classify(error)
                attempt += 1
            }
        }
        await teardownCluster()
        await teardownTunnel()
        reconnectTask = nil
        if !Task.isCancelled {
            // Carry the last cause forward: for a tunnelled profile that is the difference between
            // "the bastion refused the key" and a bare "reconnection gave up".
            let cause = lastFailure?.errorDescription.map { " Last failure: \($0)" } ?? ""
            setState(
                .error(
                    .network(
                        "Reconnection gave up after \(target.maximumReconnectAttempts) attempts.\(cause)"
                    )
                )
            )
        }
    }

    // MARK: - Command plumbing

    /// The live pool, connecting on demand (NAV-3 expands a connection lazily).
    private func requirePool() async throws -> MongoConnectionPool {
        if let cluster { return cluster }
        try await connect()
        guard let cluster else { throw KalkiError.network("The connection is not open.") }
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
        // this layer to already be a classified ``KalkiError``, never a raw driver or Swift error.
        if Task.isCancelled { throw KalkiError.cancelled }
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
            let kalki = MongoErrorClassifier.classify(error)
            if kalki.indicatesLostConnection { noteConnectionLost(kalki) }
            throw kalki
        }
    }

    /// Checks out a connection from the pool **under Kalki's own deadline**.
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
            throw KalkiError.server(code: nil, message: "The server sent an empty reply.")
        }
        let decoded = RawBSON.decodingDecimal128(document)
        try assertOK(decoded)
        return decoded
    }

    /// Throws a classified ``KalkiError`` when a reply is not `ok: 1`, or carries write errors.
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
        if target.isReadOnly { throw KalkiError.readOnlyProfile }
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

    /// Throws ``KalkiError/readOnlyProfile`` when a read-only profile is asked to run a pipeline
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
            throw KalkiError.server(code: nil, message: "The server reply did not contain a cursor.")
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
                if Task.isCancelled { throw KalkiError.cancelled }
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
    /// throws ``KalkiError/cancelled`` the moment the surrounding task is cancelled, which is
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
    /// 200-collection `kalki_perf_200` fixture (`PerformanceTests`): width 8 took ~1 020 ms,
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
        } catch let error as KalkiError where error == .timeout {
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
    /// their password is simply wrong. Kalki's own TCP probe has already proved the host answers,
    /// so a single `MongoConnection.connect` — which performs the same handshake and surfaces the
    /// authentication error properly — is run to find out which it really is.
    ///
    /// Known cost: the public `MongoConnection.connect(settings:)` has no `eventLoopGroup`
    /// parameter (only the internal overload does), so unlike ``makeCluster`` this cannot run on
    /// ``eventLoopGroup`` — it allocates a single-thread group that `close()` does not shut down.
    /// It runs only after a connect has already failed *and* Kalki's TCP probe proved the host
    /// answers, so the cost is one thread per genuinely-failed handshake, not per connect.
    /// Fixing it properly needs MongoKitten to expose the group on the public overload.
    static func refineConnectFailure(
        _ original: KalkiError,
        settings: ConnectionSettings,
        timeoutMS: Int
    ) async -> KalkiError {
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

    /// The whole `serverStatus` reply.
    ///
    /// ``serverStatus()`` returns the typed MON-2 sample, which deliberately carries only the
    /// fields the sparklines draw. The change-stream leak check needs
    /// `metrics.cursor.open.total`, so it reads the raw document rather than widening the
    /// published snapshot with a field no view uses.
    func rawServerStatus() async throws -> BSONDocument {
        try await run(["serverStatus": 1], database: "admin")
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

    // MARK: - Change streams (live tail)

    /// One running change stream, so the session can stop it and so the cursor it holds server-side
    /// is visible to anything that has to prove nothing was leaked.
    private struct LiveChangeStream {
        var task: Task<Void, Never>
        var cursorID: Int64?
    }

    private var changeStreams: [UUID: LiveChangeStream] = [:]

    /// Cursor ids of every change stream this session currently holds open on the server.
    ///
    /// Exists for the leak check: a cancelled tail that leaves an entry here — or an entry the
    /// server still knows about — is the bug, not a detail.
    public var openChangeStreamCursorIDs: [Int64] {
        changeStreams.values.compactMap(\.cursorID)
    }

    public var liveChangeStreamCount: Int { changeStreams.count }

    /// Watches a collection (or the whole database, with `coll: nil`) and delivers every change.
    ///
    /// The returned stream ends when the consumer stops iterating, when the watched namespace is
    /// invalidated (dropped or renamed — the final event delivered is the `invalidate`), or with a
    /// classified error the stream could not be resumed from.
    ///
    /// # Resuming
    ///
    /// Every event carries its ``ResumeToken`` and the pump remembers the last one. A resumable
    /// failure — a dropped socket, an election, a reaped cursor — re-opens the cursor from that
    /// token, so the consumer sees a pause and then the changes that happened during it, not a
    /// hole. ``ChangeStreamResumability`` decides what "resumable" means;
    /// `ChangeStreamHistoryLost` (286) deliberately is not, and surfaces as its own sentence
    /// saying the gap is unrecoverable rather than as a generic server error.
    ///
    /// Persisting a token across app launches is supported too: hold the last event's
    /// `resumeToken` and open the next watch with `options.resuming(after:)`.
    ///
    /// # Cost
    ///
    /// The tail runs on its own connection, taken with `[.new, .notPooled]`, because each
    /// `getMore` blocks server-side for `maxAwaitTimeMS`; on a pooled connection a single live
    /// tail would stall every other query the app makes. The connection and its cursor are closed
    /// on every exit path including cancellation.
    ///
    /// Read-only profiles may watch — it is a read. A pipeline containing `$out`/`$merge` is
    /// refused by the same CONN-8 guard the other read entry points use.
    public func watch(
        db: String,
        coll: String?,
        pipeline: [BSONDocument] = [],
        options: ChangeStreamWatchOptions = ChangeStreamWatchOptions()
    ) async throws -> AsyncThrowingStream<ChangeEvent, Error> {
        try requireWritableIfPipelineWrites(pipeline)
        try await requireChangeStreamCapableTopology()

        let pool = try await requirePool()
        let handle = UUID()
        let (stream, continuation) = AsyncThrowingStream<ChangeEvent, Error>.makeStream(
            of: ChangeEvent.self,
            bufferingPolicy: .bufferingNewest(options.bufferedEventLimit)
        )

        // Bound here rather than inside the task: the pump must not hold this session alive, and
        // a weak reference re-read inside a `@Sendable` closure is a Swift 6 error.
        let noteCursor: @Sendable (Int64?) async -> Void = { [weak self] cursorID in
            await self?.noteChangeStreamCursor(handle, cursorID)
        }
        let socketTimeoutMS = target.socketTimeoutMS
        let connectTimeoutMS = target.connectTimeoutMS

        // Deliberately detached: the pump spends its life parked in a blocking `getMore`, and a
        // child task of whoever called `watch` would tie the tail's lifetime to a caller that has
        // long since returned.
        let task = Task.detached(priority: .utility) { [weak self] in
            await MongoSession.pumpChangeStream(
                pool: pool,
                database: db,
                collection: coll,
                pipeline: pipeline,
                options: options,
                socketTimeoutMS: socketTimeoutMS,
                connectTimeoutMS: connectTimeoutMS,
                noteCursor: noteCursor,
                continuation: continuation
            )
            await self?.forgetChangeStream(handle)
        }

        // Recorded before the first suspension point after the task is created, so the pump's own
        // `noteCursor` hop can never find the entry missing.
        changeStreams[handle] = LiveChangeStream(task: task, cursorID: nil)

        continuation.onTermination = { [weak self] _ in
            task.cancel()
            Task { await self?.forgetChangeStream(handle) }
        }
        return stream
    }

    /// Stops every live tail. Called by ``disconnect()`` so closing a connection cannot leave a
    /// pump running against a pool that is about to go away.
    ///
    /// Cancels without awaiting on purpose: the pump's cleanup hops back onto this actor to clear
    /// its cursor id, so waiting for it here would deadlock. The kill-cursor itself runs in a
    /// detached task that cancellation does not reach, exactly as ``killCursor(_:collection:database:pool:)``
    /// does for ordinary queries.
    public func cancelAllChangeStreams() {
        for stream in changeStreams.values { stream.task.cancel() }
        changeStreams.removeAll()
    }

    private func noteChangeStreamCursor(_ handle: UUID, _ cursorID: Int64?) {
        changeStreams[handle]?.cursorID = cursorID
    }

    private func forgetChangeStream(_ handle: UUID) {
        changeStreams[handle] = nil
    }

    /// Refuses a watch against a standalone before it reaches the server.
    ///
    /// The raw server error is `40573 … only supported on replica sets`, which is accurate and
    /// tells a user nothing about what to do. Kalki already knows the topology from the connect
    /// handshake, so the refusal is immediate and says what is wrong with the *connection*.
    private func requireChangeStreamCapableTopology() async throws {
        let info: ServerInfo
        if let cachedServerInfo { info = cachedServerInfo } else { info = try await serverInfo() }
        guard info.topology != .standalone else {
            throw ChangeStreamFault.requiresReplicaSet.kalkiError
        }
    }

    /// Opens the cursor, tails it, resumes it, and closes it. Runs off the actor.
    ///
    /// Off-actor is not an optimisation: a `getMore` on a change stream blocks for up to
    /// `maxAwaitTimeMS`, and running that on the actor would make every other call on this session
    /// queue behind the tail.
    static func pumpChangeStream(
        pool: MongoConnectionPool,
        database: String,
        collection: String?,
        pipeline: [BSONDocument],
        options: ChangeStreamWatchOptions,
        socketTimeoutMS: Int,
        connectTimeoutMS: Int,
        noteCursor: @escaping @Sendable (Int64?) async -> Void,
        continuation: AsyncThrowingStream<ChangeEvent, Error>.Continuation
    ) async {
        var current = options
        var attempt = 0
        // A blocking `getMore` must be allowed to outlast the await window it asked for, or every
        // idle second of a quiet collection would look like a timeout.
        let getMoreTimeoutMS = max(socketTimeoutMS, options.maxAwaitTimeMS + 10_000)

        while !Task.isCancelled {
            var connection: MongoConnection?
            var cursorID: Int64 = 0
            var cursorCollection = collection ?? ChangeStreamCommands.databaseWideCollection

            do {
                // `.writable` selects the primary: a change stream against a secondary would work
                // but would report changes at that member's lag, which is not what "live" means.
                let opened = try await withDeadline(milliseconds: connectTimeoutMS) {
                    try await pool.next(for: [.writable, .new, .notPooled])
                }
                connection = opened

                let reply = try await execute(
                    ChangeStreamCommands.open(
                        collection: collection,
                        pipeline: pipeline,
                        options: current
                    ),
                    database: database,
                    on: opened,
                    timeoutMS: socketTimeoutMS
                )
                guard var batch = ChangeStreamCommands.batch(from: reply) else {
                    throw KalkiError.server(
                        code: nil,
                        message: "The server did not return a cursor for the change stream."
                    )
                }
                cursorID = batch.cursorID
                if let namespace = batch.collection, !namespace.isEmpty { cursorCollection = namespace }
                // A stream that dies before its first event has no token. The server's clock at
                // the moment the cursor opened is the resume position that keeps the gap covered;
                // without it the retry would restart at "now" and silently swallow whatever
                // happened while the connection was down.
                if case .now = current.start, let operationTime = batch.operationTime {
                    current.start = .atOperationTime(
                        seconds: operationTime.seconds,
                        increment: operationTime.increment
                    )
                }
                await noteCursor(cursorID == 0 ? nil : cursorID)

                var invalidated = false
                tail: while true {
                    for document in batch.events {
                        guard let event = ChangeEvent(document: document) else { continue }
                        current = current.resuming(after: event.resumeToken)
                        if case .dropped = continuation.yield(event) {
                            // The stream's own buffer, not the consumer, just evicted an event to
                            // make room for this one — that event never reaches `ingest`, so
                            // nothing downstream (the ring's `receivedCount`/`droppedCount`) ever
                            // learns it existed. Ending the tail here through the same
                            // `continuation.finish(throwing:)` every other unrecoverable failure
                            // on this path uses is what actually gets that in front of the user,
                            // instead of leaving the drop count silently short forever.
                            await closeChangeStream(
                                cursorID: cursorID,
                                collection: cursorCollection,
                                database: database,
                                connection: connection
                            )
                            await noteCursor(nil)
                            continuation.finish(
                                throwing: KalkiError.network(
                                    "Live Tail could not keep up and had to drop buffered events "
                                        + "before they could be counted. Restart Live Tail to "
                                        + "resume watching for changes."
                                )
                            )
                            return
                        }
                        if event.operation.endsTheStream { invalidated = true }
                    }
                    // Even an empty batch moves the cursor forward. Taking the server's
                    // post-batch token is what stops an idle tail from ageing out of the oplog.
                    if let token = batch.postBatchResumeToken, !invalidated {
                        current = current.resuming(after: token)
                    }
                    if invalidated { break tail }
                    if Task.isCancelled { throw KalkiError.cancelled }
                    guard cursorID != 0 else {
                        // The server closed the cursor without invalidating the namespace —
                        // a reaped or killed cursor. Resumable: that is what the token is for.
                        throw KalkiError.network("The server closed the change stream cursor.")
                    }

                    let next = try await execute(
                        ChangeStreamCommands.getMore(
                            cursorID: cursorID,
                            collection: cursorCollection,
                            options: current
                        ),
                        database: database,
                        on: opened,
                        timeoutMS: getMoreTimeoutMS
                    )
                    guard let following = ChangeStreamCommands.batch(from: next) else {
                        throw KalkiError.server(
                            code: nil,
                            message: "The server sent a change-stream reply with no cursor."
                        )
                    }
                    batch = following
                    cursorID = following.cursorID
                    await noteCursor(cursorID == 0 ? nil : cursorID)
                    // A completed `getMore` is the only proof the tail is genuinely healthy
                    // again, so that — not merely re-opening the cursor — is what refunds the
                    // resume budget. Resetting on a successful open instead would let a stream
                    // that opens and then fails every time retry for ever.
                    attempt = 0
                }

                // The namespace went away. The `invalidate` event has already been delivered, so
                // the consumer knows why the tail stopped; ending cleanly is correct here.
                await closeChangeStream(
                    cursorID: cursorID,
                    collection: cursorCollection,
                    database: database,
                    connection: connection
                )
                await noteCursor(nil)
                continuation.finish()
                return
            } catch {
                let kalki = MongoErrorClassifier.classify(error)
                await closeChangeStream(
                    cursorID: cursorID,
                    collection: cursorCollection,
                    database: database,
                    connection: connection
                )
                await noteCursor(nil)

                if kalki == .cancelled || Task.isCancelled {
                    continuation.finish()
                    return
                }
                guard ChangeStreamResumability.isResumable(kalki), attempt < current.maximumResumeAttempts else {
                    continuation.finish(throwing: kalki)
                    return
                }
                attempt += 1
                let backoff = min(maximumBackoffSeconds, 0.25 * pow(2, Double(attempt - 1)))
                try? await Task.sleep(nanoseconds: UInt64(backoff * 1_000_000_000))
            }
        }

        await noteCursor(nil)
        continuation.finish()
    }

    /// Kills the cursor and closes the tail's private connection, best effort.
    ///
    /// Runs in a detached task for the same reason ``killCursor(_:collection:database:pool:)``
    /// does: the moment the cursor most needs killing is the moment the surrounding task was
    /// cancelled, and a cancelled task cannot issue a command. Without this a stopped live tail
    /// leaves a cursor sitting on the server until its ten-minute timeout — measurable in
    /// `serverStatus().metrics.cursor.open.total`, and asserted by the self-test.
    static func closeChangeStream(
        cursorID: Int64,
        collection: String,
        database: String,
        connection: MongoConnection?
    ) async {
        guard let connection else { return }
        let kill = ChangeStreamCommands.killCursors(cursorID: cursorID, collection: collection)
        await Task.detached {
            if cursorID != 0, !collection.isEmpty {
                _ = try? await execute(kill, database: database, on: connection, timeoutMS: 2_000)
            }
            await connection.close()
        }.value
    }

    // MARK: - Profiler

    /// The `profile` setting of one database (`{ profile: -1 }`), which changes nothing.
    public func profilingStatus(db: String) async throws -> ProfilingStatus {
        let reply = try await run(ProfilerCommands.readStatus, database: db)
        return ProfilingStatus(database: db, reply: reply)
    }

    /// Sets the profiler level, and returns what it was.
    ///
    /// This is a **write to server configuration**, not a client setting: it persists after Kalki
    /// quits and it costs the server on every subsequent operation. It therefore goes through
    /// ``requireWritable()`` like any other mutation (CONN-8) — a read-only profile may look at
    /// the profiler but may not switch it on.
    ///
    /// The returned status is the setting that was in force before the call, which is what makes
    /// "turn it on, look, put it back" possible; discard it if you do not intend to restore.
    ///
    /// `slowMS` and `sampleRate` are optional and omitted from the command when `nil`, because
    /// both are server-wide values that this command happens to set and re-sending the current
    /// value would silently re-assert a setting the user never touched.
    @discardableResult
    public func setProfilingLevel(
        db: String,
        level: ProfilingStatus.Level,
        slowMS: Int? = nil,
        sampleRate: Double? = nil
    ) async throws -> ProfilingStatus {
        try requireWritable()
        let reply = try await run(
            ProfilerCommands.setLevel(level, slowMS: slowMS, sampleRate: sampleRate),
            database: db,
            writable: true
        )
        return ProfilingStatus(database: db, reply: reply)
    }

    /// Reads `system.profile`, newest first.
    ///
    /// An empty result is the normal answer for a database where profiling has never been
    /// enabled: `system.profile` is created the first time the level is raised, so its absence is
    /// information, not a failure. Everything else — an unreadable collection, a permission
    /// problem — still throws.
    public func profilerEntries(
        db: String,
        filter: BSONDocument? = nil,
        limit: Int = 200
    ) async throws -> [ProfilerEntry] {
        do {
            let reply = try await run(
                ProfilerCommands.entries(database: db, filter: filter, limit: limit),
                database: db
            )
            let documents = try await drain(reply, database: db, limit: limit, timeoutMS: nil)
            return documents.compactMap(ProfilerEntry.init(document:))
        } catch let error as KalkiError where ProfilerCommands.isMissingProfileCollection(error) {
            return []
        }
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
        // Test Connection has to go through the tunnel too. A test that quietly connects direct
        // while the real connect tunnels (or the reverse) is the exact class of lie CONN-4 is
        // being fixed for. A session that is already connected reuses its live tunnel; an idle
        // one opens a throwaway and closes it again below.
        var openedTemporaryTunnel = false
        do {
            let settings: ConnectionSettings
            if target.ssh != nil, tunnel == nil {
                settings = try await settingsForConnect()
                openedTemporaryTunnel = true
            } else if let tunnelledURI {
                settings = try MongoURIRewriter.settings(
                    for: target, secret: secret, overrideURI: tunnelledURI
                )
            } else {
                settings = try MongoURIRewriter.settings(for: target, secret: secret)
            }
            defer {
                if openedTemporaryTunnel { Task { await self.teardownTunnel() } }
            }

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
            if openedTemporaryTunnel { await teardownTunnel() }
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

/// Races `operation` against a deadline, throwing ``KalkiError/timeout`` if the deadline wins and
/// ``KalkiError/cancelled`` if the surrounding task is cancelled first.
///
/// MongoKitten's awaits are not interruptible by task cancellation — they resolve NIO promises —
/// so every server call in Kalki is wrapped in this. It is what makes "every server operation is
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
                    box.finish(.failure(KalkiError.timeout))
                }
            )
        }
    } onCancel: {
        box.finish(.failure(KalkiError.cancelled))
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
