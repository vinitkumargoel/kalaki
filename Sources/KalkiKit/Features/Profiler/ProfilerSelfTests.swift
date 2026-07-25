import Foundation
import MongoKitten

/// End-to-end self-tests for the Profiler tab, run against the live dev server through the real
/// view model.
///
///     swift run Kalki --selftest profiler
///
/// Registration: the integrator adds `+ ProfilerSelfTests.cases` to `Registry.selfTests`.
///
/// **Every case that switches the profiler on does it in a scratch database and puts the setting
/// back.** Profiling level is server state that outlives the process, and `slowms`/`sampleRate`
/// are server-*wide*, so nothing here touches either of those two: the recording cases use level 2
/// on `kalki_test_profiler`, which records only that database and disappears with it. `shop` is
/// never profiled and never written to.
enum ProfilerSelfTests {

    static let area = "profiler"

    /// Scratch database for every case that records. Never `shop`.
    static let scratchDatabase = DevServers.scratchDatabase(forTask: "profiler")
    static let scratchCollection = "orders"
    /// A database that does not exist, for the "profiling never enabled" empty state.
    static let missingDatabase = DevServers.scratchDatabase(forTask: "profiler_absent")

    /// Documents seeded into the scratch collection. Big enough that a collection scan is
    /// unambiguously wasteful (3 000 examined for 5 returned), small enough to insert in one go.
    static let seedCount = 3_000

    // MARK: - Harness

    static func profile(
        name: String = "profiler-selftest",
        uri: String = DevServers.standalone,
        environment: ConnectionEnvironment = .dev,
        readOnly: Bool = false
    ) -> ConnectionProfile {
        var profile = ConnectionProfile(name: name, environment: environment, uriString: uri)
        profile.isReadOnly = readOnly
        profile.advanced.connectTimeoutMS = 8_000
        profile.advanced.socketTimeoutMS = 60_000
        return profile
    }

    @MainActor
    struct Harness {
        let model: ProfilerModel
        let session: MongoSession
        let toasts: ToastCenter
        let confirms: ConfirmCenter
        let database: String

        /// Puts the server back exactly as it was found: profiling off, scratch database gone.
        func tearDown(dropDatabase: Bool = true) async {
            model.stop()
            if !model.profile.isReadOnly {
                // A profiler left switched on is the one piece of state this suite must never
                // leave behind, so a failed restore is announced rather than discarded — the run
                // is already over, but whoever reads the log needs to know the server is dirty.
                do {
                    _ = try await session.setProfilingLevel(db: database, level: .off)
                } catch {
                    print("SELFTEST profiler: could not restore profiling on \(database) — \(error)")
                }
                if dropDatabase {
                    do {
                        try await session.dropDatabase(name: database)
                    } catch {
                        print("SELFTEST profiler: could not drop \(database) — \(error)")
                    }
                }
            }
            await session.disconnect()
        }
    }

    @MainActor
    static func makeHarness(
        database: String = scratchDatabase,
        profile seed: ConnectionProfile? = nil
    ) -> Harness {
        let profile = seed ?? Self.profile()
        let session = MongoSession(profile: profile, secret: nil)
        let toasts = ToastCenter()
        toasts.autoDismissSeconds = 3_600
        let confirms = ConfirmCenter()
        confirms.prodDelaySeconds = 0
        let model = ProfilerModel(
            session: session,
            profile: profile,
            target: TabTarget(connectionID: profile.id, database: database),
            database: database,
            toasts: toasts,
            confirms: confirms,
            indexHints: IndexHintCache()
        )
        return Harness(
            model: model,
            session: session,
            toasts: toasts,
            confirms: confirms,
            database: database
        )
    }

    /// Drops and re-seeds the scratch collection with an unindexed `tier` field.
    static func seedScratch(_ session: MongoSession, database: String = scratchDatabase) async throws {
        // Both are best-effort: the scratch database usually does not exist yet, and "it was not
        // there" is the state this wants anyway. A real failure surfaces on the create below.
        _ = try? await session.setProfilingLevel(db: database, level: .off)
        try? await session.dropDatabase(name: database)
        try await session.createCollection(db: database, name: scratchCollection)
        let documents: [BSONDocument] = (0 ..< seedCount).map { index in
            [
                "tier": index % 600 == 0 ? "gold" : "bronze",
                "n": index,
                "placedAt": Date(timeIntervalSince1970: 1_700_000_000 + Double(index)),
            ]
        }
        _ = try await session.insert(db: database, coll: scratchCollection, documents: documents)
    }

    /// The deliberately unindexed query the recording cases profile.
    static func slowQuery(database: String = scratchDatabase) -> QuerySpec {
        QuerySpec(
            db: database,
            coll: scratchCollection,
            filter: ["tier": "gold", "n": ["$gt": 10] as BSONDocument],
            sort: ["placedAt": -1],
            limit: 5
        )
    }

    /// Waits for `condition`, polling on the main actor. Returns `false` on timeout.
    @MainActor
    static func poll(
        timeoutSeconds: Double = 5,
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        return condition()
    }

    /// The group the recording cases are about: the unindexed find on the scratch collection.
    @MainActor
    static func scanGroup(in model: ProfilerModel) throws -> ProfilerGroup {
        let namespace = model.database + "." + scratchCollection
        let group = model.groups.first {
            $0.shape.namespace == namespace && $0.shape.command == "find"
        }
        return try expectUnwrap(
            group,
            "no find shape on \(namespace) in \(model.groups.map(\.shape.text))"
        )
    }

    // MARK: - Cases

    static var cases: [SelfTestCase] {
        statusCases + recordingCases + safetyCases + stateCases
    }

    // MARK: Status and switching

    private static var statusCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "reads-the-live-profiling-status") {
                let harness = makeHarness()
                do {
                    try await seedScratch(harness.session)
                    harness.model.refresh()
                    await harness.model.awaitLoad()

                    try expectEqual(harness.model.phase, .loaded, "phase after the first read")
                    let status = try expectUnwrap(harness.model.status, "profiling status")
                    try expectEqual(status.database, scratchDatabase, "status database")
                    try expectEqual(status.level, .off, "a fresh database profiles nothing")
                    try expectEqual(harness.model.originalLevel, .off, "recorded original level")
                    try expect(
                        status.slowMS > 0,
                        "slowms must come from the server, got \(status.slowMS)"
                    )
                    try expect(
                        harness.model.slowMSText == String(status.slowMS),
                        "the threshold field must seed from the live value, got \(harness.model.slowMSText)"
                    )
                    try expectEqual(status.summary, "Off", "summary of a disabled profiler")
                    await harness.tearDown()
                } catch {
                    await harness.tearDown()
                    throw error
                }
            },

            SelfTestCase.mainActor(area: area, name: "enabling-and-restoring-the-level-round-trips") {
                let harness = makeHarness()
                do {
                    try await seedScratch(harness.session)
                    harness.model.refresh()
                    await harness.model.awaitLoad()

                    // Level 2 asks first, even off production — it is the expensive one.
                    harness.model.requestLevel(.all)
                    try expect(
                        await poll { harness.confirms.current != nil },
                        "turning on full profiling must ask before it writes"
                    )
                    harness.confirms.resolve(.confirm)
                    try expect(
                        await poll { harness.model.status?.level == .all },
                        "the profiler did not switch on: \(String(describing: harness.model.status?.level))"
                    )

                    let live = try await harness.session.profilingStatus(db: scratchDatabase)
                    try expectEqual(live.level, .all, "the server's own view of the level")
                    try expect(harness.model.canRestoreOriginalLevel, "restore must be offered")

                    harness.model.restoreOriginalLevel()
                    try expect(
                        await poll { harness.model.status?.level == .off },
                        "restore did not put the level back"
                    )
                    let restored = try await harness.session.profilingStatus(db: scratchDatabase)
                    try expectEqual(restored.level, .off, "the server's level after restore")
                    await harness.tearDown()
                } catch {
                    await harness.tearDown()
                    throw error
                }
            },
        ]
    }

    // MARK: Recording (the point of the feature)

    private static var recordingCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(
                area: area,
                name: "an-unindexed-query-is-recorded-and-flagged-as-a-missing-index"
            ) {
                let harness = makeHarness()
                do {
                    try await seedScratch(harness.session)
                    try await harness.session.setProfilingLevel(db: scratchDatabase, level: .all)
                    _ = try await harness.session.runQuery(slowQuery())

                    harness.model.refresh()
                    await harness.model.awaitLoad()

                    try expect(harness.model.hasEntries, "system.profile recorded nothing")
                    let group = try scanGroup(in: harness.model)

                    try expect(
                        group.efficiency.docsExamined >= Int64(seedCount),
                        "a scan must examine the whole collection, got \(group.efficiency.docsExamined)"
                    )
                    try expect(group.efficiency.isCollectionScan, "keysExamined must be 0 for a scan")
                    try expectEqual(group.planSummaryText, "COLLSCAN", "plan summary")
                    try expectEqual(group.efficiency.verdict, .severe, "efficiency verdict")
                    try expectEqual(
                        harness.model.insight(for: group),
                        .missingIndex,
                        "insight for an unindexed scan"
                    )

                    // The advice: equality on tier, then the sort, then the range.
                    let suggestion = try expectUnwrap(
                        harness.model.suggestion(for: group),
                        "suggested index"
                    )
                    try expectEqual(suggestion.keys.map(\.field), ["tier", "placedAt", "n"], "key order")
                    try expectEqual(suggestion.keys.map(\.direction), [1, -1, 1], "key directions")
                    try expect(
                        suggestion.mongoshText.hasPrefix("db.orders.createIndex("),
                        "createIndex text: \(suggestion.mongoshText)"
                    )
                    try expect(
                        harness.model.flaggedCount > 0,
                        "the header must count at least one shape worth fixing"
                    )
                    await harness.tearDown()
                } catch {
                    await harness.tearDown()
                    throw error
                }
            },

            SelfTestCase.mainActor(area: area, name: "identical-queries-collapse-into-one-shape") {
                let harness = makeHarness()
                do {
                    try await seedScratch(harness.session)
                    try await harness.session.setProfilingLevel(db: scratchDatabase, level: .all)

                    // Same shape, different values: one row with a count of four, not four rows.
                    for tier in ["gold", "silver", "bronze", "platinum"] {
                        var query = slowQuery()
                        query.filter = ["tier": tier, "n": ["$gt": 10] as BSONDocument]
                        _ = try await harness.session.runQuery(query)
                    }

                    harness.model.refresh()
                    await harness.model.awaitLoad()

                    let group = try scanGroup(in: harness.model)
                    try expectEqual(group.count, 4, "runs folded into the shape")
                    try expect(
                        group.shape.text.contains("tier: ?"),
                        "values must be removed from the shape: \(group.shape.text)"
                    )
                    try expect(
                        group.shape.text.contains("sort { placedAt: -1 }"),
                        "the sort belongs in the shape: \(group.shape.text)"
                    )
                    try expect(
                        group.docsExamined >= Int64(seedCount) * 4,
                        "the group must sum the work of every run, got \(group.docsExamined)"
                    )

                    // The ungrouped view keeps them apart, and every row still has its own id.
                    harness.model.isGrouped = false
                    let rows = harness.model.rows.filter { $0.shape.command == "find" }
                    try expect(rows.count >= 4, "ungrouped rows: \(rows.count)")
                    try expectEqual(
                        Set(rows.map(\.id)).count,
                        rows.count,
                        "every ungrouped row needs a distinct identity"
                    )
                    await harness.tearDown()
                } catch {
                    await harness.tearDown()
                    throw error
                }
            },

            SelfTestCase.mainActor(
                area: area,
                name: "an-index-turns-the-flag-off-and-withdraws-the-suggestion"
            ) {
                let harness = makeHarness()
                do {
                    try await seedScratch(harness.session)
                    var options = CreateIndexOptions()
                    options.name = "tier_1_placedAt_-1"
                    try await harness.session.createIndex(
                        db: scratchDatabase,
                        coll: scratchCollection,
                        keys: ["tier": 1, "placedAt": -1],
                        options: options
                    )
                    try await harness.session.setProfilingLevel(db: scratchDatabase, level: .all)
                    _ = try await harness.session.runQuery(slowQuery())

                    harness.model.refresh()
                    await harness.model.awaitLoad()

                    let group = try scanGroup(in: harness.model)
                    try expect(
                        group.efficiency.keysExamined > 0,
                        "the query should now use the index: plan \(group.planSummaryText)"
                    )
                    try expect(
                        !group.planSummaryText.uppercased().contains("COLLSCAN"),
                        "still scanning: \(group.planSummaryText)"
                    )
                    let insight = harness.model.insight(for: group)
                    try expect(
                        insight == .healthy || insight == .slow,
                        "an indexed query must not be flagged, got \(insight.label)"
                    )
                    try expectEqual(
                        harness.model.suggestion(for: group),
                        nil,
                        "no index should be suggested for a query that already uses one"
                    )
                    await harness.tearDown()
                } catch {
                    await harness.tearDown()
                    throw error
                }
            },
        ]
    }

    // MARK: Safety (CONN-8, STATE-4)

    private static var safetyCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "read-only-profile-cannot-switch-the-profiler-on") {
                let profile = profile(name: "profiler-read-only", readOnly: true)
                let harness = makeHarness(profile: profile)
                do {
                    harness.model.refresh()
                    await harness.model.awaitLoad()

                    try expect(!harness.model.canChangeLevel, "a read-only profile must not switch it on")
                    let reason = try expectUnwrap(
                        harness.model.levelChangeBlockedReason,
                        "blocked reason"
                    )
                    try expect(
                        reason.contains("read-only"),
                        "the tooltip must say why: \(reason)"
                    )

                    harness.model.requestLevel(.all)
                    try expectEqual(harness.confirms.current, nil, "a blocked control must not open a dialog")
                    try expect(
                        harness.model.status?.level != .all,
                        "the level changed on a read-only connection"
                    )

                    // The service layer refuses it too, not just the UI.
                    do {
                        try await harness.session.setProfilingLevel(db: scratchDatabase, level: .all)
                        throw SelfTestFailure("setProfilingLevel succeeded on a read-only profile")
                    } catch let error as KalkiError {
                        try expectEqual(error, .readOnlyProfile, "service-layer refusal")
                    }
                    await harness.tearDown()
                } catch {
                    await harness.tearDown()
                    throw error
                }
            },

            SelfTestCase.mainActor(area: area, name: "prod-profile-gets-the-destructive-confirm-and-can-cancel") {
                let profile = profile(name: "profiler-prod", environment: .prod)
                let harness = makeHarness(profile: profile)
                do {
                    try await seedScratch(harness.session)
                    harness.model.refresh()
                    await harness.model.awaitLoad()

                    // Even "slow only" asks on production — the PRD's extra beat (STATE-4).
                    harness.model.requestLevel(.slow)
                    try expect(
                        await poll { harness.confirms.current != nil },
                        "enabling the profiler on a PROD connection must confirm first"
                    )
                    let request = try expectUnwrap(harness.confirms.current, "confirm request")
                    try expect(request.prodWeight, "the dialog must carry the PROD strip and delay")
                    try expect(
                        request.message.contains("production"),
                        "the copy must name the risk: \(request.message)"
                    )
                    try expect(
                        request.confirmEnabled(typed: "", prodUnlocked: false) == false,
                        "a PROD dialog must stay locked until its beat has passed"
                    )

                    harness.confirms.resolve(.cancel)
                    try expect(
                        await poll { !harness.model.isChangingLevel },
                        "the model stayed busy after a cancelled dialog"
                    )
                    let live = try await harness.session.profilingStatus(db: scratchDatabase)
                    try expectEqual(live.level, .off, "cancelling must leave the server untouched")
                    await harness.tearDown()
                } catch {
                    await harness.tearDown()
                    throw error
                }
            },

            SelfTestCase.mainActor(area: area, name: "auto-refresh-cannot-poll-faster-than-two-seconds") {
                let harness = makeHarness()
                do {
                    try expectEqual(
                        harness.model.refreshIntervalSeconds,
                        2,
                        "the PRD's polling floor"
                    )
                    harness.model.setAutoRefresh(true)
                    try expect(harness.model.isAutoRefreshing, "auto-refresh did not arm")
                    harness.model.setAutoRefresh(false)
                    try expect(!harness.model.isAutoRefreshing, "auto-refresh did not disarm")
                    harness.model.stop()
                    await harness.tearDown(dropDatabase: false)
                } catch {
                    await harness.tearDown(dropDatabase: false)
                    throw error
                }
            },
        ]
    }

    // MARK: States (STATE-1, STATE-3)

    private static var stateCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "database-without-a-profile-collection-is-an-empty-state") {
                let harness = makeHarness(database: missingDatabase)
                do {
                    harness.model.refresh()
                    await harness.model.awaitLoad()

                    try expectEqual(harness.model.phase, .loaded, "a missing system.profile is not a failure")
                    try expect(!harness.model.hasEntries, "there is nothing to show")
                    try expect(harness.model.isProfilingOff, "profiling should read as off")
                    try expect(
                        harness.model.emptyStateTitle.contains("Profiling is off"),
                        "empty-state title: \(harness.model.emptyStateTitle)"
                    )
                    try expect(
                        harness.model.emptyStateMessage.contains("system.profile"),
                        "the empty state must explain how to turn it on: \(harness.model.emptyStateMessage)"
                    )
                    await harness.tearDown(dropDatabase: false)
                } catch {
                    await harness.tearDown(dropDatabase: false)
                    throw error
                }
            },

            SelfTestCase.mainActor(area: area, name: "unreachable-server-classifies-as-network") {
                let profile = profile(name: "profiler-refused", uri: DevServers.refused)
                let harness = makeHarness(profile: profile)
                harness.model.refresh()
                await harness.model.awaitLoad()
                harness.model.stop()
                await harness.session.disconnect()

                let message = try expectUnwrap(harness.model.phase.failureText, "failure text")
                try expect(
                    message.contains("unreachable") || message.contains("Server unreachable"),
                    "a refused port must classify as a network failure, got: \(message)"
                )
            },

            SelfTestCase.mainActor(area: area, name: "module-refuses-to-register-under-a-foreign-tab-kind") {
                // The profiler is database-scoped. Registering it under a collection-scoped kind
                // would silently replace that module's content, so it is refused.
                let before = TabContentRegistry.isRegistered(.documents)
                try expect(
                    ProfilerModule.install(as: .documents) == false,
                    "a collection-scoped kind must be refused"
                )
                try expectEqual(
                    TabContentRegistry.isRegistered(.documents),
                    before,
                    "the refused install must not have touched the registry"
                )
            },
        ]
    }
}
