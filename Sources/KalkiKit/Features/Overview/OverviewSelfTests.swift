import Foundation
import MongoKitten

/// End-to-end self-tests for the database-overview tab (design 2f, DBOV-1…6, CTX-9).
///
///     swift run Kalki --selftest overview
///
/// Registration: the integrator adds `+ OverviewSelfTests.cases` to `Registry.selfTests`.
///
/// Everything here drives the real ``DatabaseOverviewModel`` against the live dev server. The
/// read-only half runs against the seeded `shop` database and cross-checks the header totals
/// against the server's own `dbStats`; the mutating half works exclusively in
/// ``scratchDatabase``, which it drops on the way out.
enum OverviewSelfTests {

    static let area = "overview"

    /// Scratch database for the mutating cases — never `shop`/`analytics`/`logs`.
    static let scratchDatabase = "kalki_test_t18"

    static var cases: [SelfTestCase] {
        readCases + sortCases + createCases + destructiveCases + cloneCases + readOnlyCases
    }

    // MARK: - Harness

    static func target(uri: String = DevServers.standalone, readOnly: Bool = false) -> MongoTarget {
        MongoTarget(
            name: readOnly ? "overview-selftest-ro" : "overview-selftest",
            uri: uri,
            isReadOnly: readOnly,
            defaultDatabase: "admin",
            connectTimeoutMS: 8_000,
            socketTimeoutMS: 60_000,
            applicationName: "Kalki selftest",
            maximumReconnectAttempts: 0
        )
    }

    @MainActor
    static func profile(readOnly: Bool = false, production: Bool = false) -> ConnectionProfile {
        var profile = ConnectionProfile(
            name: readOnly ? "overview-ro" : "overview-dev",
            environment: production ? .prod : .dev,
            uriString: DevServers.standalone
        )
        profile.isReadOnly = readOnly
        return profile
    }

    /// A model wired to its own toast/confirm centres, so assertions cannot be polluted by the
    /// app's shared ones.
    @MainActor
    struct Harness {
        let model: DatabaseOverviewModel
        let session: MongoSession
        let toasts: ToastCenter
        let confirms: ConfirmCenter

        func tearDown() async {
            model.stop()
            await session.disconnect()
        }
    }

    @MainActor
    static func makeHarness(
        database: String,
        readOnly: Bool = false,
        production: Bool = false
    ) async throws -> Harness {
        let session = MongoSession(target: target(readOnly: readOnly))
        try await session.connect()
        let toasts = ToastCenter()
        toasts.autoDismissSeconds = 3_600
        let confirms = ConfirmCenter()
        confirms.prodDelaySeconds = 0
        let model = DatabaseOverviewModel(
            database: database,
            session: session,
            profile: profile(readOnly: readOnly, production: production),
            toasts: toasts,
            confirms: confirms
        )
        return Harness(model: model, session: session, toasts: toasts, confirms: confirms)
    }

    /// Polls a main-actor condition until it holds or the budget expires.
    @MainActor
    static func wait(
        _ label: String,
        seconds: Double = 60,
        until condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        throw SelfTestFailure("timed out after \(Int(seconds)) s waiting for \(label)")
    }

    @MainActor
    static func loaded(_ harness: Harness, seconds: Double = 60) async throws {
        harness.model.load(firstLoad: true)
        try await wait("\(harness.model.database) stats", seconds: seconds) {
            harness.model.phase == .loaded || harness.model.errorMessage != nil
        }
        if let error = harness.model.errorMessage {
            throw SelfTestFailure("loading \(harness.model.database) failed: \(error)")
        }
    }

    // MARK: - Raw server cross-check

    /// Runs `dbStats` through MongoKitten directly, so the overview's totals can be compared with
    /// the number `mongosh db.stats()` prints (acceptance criterion for DBOV-1).
    static func dbStats(database: String) async throws -> BSONDocument {
        let db = try await MongoDatabase.connect(to: DevServers.standalone(database: database))
        do {
            let connection = try await db.pool.next(for: .basic)
            let reply = try await connection.execute(
                ["dbStats": 1],
                namespace: db.commandNamespace,
                sessionId: connection.implicitSessionId
            )
            let document = try reply.getDocument()
            await HarnessProbe.disconnect(db)
            return document
        } catch {
            await HarnessProbe.disconnect(db)
            throw error
        }
    }

    /// Inserts `count` tiny documents into `collection` in batches, so a 100 k fixture stays
    /// inside the server's per-command limits.
    static func seed(
        session: MongoSession,
        database: String,
        collection: String,
        count: Int,
        batch: Int = 10_000
    ) async throws {
        var inserted = 0
        while inserted < count {
            let size = min(batch, count - inserted)
            let documents = (0 ..< size).map { offset -> BSONDocument in
                ["i": inserted + offset, "tag": "t18"]
            }
            _ = try await session.insert(db: database, coll: collection, documents: documents)
            inserted += size
        }
    }

    /// Reads back `listCollections` options for one collection, which is how the create-collection
    /// cases prove the server really applied what the sheet asked for.
    static func serverOptions(
        session: MongoSession,
        database: String,
        collection: String
    ) async throws -> BSONDocument {
        let infos = try await session.listCollections(db: database)
        guard let info = infos.first(where: { $0.name == collection }) else {
            throw SelfTestFailure("collection \(database).\(collection) was not created")
        }
        return info.options
    }

    // MARK: - Read cases (DBOV-1/2/3)

    private static var readCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "loads-live-shop-stats") {
                let harness = try await makeHarness(database: DevServers.Seeded.shop)
                defer { Task { await harness.tearDown() } }
                try await loaded(harness)

                let model = harness.model
                try expect(!model.collections.isEmpty, "shop should list collections")
                try expect(
                    model.collections.contains { $0.name == DevServers.Seeded.ordersCollection },
                    "shop should contain orders"
                )
                try expect(model.totals.viewCount >= 1, "shop is seeded with at least one view")
                try expect(
                    model.totals.documentCount >= Int64(DevServers.Seeded.ordersMinimumCount),
                    "totals should cover the seeded 1.2 M orders, got \(model.totals.documentCount)"
                )
                try expect(
                    model.summaryText.contains("collections") && model.summaryText.contains("docs"),
                    "DBOV-1 summary should read like the design: \(model.summaryText)"
                )
                // DBOV-2's staleness stamp now lives in the toolbar beside ⟳ rather than in a
                // strip of its own with a duplicate `refresh` link (visual.html §5).
                try expect(
                    model.stalenessText.hasPrefix("refreshed "),
                    "DBOV-2 staleness stamp missing: \(model.stalenessText)"
                )
                try expect(model.refreshedAt != nil, "refreshedAt must be set after a load")
            },

            SelfTestCase.mainActor(area: area, name: "totals-match-dbstats") {
                let harness = try await makeHarness(database: DevServers.Seeded.shop)
                defer { Task { await harness.tearDown() } }
                try await loaded(harness)

                let stats = try await dbStats(database: DevServers.Seeded.shop)
                let objects = try expectUnwrap(stats.int64(atPath: "objects"), "dbStats.objects")
                let dataSize = try expectUnwrap(stats.int64(atPath: "dataSize"), "dbStats.dataSize")
                let indexSize = try expectUnwrap(stats.int64(atPath: "indexSize"), "dbStats.indexSize")
                let collections = try expectUnwrap(stats.int64(atPath: "collections"), "dbStats.collections")
                let views = try expectUnwrap(stats.int64(atPath: "views"), "dbStats.views")

                let totals = harness.model.totals
                try expectEqual(Int64(totals.collectionCount), collections, "collection count vs dbStats")
                try expectEqual(Int64(totals.viewCount), views, "view count vs dbStats")
                try expectEqual(totals.documentCount, objects, "document total vs dbStats.objects")
                try expectEqual(totals.dataSize, dataSize, "data size vs dbStats.dataSize")
                try expectEqual(totals.indexSize, indexSize, "index size vs dbStats.indexSize")

                // The table footer (visual.html §5) is the only place the exact document total
                // appears, so it has to quote the same live number the rows were summed from —
                // not a rounding of it.
                try expect(
                    totals.footerTotalsText.hasPrefix("\(GroupedCount.text(objects)) docs"),
                    "footer totals must quote the exact live count: \(totals.footerTotalsText)"
                )
                try expect(
                    totals.footerCountText.hasPrefix("\(collections) collection"),
                    "footer count must match dbStats.collections: \(totals.footerCountText)"
                )
                try expect(
                    views == 0 || totals.footerCountText.contains("\(views) view"),
                    "footer count must name the views: \(totals.footerCountText)"
                )
            },

            SelfTestCase.mainActor(area: area, name: "refresh-keeps-rows-and-restamps") {
                let harness = try await makeHarness(database: DevServers.Seeded.shop)
                defer { Task { await harness.tearDown() } }
                try await loaded(harness)

                let firstStamp = try expectUnwrap(harness.model.refreshedAt, "refreshedAt")
                let rowsBefore = harness.model.collections.map(\.name)

                harness.model.refresh()
                try expect(
                    harness.model.phase == .refreshing,
                    "a manual refresh must not fall back to the first-load skeleton"
                )
                try expect(
                    harness.model.collections.map(\.name) == rowsBefore,
                    "rows must stay on screen while refreshing (DBOV-2)"
                )
                try await wait("refresh to finish") { harness.model.phase == .loaded }
                let secondStamp = try expectUnwrap(harness.model.refreshedAt, "refreshedAt after refresh")
                try expect(secondStamp > firstStamp, "refresh must restamp the staleness row")
            },

            SelfTestCase.mainActor(area: area, name: "empty-database-state") {
                let harness = try await makeHarness(database: "kalki_test_t18_absent")
                defer { Task { await harness.tearDown() } }
                try await loaded(harness)

                try expect(harness.model.collections.isEmpty, "a database with no collections lists none")
                try expect(harness.model.isEmptyDatabase, "DBOV-6 empty state should be active")
                try expectEqual(harness.model.totals.collectionCount, 0, "collection count")
            },

            SelfTestCase.mainActor(area: area, name: "views-report-no-stats") {
                let harness = try await makeHarness(database: DevServers.Seeded.shop)
                defer { Task { await harness.tearDown() } }
                try await loaded(harness)

                let view = try expectUnwrap(
                    harness.model.collections.first(where: \.isView),
                    "shop should contain a view"
                )
                try expect(view.stats == nil, "views carry no $collStats numbers")
                for column in OverviewColumn.allCases where column.isNumeric {
                    try expectEqual(
                        column.text(for: view),
                        OverviewFormat.unavailable,
                        "\(column.rawValue) for a view"
                    )
                }
            },

            SelfTestCase.mainActor(area: area, name: "status-line-feeds-the-shell") {
                let harness = try await makeHarness(database: DevServers.Seeded.shop)
                defer { Task { await harness.tearDown() } }
                try await loaded(harness)

                let status = try expectUnwrap(harness.model.tabStatusText, "tabStatusText")
                try expect(
                    status.hasPrefix(DevServers.Seeded.shop) && status.contains("docs"),
                    "SHELL-3 status line should describe the database: \(status)"
                )
                try expect(
                    harness.model.supportedTabActions().contains(.refresh),
                    "the overview tab services the toolbar ⟳ / ⌘R"
                )
            },
        ]
    }

    // MARK: - Sorting (DBOV-3)

    private static var sortCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "sort-every-column-live") {
                let harness = try await makeHarness(database: DevServers.Seeded.shop)
                defer { Task { await harness.tearDown() } }
                try await loaded(harness)
                let model = harness.model

                try expectEqual(model.sort.column, .name, "default sort column")
                try expect(model.sort.ascending, "design 2f opens on name ▲")

                for column in OverviewColumn.allCases {
                    model.sort = OverviewSort(column: column, ascending: true)
                    try assertOrdered(model.collections, column: column, ascending: true)
                    model.sort = OverviewSort(column: column, ascending: false)
                    try assertOrdered(model.collections, column: column, ascending: false)
                    try expectEqual(
                        model.collections.count,
                        model.totals.collectionCount + model.totals.viewCount,
                        "sorting must not drop rows"
                    )
                }
            },
        ]
    }

    /// Checks a sorted table: names use the same localised comparison the model does, numeric
    /// columns are monotonic, and rows without statistics sit at the bottom.
    static func assertOrdered(
        _ rows: [CollectionInfo],
        column: OverviewColumn,
        ascending: Bool
    ) throws {
        if column == .name {
            for pair in zip(rows, rows.dropFirst()) {
                let order = pair.0.name.localizedStandardCompare(pair.1.name)
                let ok = ascending ? order != .orderedDescending : order != .orderedAscending
                try expect(ok, "name sort broken at \(pair.0.name) → \(pair.1.name)")
            }
            return
        }
        let values = rows.map { column.value(for: $0) }
        var seenNil = false
        for value in values {
            if value == nil { seenNil = true } else if seenNil {
                throw SelfTestFailure("rows without statistics must sort to the bottom of \(column.rawValue)")
            }
        }
        let numbers = values.compactMap { $0 }
        for pair in zip(numbers, numbers.dropFirst()) {
            let ok = ascending ? pair.0 <= pair.1 : pair.0 >= pair.1
            try expect(ok, "\(column.rawValue) sort broken at \(pair.0) → \(pair.1)")
        }
    }

    // MARK: - Create (DBOV-4)

    private static var createCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "create-capped-collection") {
                let harness = try await makeHarness(database: scratchDatabase)
                defer { Task { await harness.tearDown() } }
                try? await harness.session.dropCollection(db: scratchDatabase, coll: "capped_events")
                try await loaded(harness)

                var draft = CreateCollectionDraft()
                draft.name = "capped_events"
                draft.capped = true
                draft.cappedSizeMB = "8"
                draft.cappedMaxDocuments = "500"

                harness.model.createCollection(name: draft.trimmedName, options: draft.options())
                try await wait("capped collection to appear") {
                    harness.model.collections.contains { $0.name == "capped_events" }
                }

                let options = try await serverOptions(
                    session: harness.session,
                    database: scratchDatabase,
                    collection: "capped_events"
                )
                try expectEqual(options.bool(atPath: "capped"), true, "server-side capped flag")
                try expectEqual(options.int64(atPath: "size"), 8 * 1_048_576, "server-side capped size")
                try expectEqual(options.int64(atPath: "max"), 500, "server-side capped max")
                try expect(
                    harness.toasts.toasts.contains { $0.tone == .success },
                    "creating a collection posts a success toast"
                )

                try await harness.session.dropCollection(db: scratchDatabase, coll: "capped_events")
            },

            SelfTestCase.mainActor(area: area, name: "create-time-series-collection") {
                let harness = try await makeHarness(database: scratchDatabase)
                defer { Task { await harness.tearDown() } }
                try? await harness.session.dropCollection(db: scratchDatabase, coll: "ts_metrics")
                try await loaded(harness)

                var draft = CreateCollectionDraft()
                draft.name = "ts_metrics"
                draft.timeSeries = true
                draft.timeField = "ts"
                draft.metaField = "sensor"
                draft.granularity = .minutes

                harness.model.createCollection(name: draft.trimmedName, options: draft.options())
                try await wait("time-series collection to appear") {
                    harness.model.collections.contains { $0.name == "ts_metrics" }
                }

                let options = try await serverOptions(
                    session: harness.session,
                    database: scratchDatabase,
                    collection: "ts_metrics"
                )
                try expectEqual(options.string(atPath: "timeseries.timeField"), "ts", "timeField")
                try expectEqual(options.string(atPath: "timeseries.metaField"), "sensor", "metaField")
                try expectEqual(options.string(atPath: "timeseries.granularity"), "minutes", "granularity")

                let info = try expectUnwrap(
                    harness.model.collection(named: "ts_metrics"),
                    "ts_metrics row"
                )
                try expectEqual(info.kind, .timeseries, "the table marks it as a time-series collection")

                try await harness.session.dropCollection(db: scratchDatabase, coll: "ts_metrics")
            },

            SelfTestCase.mainActor(area: area, name: "create-with-validator-and-collation") {
                let harness = try await makeHarness(database: scratchDatabase)
                defer { Task { await harness.tearDown() } }
                try? await harness.session.dropCollection(db: scratchDatabase, coll: "validated_people")
                try await loaded(harness)

                var draft = CreateCollectionDraft()
                draft.name = "validated_people"
                draft.addsValidator = true
                draft.validatorText = """
                { $jsonSchema: { bsonType: "object", required: ["name"],
                  properties: { name: { bsonType: "string" } } } }
                """
                draft.validationLevel = "strict"
                draft.validationAction = "error"
                draft.caseInsensitive = true

                harness.model.createCollection(name: draft.trimmedName, options: draft.options())
                try await wait("validated collection to appear") {
                    harness.model.collections.contains { $0.name == "validated_people" }
                }

                let options = try await serverOptions(
                    session: harness.session,
                    database: scratchDatabase,
                    collection: "validated_people"
                )
                try expect(options["validator"] != nil, "the server stored the validator")
                try expectEqual(options.string(atPath: "validationLevel"), "strict", "validationLevel")
                try expectEqual(options.string(atPath: "validationAction"), "error", "validationAction")
                try expectEqual(options.string(atPath: "collation.locale"), "en", "collation locale")
                try expectEqual(options.int64(atPath: "collation.strength"), 2, "case-insensitive strength")

                // The validator is live: a document without `name` must be rejected.
                var rejected = false
                do {
                    _ = try await harness.session.insert(
                        db: scratchDatabase,
                        coll: "validated_people",
                        documents: [["age": 3]]
                    )
                } catch {
                    rejected = true
                }
                try expect(rejected, "the seeded validator should reject a document without name")

                try await harness.session.dropCollection(db: scratchDatabase, coll: "validated_people")
            },

            SelfTestCase.mainActor(area: area, name: "rename-round-trip") {
                let harness = try await makeHarness(database: scratchDatabase)
                defer { Task { await harness.tearDown() } }
                try? await harness.session.dropCollection(db: scratchDatabase, coll: "rename_source")
                try? await harness.session.dropCollection(db: scratchDatabase, coll: "rename_target")
                try await harness.session.createCollection(db: scratchDatabase, name: "rename_source")
                try await loaded(harness)

                let info = try expectUnwrap(harness.model.collection(named: "rename_source"), "source row")
                harness.model.rename(info, to: "rename_target")
                try await wait("rename to land") {
                    harness.model.collections.contains { $0.name == "rename_target" }
                }
                try expect(
                    !harness.model.collections.contains { $0.name == "rename_source" },
                    "the old name must be gone after a rename"
                )
                try await harness.session.dropCollection(db: scratchDatabase, coll: "rename_target")
            },
        ]
    }

    // MARK: - Destructive (DBOV-5, STATE-4)

    private static var destructiveCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "drop-large-collection-demands-typed-name") {
                let harness = try await makeHarness(database: scratchDatabase)
                defer { Task { await harness.tearDown() } }
                let name = "drop_big"
                try? await harness.session.dropCollection(db: scratchDatabase, coll: name)
                try await harness.session.createCollection(db: scratchDatabase, name: name)
                try await seed(
                    session: harness.session,
                    database: scratchDatabase,
                    collection: name,
                    count: Int(DatabaseOverviewModel.typeToConfirmThreshold) + 1
                )
                try await loaded(harness)

                let info = try expectUnwrap(harness.model.collection(named: name), "\(name) row")
                try expect(
                    (info.stats?.documentCount ?? 0) > DatabaseOverviewModel.typeToConfirmThreshold,
                    "fixture should exceed the type-to-confirm threshold"
                )

                harness.model.drop(info)
                try await wait("drop confirmation") { harness.confirms.current != nil }
                let request = try expectUnwrap(harness.confirms.current, "confirm request")
                try expectEqual(request.typeToConfirm, name, "STATE-4 type-to-confirm string")
                try expect(
                    !request.confirmEnabled(typed: "", prodUnlocked: true),
                    "the confirm button must stay disabled until the name is typed"
                )
                try expect(
                    request.confirmEnabled(typed: name, prodUnlocked: true),
                    "typing the exact name must enable the confirm button"
                )
                try expect(
                    request.countText?.contains("document") == true,
                    "the dialog must show the live document count, got \(request.countText ?? "nil")"
                )

                harness.confirms.resolve(.confirm)
                try await wait("collection to disappear") {
                    !harness.model.collections.contains { $0.name == name }
                }
            },

            SelfTestCase.mainActor(area: area, name: "drop-small-collection-is-standard-confirm") {
                let harness = try await makeHarness(database: scratchDatabase)
                defer { Task { await harness.tearDown() } }
                let name = "drop_small"
                try? await harness.session.dropCollection(db: scratchDatabase, coll: name)
                try await harness.session.createCollection(db: scratchDatabase, name: name)
                try await seed(
                    session: harness.session,
                    database: scratchDatabase,
                    collection: name,
                    count: 25
                )
                try await loaded(harness)

                let info = try expectUnwrap(harness.model.collection(named: name), "\(name) row")
                harness.model.drop(info)
                try await wait("drop confirmation") { harness.confirms.current != nil }
                let request = try expectUnwrap(harness.confirms.current, "confirm request")
                try expect(request.typeToConfirm == nil, "a 25-document collection needs no typed name")
                try expect(
                    request.confirmEnabled(typed: "", prodUnlocked: true),
                    "a standard destructive confirm enables immediately"
                )

                harness.confirms.resolve(.confirm)
                try await wait("collection to disappear") {
                    !harness.model.collections.contains { $0.name == name }
                }
            },

            SelfTestCase.mainActor(area: area, name: "prod-profile-adds-confirmation-weight") {
                let harness = try await makeHarness(database: scratchDatabase, production: true)
                defer { Task { await harness.tearDown() } }
                let name = "drop_prod"
                try? await harness.session.dropCollection(db: scratchDatabase, coll: name)
                try await harness.session.createCollection(db: scratchDatabase, name: name)
                try await loaded(harness)

                let info = try expectUnwrap(harness.model.collection(named: name), "\(name) row")
                harness.model.drop(info)
                try await wait("drop confirmation") { harness.confirms.current != nil }
                let request = try expectUnwrap(harness.confirms.current, "confirm request")
                try expect(request.prodWeight, "a prod profile must add the PROD banner + beat")
                try expect(
                    !request.confirmEnabled(typed: "", prodUnlocked: false),
                    "the PROD beat must gate the confirm button"
                )
                harness.confirms.resolve(.cancel)
                try await wait("cancel to settle") { harness.confirms.current == nil }
                try expect(
                    harness.model.collections.contains { $0.name == name },
                    "cancelling must leave the collection alone"
                )
                try await harness.session.dropCollection(db: scratchDatabase, coll: name)
            },

            SelfTestCase.mainActor(area: area, name: "delete-all-documents-reports-live-count") {
                let harness = try await makeHarness(database: scratchDatabase)
                defer { Task { await harness.tearDown() } }
                let name = "empty_me"
                try? await harness.session.dropCollection(db: scratchDatabase, coll: name)
                try await harness.session.createCollection(db: scratchDatabase, name: name)
                try await seed(session: harness.session, database: scratchDatabase, collection: name, count: 40)
                try await loaded(harness)

                let info = try expectUnwrap(harness.model.collection(named: name), "\(name) row")
                harness.model.deleteAllDocuments(info)
                try await wait("delete confirmation") { harness.confirms.current != nil }
                let request = try expectUnwrap(harness.confirms.current, "confirm request")
                try expectEqual(request.countText, "40 documents will be deleted", "live count line")
                harness.confirms.resolve(.confirm)

                try await wait("documents to go") {
                    harness.model.collection(named: name)?.stats?.documentCount == 0
                }
                try await harness.session.dropCollection(db: scratchDatabase, coll: name)
            },
        ]
    }

    // MARK: - Clone (DBOV-5)

    private static var cloneCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "clone-100k-reports-progress-and-matching-counts") {
                let harness = try await makeHarness(database: scratchDatabase)
                defer { Task { await harness.tearDown() } }
                let source = "clone_source"
                let destination = "clone_target"
                try? await harness.session.dropCollection(db: scratchDatabase, coll: source)
                try? await harness.session.dropCollection(db: scratchDatabase, coll: destination)
                try await harness.session.createCollection(db: scratchDatabase, name: source)
                try await seed(
                    session: harness.session,
                    database: scratchDatabase,
                    collection: source,
                    count: 100_000
                )
                try await loaded(harness)

                let info = try expectUnwrap(harness.model.collection(named: source), "source row")
                try expectEqual(info.stats?.documentCount, 100_000, "seeded source count")

                harness.model.clone(info, to: destination)
                let operation = try expectUnwrap(harness.model.operation, "progress strip")
                try expectEqual(operation.total, 100_000, "determinate progress total (doc count basis)")
                try expectEqual(operation.completed, 0, "progress starts at zero")
                try expect(operation.fraction == 0, "fraction should be determinate from the start")

                try await wait("clone to finish", seconds: 180) {
                    harness.model.operation == nil
                        && harness.model.collections.contains { $0.name == destination }
                }

                let copied = try await harness.session.countDocuments(
                    db: scratchDatabase,
                    coll: destination,
                    filter: nil,
                    timeoutMS: 20_000
                )
                try expectEqual(copied.value, 100_000, "cloned document count")
                try expect(
                    harness.toasts.toasts.contains { $0.tone == .success && $0.message.contains("Cloned") },
                    "a successful clone reports a success toast"
                )

                try await harness.session.dropCollection(db: scratchDatabase, coll: source)
                try await harness.session.dropCollection(db: scratchDatabase, coll: destination)
            },

            SelfTestCase(area: area, name: "clone-progress-callback-is-live") {
                let session = MongoSession(target: target())
                try await session.connect()
                defer { Task { await session.disconnect() } }
                let source = "progress_source"
                let destination = "progress_target"
                try? await session.dropCollection(db: scratchDatabase, coll: source)
                try? await session.dropCollection(db: scratchDatabase, coll: destination)
                try await session.createCollection(db: scratchDatabase, name: source)
                try await seed(
                    session: session,
                    database: scratchDatabase,
                    collection: source,
                    count: 20_000
                )

                let recorder = OverviewProgressRecorder()
                try await session.cloneCollection(db: scratchDatabase, coll: source, toName: destination) { copied in
                    recorder.record(copied)
                }
                let observed = recorder.values
                try expect(!observed.isEmpty, "the clone must report progress from the server")
                try expectEqual(observed.last, 20_000, "the final progress report is the real copied count")

                try await session.dropCollection(db: scratchDatabase, coll: source)
                try await session.dropCollection(db: scratchDatabase, coll: destination)
            },

            SelfTestCase.mainActor(area: area, name: "scratch-database-is-dropped") {
                let session = MongoSession(target: target())
                try await session.connect()
                try await session.dropDatabase(name: scratchDatabase)
                let databases = try await session.listDatabases()
                try expect(
                    !databases.contains { $0.name == scratchDatabase },
                    "the scratch database must not survive the run"
                )
                await session.disconnect()
            },
        ]
    }

    // MARK: - Read-only (CONN-8)

    private static var readOnlyCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "read-only-blocks-mutations") {
                let harness = try await makeHarness(database: scratchDatabase, readOnly: true)
                defer { Task { await harness.tearDown() } }
                try await loaded(harness)

                try expect(harness.model.isReadOnly, "the model must know the profile is read-only")
                try expect(
                    harness.model.mutationHelp("Rename this collection") == DatabaseOverviewModel.readOnlyHelp,
                    "every mutating control must explain why it is disabled"
                )

                harness.model.createCollection(name: "should_not_exist", options: CreateCollectionOptions())
                try await wait("read-only refusal") {
                    harness.toasts.toasts.contains { $0.tone == .error }
                }
                let message = try expectUnwrap(
                    harness.toasts.toasts.first(where: { $0.tone == .error })?.message,
                    "error toast"
                )
                try expect(
                    message.lowercased().contains("read-only"),
                    "the service layer must refuse the write: \(message)"
                )

                let infos = try await harness.session.listCollections(db: scratchDatabase)
                try expect(
                    !infos.contains { $0.name == "should_not_exist" },
                    "nothing may be created through a read-only profile"
                )
            },
        ]
    }
}

/// Thread-safe recorder for the clone progress callback, which the driver invokes off the main
/// actor.
final class OverviewProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Int64] = []

    func record(_ value: Int64) {
        lock.lock()
        storage.append(value)
        lock.unlock()
    }

    var values: [Int64] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}
