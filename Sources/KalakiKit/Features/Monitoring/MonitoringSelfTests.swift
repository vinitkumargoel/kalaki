import Foundation

/// End-to-end self-tests for MON-1/2/3, run through the real ``MonitoringModel`` against the
/// live dev servers.
///
///     swift run Kalaki --selftest monitoring
///
/// Registration: the integrator adds `+ MonitoringSelfTests.cases` to `Registry.selfTests`.
///
/// Nothing here is simulated. The ops-table cases start a genuinely slow `$where` scan of the
/// seeded 1.2 M-document `shop.orders` **from a second connection**, watch it appear in the live
/// `$currentOp` output, and then kill it and assert that the client running it saw the interrupt.
/// No collection is created, modified or dropped.
enum MonitoringSelfTests {

    static let area = "monitoring"

    // MARK: - Harness

    /// A monitoring tab with private toast/confirm centres, so a case can answer its own
    /// destructive dialog without touching the app-wide ones.
    @MainActor
    struct Harness {
        let model: MonitoringModel
        let session: MongoSession
        let toasts: ToastCenter
        let confirms: ConfirmCenter

        func tearDown() async {
            model.stop()
            await session.disconnect()
        }
    }

    static func target(
        uri: String,
        name: String,
        readOnly: Bool = false,
        appName: String = "Kalaki monitoring selftest"
    ) -> MongoTarget {
        MongoTarget(
            name: name,
            uri: uri,
            isReadOnly: readOnly,
            defaultDatabase: "admin",
            connectTimeoutMS: 8_000,
            socketTimeoutMS: 120_000,
            applicationName: appName,
            maximumReconnectAttempts: 0
        )
    }

    static func profile(name: String, uri: String, readOnly: Bool = false) -> ConnectionProfile {
        var profile = ConnectionProfile(name: name, environment: .dev, uriString: uri)
        profile.isReadOnly = readOnly
        return profile
    }

    /// Connects a session and wraps it in a model. Never returns an unconnected harness.
    @MainActor
    static func makeHarness(
        uri: String = DevServers.standalone,
        name: String = "monitoring-dev",
        readOnly: Bool = false
    ) async throws -> Harness {
        let session = MongoSession(target: target(uri: uri, name: name, readOnly: readOnly))
        try await session.connect()
        let toasts = ToastCenter()
        toasts.autoDismissSeconds = 3_600
        let confirms = ConfirmCenter()
        confirms.prodDelaySeconds = 0
        let model = MonitoringModel(
            session: session,
            profile: profile(name: name, uri: uri, readOnly: readOnly),
            toasts: toasts,
            confirms: confirms
        )
        return Harness(model: model, session: session, toasts: toasts, confirms: confirms)
    }

    /// Polls `condition` on the main actor until it holds or the budget runs out.
    @MainActor
    static func wait(
        _ label: String,
        seconds: Double = 30,
        until condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        throw SelfTestFailure("timed out after \(Int(seconds)) s waiting for \(label)")
    }

    /// Polls the model on the MON-2 cadence until `condition` holds. Used where the condition
    /// depends on fresh server data rather than on state the model already has.
    @MainActor
    static func pollUntil(
        _ label: String,
        model: MonitoringModel,
        seconds: Double = 25,
        until condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            await model.poll()
            if condition() { return }
            try? await Task.sleep(nanoseconds: UInt64(MonitoringPolling.minimumInterval * 1_000_000_000))
        }
        throw SelfTestFailure("timed out after \(Int(seconds)) s waiting for \(label)")
    }

    /// Answers the next destructive dialog with `outcome`, asserting it is a kill dialog first.
    @MainActor
    static func autoConfirm(
        _ confirms: ConfirmCenter,
        expectTitlePrefix: String,
        outcome: ConfirmOutcome = .confirm
    ) -> Task<Bool, Never> {
        Task { @MainActor in
            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline {
                if let request = confirms.current {
                    guard request.title.hasPrefix(expectTitlePrefix), request.style == .destructive
                    else { return false }
                    confirms.resolve(outcome)
                    return true
                }
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
            return false
        }
    }

    // MARK: - Slow operation generator

    /// A deliberately slow, read-only operation on the seeded data, run from its own connection.
    ///
    /// A `$where` predicate that busy-waits 5 ms per document over 1.2 M documents cannot finish
    /// inside a test, always shows up in `$currentOp` as `query` on `shop.orders`, and dies
    /// cleanly when `killOp` interrupts it.
    @MainActor
    final class SlowOperation {

        let session: MongoSession
        private var task: Task<Void, Never>?
        private(set) var finishedError: KalakiError?
        private(set) var finished = false
        /// The opid the test identified as this generator's, so teardown can kill it. A `$where`
        /// scan outlives the client socket, so leaving one behind would burn a core on the
        /// shared dev server until the next reseed.
        var observedOpid: Int?

        init() {
            session = MongoSession(
                target: target(
                    uri: DevServers.standalone(database: DevServers.Seeded.shop),
                    name: "monitoring-load",
                    appName: Self.appName
                )
            )
        }

        /// App name asked for on the connection. MongoKitten 7.9 does not put it in the
        /// handshake, so `$currentOp` reports no `appName` for Kalaki's own connections — the
        /// rows below are therefore matched on namespace and operation instead. (Handed off:
        /// `MongoTarget.applicationName` never reaches the server.)
        static let appName = "Kalaki monitoring slow op"

        /// The `$currentOp` shape this operation always takes on the seeded server.
        static let namespace = "\(DevServers.Seeded.shop).\(DevServers.Seeded.ordersCollection)"
        static let operationKind = "query"

        /// Matches the row this generator produces, ignoring every unrelated server thread.
        static func matches(_ row: MonitoringOpRow) -> Bool {
            row.namespace == namespace && row.operation == operationKind && row.type == "op"
        }

        func start() async throws {
            try await session.connect()
            task = Task { [session] in
                let spec = QuerySpec(
                    db: DevServers.Seeded.shop,
                    coll: DevServers.Seeded.ordersCollection,
                    filter: [
                        "$where": "function () { var t = Date.now(); while (Date.now() - t < 5) {} return false; }"
                    ],
                    limit: 1
                )
                do {
                    _ = try await session.runQuery(spec)
                } catch let error as KalakiError {
                    await MainActor.run { self.finishedError = error }
                } catch {
                    await MainActor.run { self.finishedError = MongoErrorClassifier.classify(error) }
                }
                await MainActor.run { self.finished = true }
            }
        }

        func stop() async {
            if let observedOpid {
                let cleaner = MongoSession(
                    target: target(uri: DevServers.standalone, name: "monitoring-cleanup")
                )
                try? await cleaner.connect()
                try? await cleaner.killOp(observedOpid)
                await cleaner.disconnect()
            }
            task?.cancel()
            task = nil
            await session.disconnect()
        }

        /// The one row this generator added, told apart from any `$where` scan that was already
        /// running when the case started.
        static func newRow(in rows: [MonitoringOpRow], excluding existing: Set<Int>) -> MonitoringOpRow? {
            rows.first { matches($0) && !existing.contains($0.opid) }
        }
    }

    // MARK: - Cases

    static var cases: [SelfTestCase] {
        infoCases + chartCases + opsCases + energyCases + permissionCases
    }

    // MARK: MON-1 — server info card

    private static var infoCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "info-card-reads-live-standalone") {
                let harness = try await makeHarness()
                defer { Task { await harness.tearDown() } }

                harness.model.start()
                try await wait("server info") { harness.model.info != nil }

                let info = try expectUnwrap(harness.model.info, "serverInfo")
                try expectEqual(info.topology, .standalone, "topology of the dev server")
                try expect(!info.version.isEmpty, "buildInfo returned an empty version")
                try expect(
                    info.version.first.map { $0.isNumber } == true,
                    "version '\(info.version)' does not start with a digit"
                )
                try await wait("uptime from serverStatus") { (harness.model.info?.uptimeSeconds ?? 0) > 0 }
                let uptime = try expectUnwrap(harness.model.info?.uptimeSeconds, "uptime")
                try expect(uptime > 0, "uptime was \(uptime)")
                try expect(
                    !MonitoringFormat.uptime(uptime).isEmpty,
                    "humanised uptime was empty for \(uptime) s"
                )
                // `hello` only reports a `hosts` array for replica-set members, so the card falls
                // back to the connection's own hosts on a standalone server.
                let displayedHosts = harness.model.viewState.hostsFallback
                try expect(
                    !info.hosts.isEmpty || !displayedHosts.isEmpty,
                    "neither hello nor the profile URI produced a host to display"
                )
                try expect(
                    displayedHosts.contains("27017"),
                    "the host fallback '\(displayedHosts)' does not name the dev server port"
                )
            },

            SelfTestCase.mainActor(area: area, name: "info-card-reads-replica-set-members") {
                let harness = try await makeHarness(uri: DevServers.replicaSet, name: "monitoring-rs0")
                defer { Task { await harness.tearDown() } }

                harness.model.start()
                try await wait("replica-set info") { harness.model.info != nil }

                let info = try expectUnwrap(harness.model.info, "serverInfo")
                try expectEqual(info.topology, .replicaSet, "topology of rs0")
                try expectEqual(info.setName, "rs0", "set name")
                try expect(info.members.count >= 3, "expected 3 members, got \(info.members.count)")
                let primaries = info.members.filter { $0.state.uppercased() == "PRIMARY" }
                try expectEqual(primaries.count, 1, "PRIMARY members")
                for member in info.members {
                    try expect(!member.state.isEmpty, "member \(member.host) has no state")
                    try expect(!member.host.isEmpty, "a member came back without a host")
                }
            },
        ]
    }

    // MARK: MON-2 — live charts

    private static var chartCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "charts-sample-live-serverstatus") {
                let harness = try await makeHarness()
                defer { Task { await harness.tearDown() } }

                // Two polls are the minimum: rates are deltas of monotonic counters.
                await harness.model.poll()
                try expect(harness.model.series.isEmpty, "a single poll produced a rate out of nothing")
                try await Task.sleep(nanoseconds: 300_000_000)
                await harness.model.poll()

                let sample = try expectUnwrap(harness.model.series.latest, "first derived sample")
                try expect(sample.intervalSeconds > 0, "interval was \(sample.intervalSeconds)")
                try expect(sample.connectionsCurrent >= 1, "connections.current was \(sample.connectionsCurrent)")
                try expect(sample.memoryResidentMB > 0, "mem.resident was \(sample.memoryResidentMB)")

                // Cross-check the gauges against a fresh serverStatus, the same way a reader
                // would check them against `db.serverStatus()` in mongosh.
                let direct = try await harness.session.serverStatus()
                let drift = abs(Double(direct.memoryResidentMB) - sample.memoryResidentMB)
                try expect(drift < 200, "mem.resident drifted \(drift) MB between two reads")
                try expect(direct.connectionsAvailable > 0, "connections.available was not reported")
            },

            SelfTestCase.mainActor(area: area, name: "charts-move-under-load") {
                let harness = try await makeHarness()
                defer { Task { await harness.tearDown() } }

                // A second connection hammers the server with real queries while the tab polls.
                let loadSession = MongoSession(
                    target: target(uri: DevServers.standalone, name: "monitoring-load-gen")
                )
                try await loadSession.connect()
                let load = Task {
                    while !Task.isCancelled {
                        _ = try? await loadSession.countDocuments(
                            db: DevServers.Seeded.shop,
                            coll: "customers",
                            filter: ["status": "active"],
                            timeoutMS: 5_000
                        )
                    }
                }
                defer {
                    load.cancel()
                    Task { await loadSession.disconnect() }
                }

                await harness.model.poll()
                try await Task.sleep(nanoseconds: 1_500_000_000)
                await harness.model.poll()
                try await Task.sleep(nanoseconds: 1_500_000_000)
                await harness.model.poll()

                let peak = harness.model.series.values(
                    MonitoringMetric.operations.lines[0]
                ).max() ?? 0
                try expect(peak > 0, "opcounters never moved under load (peak \(peak) ops/s)")
                let latest = try expectUnwrap(harness.model.series.latest, "sample under load")
                try expect(
                    latest.networkInKBPerSecond > 0,
                    "network.bytesIn did not move under load"
                )
                try expect(
                    !MonitoringMetric.operations.headline(latest).isEmpty,
                    "the operations card produced no headline"
                )
            },

            SelfTestCase.mainActor(area: area, name: "charts-ring-buffer-holds-five-minutes") {
                var series = MonitoringSeries()
                let start = Date(timeIntervalSince1970: 1_800_000_000)
                for index in 0..<400 {
                    series.append(
                        MonitoringSample(
                            sampledAt: start.addingTimeInterval(Double(index) * 2),
                            intervalSeconds: 2,
                            operationsPerSecond: Double(index),
                            insertsPerSecond: 0, queriesPerSecond: 0, updatesPerSecond: 0,
                            deletesPerSecond: 0, getMoresPerSecond: 0, commandsPerSecond: 0,
                            connectionsCurrent: 1, connectionsAvailable: 1,
                            memoryResidentMB: 1, memoryVirtualMB: 1,
                            networkInKBPerSecond: 0, networkOutKBPerSecond: 0
                        )
                    )
                }
                try expect(series.count <= MonitoringSeries.capacity, "ring buffer grew to \(series.count)")
                try expect(
                    series.windowSeconds <= MonitoringSeries.retentionSeconds,
                    "ring buffer held \(series.windowSeconds) s, over the 300 s window"
                )
                try expectEqual(series.latest?.operationsPerSecond, 399, "newest sample kept")
            },
        ]
    }

    // MARK: MON-3 — current operations and Kill Operation

    private static var opsCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "ops-table-lists-a-live-slow-operation") {
                let harness = try await makeHarness()
                let slow = SlowOperation()
                defer {
                    Task {
                        await slow.stop()
                        await harness.tearDown()
                    }
                }
                harness.model.onlyActiveOverOneSecond = true
                await harness.model.poll()
                let existing = Set(harness.model.opRows.filter(SlowOperation.matches).map(\.opid))
                try await slow.start()

                try await pollUntil("the slow $where scan to appear in currentOp", model: harness.model) {
                    slow.finished
                        || SlowOperation.newRow(in: harness.model.filteredOps, excluding: existing) != nil
                }
                try expect(
                    !slow.finished,
                    "the slow operation ended before it could be observed: "
                        + (slow.finishedError?.localizedDescription ?? "no error")
                )

                let row = try expectUnwrap(
                    SlowOperation.newRow(in: harness.model.filteredOps, excluding: existing),
                    "the slow operation's row"
                )
                slow.observedOpid = row.opid
                try expectEqual(row.type, "op", "currentOp type")
                try expectEqual(row.operation, "query", "currentOp op")
                try expect(row.opid > 0, "opid was \(row.opid)")
                try expect(row.liveSeconds(now: Date()) > 1, "running seconds were \(row.runningSeconds)")
                try expect(row.isActive, "the row did not classify as active")
                try expect(row.client?.isEmpty == false, "no client address on the row")
                try expect(row.origin != "server thread", "the row lost its client attribution")
                try expect(row.summary.contains("orders"), "summary '\(row.summary)' lost the namespace")
                try expect(
                    row.detail(now: Date()).contains("opid \(row.opid)"),
                    "the tooltip lost the opid"
                )

                // MON-3 filter field and the "only active > 1 s" toggle, on live rows.
                harness.model.opsFilter = "shop.orders"
                try expect(
                    harness.model.filteredOps.contains { $0.opid == row.opid },
                    "namespace filter dropped the matching row"
                )
                harness.model.opsFilter = "no-such-namespace"
                try expect(harness.model.filteredOps.isEmpty, "a non-matching filter kept rows")
                harness.model.opsFilter = ""

                harness.model.onlyActiveOverOneSecond = false
                let unfiltered = harness.model.filteredOps.count
                harness.model.onlyActiveOverOneSecond = true
                try expect(
                    harness.model.filteredOps.count <= unfiltered,
                    "the active-only toggle widened the list"
                )
            },

            SelfTestCase.mainActor(area: area, name: "kill-operation-terminates-the-client") {
                let harness = try await makeHarness()
                let slow = SlowOperation()
                defer {
                    Task {
                        await slow.stop()
                        await harness.tearDown()
                    }
                }
                await harness.model.poll()
                let existing = Set(harness.model.opRows.filter(SlowOperation.matches).map(\.opid))
                try await slow.start()

                try await pollUntil("the slow operation to appear", model: harness.model) {
                    slow.finished
                        || SlowOperation.newRow(in: harness.model.opRows, excluding: existing) != nil
                }
                try expect(
                    !slow.finished,
                    "the slow operation ended before it could be killed: "
                        + (slow.finishedError?.localizedDescription ?? "no error")
                )
                let row = try expectUnwrap(
                    SlowOperation.newRow(in: harness.model.opRows, excluding: existing),
                    "the slow operation's row"
                )
                slow.observedOpid = row.opid
                try expect(harness.model.killBlockedReason(row) == nil, "kill was blocked on a writable profile")

                let answered = autoConfirm(harness.confirms, expectTitlePrefix: "Kill operation \(row.opid)")
                harness.model.kill(row)
                try expect(await answered.value, "the STATE-4 destructive dialog never appeared")

                // The client running the operation must see the interrupt (MON-3 acceptance).
                try await wait("the killed client to fail", seconds: 25) { slow.finished }
                let failure = try expectUnwrap(slow.finishedError, "the killed query's error")
                let text = failure.localizedDescription.lowercased()
                try expect(
                    text.contains("interrupt") || text.contains("killed") || text.contains("operation was"),
                    "killed client reported '\(failure.localizedDescription)' instead of an interrupt"
                )

                // And the row disappears on the next poll.
                try await pollUntil("the row to disappear", model: harness.model) {
                    !harness.model.opRows.contains { $0.opid == row.opid }
                }
                try expect(
                    harness.toasts.toasts.contains { $0.message.contains("Killed operation") },
                    "no success toast after the kill; got \(harness.toasts.toasts.map(\.message))"
                )
            },

            SelfTestCase.mainActor(area: area, name: "read-only-profile-blocks-kill") {
                let harness = try await makeHarness(name: "monitoring-readonly", readOnly: true)
                defer { Task { await harness.tearDown() } }

                await harness.model.poll()
                let row = MonitoringOpRow(
                    CurrentOperation(
                        opid: 1,
                        type: "op",
                        namespace: "shop.orders",
                        operation: "query",
                        runningSeconds: 9,
                        client: "127.0.0.1:1"
                    ),
                    sampledAt: Date()
                )
                let reason = try expectUnwrap(
                    harness.model.killBlockedReason(row),
                    "read-only profiles must block Kill Operation"
                )
                try expect(reason.lowercased().contains("read-only"), "unhelpful tooltip: \(reason)")

                // The UI gate is belt; the service layer is braces (CONN-8).
                do {
                    try await harness.session.killOp(row.opid)
                    throw SelfTestFailure("killOp succeeded on a read-only session")
                } catch let error as KalakiError {
                    guard case .readOnlyProfile = error else {
                        throw SelfTestFailure("expected .readOnlyProfile, got \(error)")
                    }
                }
            },
        ]
    }

    // MARK: MON-2 energy rule — the poll loop stops when the tab is not visible

    private static var energyCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "poll-stops-when-the-tab-is-hidden") {
                let harness = try await makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                model.start()
                try await wait("the first poll") { model.pollCount >= 2 }
                try expect(model.isPollLoopRunning, "the loop is not running while visible and key")
                try expect(model.shouldPoll, "shouldPoll was false while visible and key")

                model.setTabVisible(false)
                try expect(!model.isPollLoopRunning, "hiding the tab left the loop running")
                try expectEqual(model.pauseReason, .tabHidden, "pause reason while hidden")
                let frozen = model.pollCount
                try await Task.sleep(nanoseconds: 5_000_000_000)
                try expectEqual(model.pollCount, frozen, "the hidden tab kept polling")

                model.setTabVisible(true)
                try await wait("polling to resume") { model.pollCount > frozen }
                try expect(model.pauseReason == nil, "pause reason lingered after the tab came back")

                // The window losing key stops it for the same reason.
                model.setWindowActive(false)
                try expect(!model.isPollLoopRunning, "an inactive window kept polling")
                try expectEqual(model.pauseReason, .windowInactive, "pause reason while not key")
                model.setWindowActive(true)
            },

            SelfTestCase.mainActor(area: area, name: "pause-button-stops-and-resumes-polling") {
                let harness = try await makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                model.start()
                try await wait("the first poll") { model.pollCount >= 1 }

                model.togglePause()
                try expect(model.isPaused, "togglePause did not pause")
                try expect(!model.isPollLoopRunning, "pause left the loop running")
                try expectEqual(model.pauseReason, .paused, "pause reason")
                let frozen = model.pollCount
                try await Task.sleep(nanoseconds: 4_500_000_000)
                try expectEqual(model.pollCount, frozen, "a paused tab kept polling")

                // The buffer survives the pause — the charts hold their last five minutes.
                let held = model.series.count
                model.togglePause()
                try await wait("polling to resume") { model.pollCount > frozen }
                try expect(model.series.count >= held, "resuming discarded the ring buffer")
                try expect(model.pollInterval >= 2, "poll interval \(model.pollInterval) breaks the 2 s floor")
            },
        ]
    }

    // MARK: STATE-3 — permission-denied panels against a restricted user

    private static var permissionCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "restricted-user-gets-permission-panels") {
                let harness = try await makeHarness(
                    uri: DevServers.authReader,
                    name: "monitoring-reader"
                )
                defer { Task { await harness.tearDown() } }

                harness.model.start()
                try await wait("the first poll to fail") { harness.model.chartsError != nil }
                await harness.model.poll()

                let chartsError = try expectUnwrap(harness.model.chartsError, "serverStatus error")
                guard case .permissionDenied = chartsError else {
                    throw SelfTestFailure("expected .permissionDenied for serverStatus, got \(chartsError)")
                }
                try expect(harness.model.chartsPhase.isPermissionDenied, "charts phase is not a permission panel")

                let opsError = try expectUnwrap(harness.model.opsError, "$currentOp error")
                guard case .permissionDenied = opsError else {
                    throw SelfTestFailure("expected .permissionDenied for $currentOp, got \(opsError)")
                }
                try expect(harness.model.opsPhase.isPermissionDenied, "ops phase is not a permission panel")

                // The rest of the tab still works: hello/buildInfo are allowed to this user.
                try await wait("the info card to load anyway") { harness.model.info != nil }
                let info = try expectUnwrap(harness.model.info, "serverInfo for the restricted user")
                try expect(!info.version.isEmpty, "the info card lost its version")
                try expect(
                    MonitoringPermissionPanel.Kind.charts.message.contains("clusterMonitor"),
                    "the charts panel does not name the required role"
                )
                try expect(
                    MonitoringPermissionPanel.Kind.currentOperations.message.contains("inprog"),
                    "the operations panel does not name the required privilege"
                )
            },
        ]
    }
}
