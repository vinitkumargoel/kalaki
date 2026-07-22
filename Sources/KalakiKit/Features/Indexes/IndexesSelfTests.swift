import Foundation
import MongoKitten

/// End-to-end self-tests for the Indexes tab, run against the live dev server through the real
/// view models.
///
///     swift run Kalaki --selftest indexes
///
/// Registration: the integrator adds `+ IndexesSelfTests.cases` to `Registry.selfTests`.
///
/// Read-only cases work against the seeded `shop.orders`; every mutating case works in
/// `kalaki_test_t22`, which is dropped at the end of each case. `shop` is never modified.
enum IndexesSelfTests {

    static let area = "indexes"

    /// Scratch database for every create/drop/hide case. Never `shop`.
    static let scratchDatabase = DevServers.scratchDatabase(forTask: "t22")

    // MARK: - Harness

    static func profile(
        name: String = "t22-indexes",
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

    /// A model wired to isolated toast/confirm centres, so a case can answer its own dialogs.
    @MainActor
    struct Harness {
        let model: IndexesModel
        let session: MongoSession
        let toasts: ToastCenter
        let confirms: ConfirmCenter

        func tearDown() async {
            model.cancelAll()
            await session.disconnect()
        }
    }

    @MainActor
    static func makeHarness(
        database: String,
        collection: String,
        profile seed: ConnectionProfile? = nil
    ) -> Harness {
        let profile = seed ?? Self.profile()
        let session = MongoSession(profile: profile, secret: nil)
        let toasts = ToastCenter()
        toasts.autoDismissSeconds = 3_600
        let confirms = ConfirmCenter()
        confirms.prodDelaySeconds = 0
        let model = IndexesModel(
            session: session,
            profile: profile,
            database: database,
            collection: collection,
            toasts: toasts,
            confirms: confirms
        )
        return Harness(model: model, session: session, toasts: toasts, confirms: confirms)
    }

    /// Polls a main-actor condition until it holds or the budget runs out.
    @MainActor
    static func wait(
        _ label: String,
        seconds: Double = 45,
        until condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        throw SelfTestFailure("timed out after \(Int(seconds)) s waiting for \(label)")
    }

    /// Loads through the model and waits for a terminal phase.
    @MainActor
    static func loadAndWait(_ model: IndexesModel) async throws {
        model.load()
        try await wait("indexes to load") {
            switch model.phase {
            case .loaded, .onlyDefaultIndex, .failed: return true
            case .idle, .loading: return false
            }
        }
    }

    /// Builds a scratch collection with `documents`, dropping anything left over first.
    static func prepareScratch(
        _ session: MongoSession,
        collection: String,
        documents: [BSONDocument]
    ) async throws {
        try? await session.dropCollection(db: scratchDatabase, coll: collection)
        try await session.createCollection(db: scratchDatabase, name: collection)
        if !documents.isEmpty {
            _ = try await session.insert(db: scratchDatabase, coll: collection, documents: documents)
        }
    }

    static func dropScratch(_ session: MongoSession) async {
        try? await session.dropDatabase(name: scratchDatabase)
    }

    /// The live server's own view of an index, used to prove a round trip rather than trusting
    /// the model's cache.
    static func serverIndex(
        _ session: MongoSession,
        database: String,
        collection: String,
        name: String
    ) async throws -> IndexInfo? {
        try await session.listIndexes(db: database, coll: collection).first { $0.name == name }
    }

    /// Builds a harness, runs `body`, then tears the connection down **before the next case
    /// starts** — deferred cleanup in a detached task would race the next case's scratch setup.
    static func scratchCase(
        _ name: String,
        database: String = scratchDatabase,
        collection: String,
        profile seed: ConnectionProfile? = nil,
        dropsScratch: Bool = true,
        body: @escaping @MainActor (Harness) async throws -> Void
    ) -> SelfTestCase {
        SelfTestCase.mainActor(area: area, name: name) {
            let harness = makeHarness(database: database, collection: collection, profile: seed)
            do {
                try await body(harness)
            } catch {
                if dropsScratch { await dropScratch(harness.session) }
                await harness.tearDown()
                throw error
            }
            if dropsScratch { await dropScratch(harness.session) }
            await harness.tearDown()
        }
    }

    // MARK: - Cases

    static var cases: [SelfTestCase] {
        [
            liveTable,
            usageCountsRise,
            unusedDetection,
            createCompound,
            uniqueDuplicateIsVerbatim,
            ttlRoundTrip,
            partialAndCollationRoundTrip,
            hideUnhide,
            dropAndIDProtection,
            readOnlyBlocksEverything,
            onlyDefaultIndexState,
            unreachableServerState,
            createSheetValidation,
        ]
    }

    // MARK: IDX-1 · live table

    static var liveTable: SelfTestCase {
        scratchCase(
            "live-table-shop-orders",
            database: DevServers.Seeded.shop,
            collection: "orders",
            dropsScratch: false
        ) { harness in
            try await loadAndWait(harness.model)

            let model = harness.model
            try expectEqual(model.phase, .loaded, "phase")
            try expect(model.indexes.count >= 6, "expected the 6 seeded indexes, got \(model.indexes.count)")
            try expectEqual(model.indexes.first?.name, "_id_", "the _id index must sort first")

            let compound = try expectUnwrap(
                model.indexes.first { $0.name == "status_1_placedAt_-1" },
                "status_1_placedAt_-1"
            )
            try expectEqual(IndexPresentation.keySpec(compound), "status ↑ · placedAt ↓", "key spec")
            try expectEqual(IndexKind.of(compound), .compound, "kind")

            let unique = try expectUnwrap(
                model.indexes.first { $0.name == "orderNumber_1" },
                "orderNumber_1"
            )
            try expect(unique.isUnique, "orderNumber_1 is seeded unique")
            try expect(
                IndexPresentation.chips(for: unique).contains { $0.label == "UNIQUE" },
                "UNIQUE chip missing"
            )

            let identifier = try expectUnwrap(model.indexes.first, "_id_ row")
            try expect(model.isProtected(identifier), "_id_ must be protected")
            try expect(
                model.mutationBlockedReason(for: identifier) != nil,
                "_id_ drop/hide must be disabled with a reason"
            )

            try expect(
                model.indexes.allSatisfy { $0.sizeBytes != nil },
                "$collStats did not report a size for every index"
            )
            try expect(
                model.indexes.allSatisfy { $0.usageCount != nil },
                "$indexStats usage was not merged into every row"
            )
            try expect(model.summaryText.hasPrefix("6 indexes · "), "footer summary: \(model.summaryText)")
            try expect(model.tabStatusText == model.summaryText, "tab status text must mirror the footer")
            try expect(model.canMutate, "a writable dev profile must be able to mutate")
        }
    }

    // MARK: IDX-1 · $indexStats moves

    static var usageCountsRise: SelfTestCase {
        scratchCase(
            "usage-counts-rise-after-a-query",
            database: DevServers.Seeded.shop,
            collection: "orders",
            dropsScratch: false
        ) { harness in
            try await loadAndWait(harness.model)

            let before = try expectUnwrap(
                harness.model.indexes.first { $0.name == "status_1_placedAt_-1" }?.usageCount,
                "usage before"
            )

            // A query the planner can only serve with status_1_placedAt_-1.
            _ = try await harness.session.runQuery(
                QuerySpec(
                    db: DevServers.Seeded.shop,
                    coll: "orders",
                    filter: ["status": "paid"],
                    sort: ["placedAt": -1],
                    limit: 1
                )
            )

            harness.model.refresh()
            try await wait("usage count to rise above \(before)") {
                (harness.model.indexes.first { $0.name == "status_1_placedAt_-1" }?.usageCount ?? 0) > before
            }
        }
    }

    // MARK: IDX-1 · unused index detection

    static var unusedDetection: SelfTestCase {
        scratchCase(
            "unused-index-detection-finds-only-the-seeded-one",
            database: DevServers.Seeded.shop,
            collection: "orders",
            dropsScratch: false
        ) { harness in
            let shop = DevServers.Seeded.shop

            // Exercise every index the seed intends to be used, so what is left is genuinely idle.
            let warmups: [QuerySpec] = [
                QuerySpec(db: shop, coll: "orders", sort: ["placedAt": -1], limit: 1),
                QuerySpec(db: shop, coll: "orders", filter: ["status": "paid"], sort: ["placedAt": -1], limit: 1),
                QuerySpec(db: shop, coll: "orders", filter: ["orderNumber": 100_000], limit: 1),
                QuerySpec(
                    db: shop,
                    coll: "orders",
                    filter: ["customer.email": ["$gt": ""] as BSONDocument],
                    projection: ["customer.email": 1],
                    limit: 1
                ),
            ]
            for query in warmups {
                _ = try await harness.session.runQuery(query)
            }

            try await loadAndWait(harness.model)
            let unused = harness.model.unusedIndexes.map(\.name)
            try expectEqual(unused, ["unused_shipping_coupon"], "unused indexes")

            let flagged = try expectUnwrap(harness.model.unusedIndexes.first, "the unused index")
            try expectEqual(flagged.usageCount, 0, "usage count of the unused index")
            try expect(
                UnusedIndexRule.help(for: flagged).contains("No operation has used this index"),
                "unused tooltip"
            )
            try expect(
                !UnusedIndexRule.isUnused(
                    try expectUnwrap(harness.model.indexes.first { $0.isDefaultIDIndex }, "_id_")
                ),
                "_id_ must never be flagged as unused"
            )
            try expect(harness.model.summaryText.hasSuffix("· 1 unused"), "footer: \(harness.model.summaryText)")
        }
    }

    // MARK: IDX-2 · create

    static var createCompound: SelfTestCase {
        scratchCase("create-compound-index", collection: "orders") { harness in

            try await prepareScratch(
                harness.session,
                collection: "orders",
                documents: (0..<5).map { index in
                    ["status": index.isMultiple(of: 2) ? "paid" : "pending", "placedAt": Date()]
                }
            )
            try await loadAndWait(harness.model)
            try expectEqual(harness.model.phase, .onlyDefaultIndex, "a fresh collection has only _id_")

            harness.model.presentCreate()
            let sheet = try expectUnwrap(harness.model.createModel, "create sheet model")
            sheet.rows = [
                CreateIndexModel.FieldRow(name: "status", descending: false),
                CreateIndexModel.FieldRow(name: "placedAt", descending: true),
            ]
            try expectEqual(sheet.autoName, "status_1_placedAt_-1", "auto-generated name")
            try expect(sheet.canSubmit, "form should validate: \(sheet.validationError ?? "-")")

            let created = await sheet.submit { keys, options in
                try await harness.model.createIndex(keys: keys, options: options)
            }
            try expect(created, "create failed: \(sheet.serverError ?? "unknown")")

            let onServer = try expectUnwrap(
                await serverIndex(
                    harness.session,
                    database: scratchDatabase,
                    collection: "orders",
                    name: "status_1_placedAt_-1"
                ),
                "index on the server"
            )
            try expectEqual(IndexPresentation.keySpec(onServer), "status ↑ · placedAt ↓", "server key spec")
            try expectEqual(harness.model.phase, .loaded, "phase after create")
            try expect(
                harness.toasts.toasts.contains { $0.message.contains("Created index status_1_placedAt_-1") },
                "success toast"
            )
        }
    }

    static var uniqueDuplicateIsVerbatim: SelfTestCase {
        scratchCase("unique-index-on-duplicate-data-shows-the-server-error", collection: "dupes") { harness in

            try await prepareScratch(
                harness.session,
                collection: "dupes",
                documents: [["sku": "SKU-1"], ["sku": "SKU-1"], ["sku": "SKU-2"]]
            )
            try await loadAndWait(harness.model)

            harness.model.presentCreate()
            let sheet = try expectUnwrap(harness.model.createModel, "create sheet model")
            sheet.rows = [CreateIndexModel.FieldRow(name: "sku")]
            sheet.unique = true

            let created = await sheet.submit { keys, options in
                try await harness.model.createIndex(keys: keys, options: options)
            }
            try expect(!created, "creating a unique index over duplicate data must fail")
            let message = try expectUnwrap(sheet.serverError, "server error")
            try expect(
                message.lowercased().contains("duplicate key"),
                "the server's own words were not shown, got: \(message)"
            )
            try expect(
                await serverIndex(
                    harness.session,
                    database: scratchDatabase,
                    collection: "dupes",
                    name: "sku_1"
                ) == nil,
                "no index should exist after the failure"
            )
        }
    }

    static var ttlRoundTrip: SelfTestCase {
        scratchCase("ttl-index-round-trip", collection: "sessions") { harness in

            try await prepareScratch(
                harness.session,
                collection: "sessions",
                documents: (0..<3).map { _ in ["createdAt": Date(), "token": UUID().uuidString] }
            )
            try await loadAndWait(harness.model)

            harness.model.presentCreate()
            let sheet = try expectUnwrap(harness.model.createModel, "create sheet model")
            sheet.loadFieldSuggestions()
            try await wait("field sampling") { !sheet.suggestions.isEmpty }
            try expect(sheet.suggestions.contains("createdAt"), "sampled field names: \(sheet.suggestions)")
            try expect(sheet.dateFields.contains("createdAt"), "createdAt should be detected as a date")

            sheet.rows = [CreateIndexModel.FieldRow(name: "token")]
            try expect(sheet.ttlBlockedReason != nil, "TTL must be blocked on a non-date field")

            sheet.rows = [CreateIndexModel.FieldRow(name: "createdAt")]
            try expect(sheet.ttlAvailable, "TTL should be available: \(sheet.ttlBlockedReason ?? "-")")
            sheet.ttlEnabled = true
            sheet.ttlSecondsText = "3600"

            let created = await sheet.submit { keys, options in
                try await harness.model.createIndex(keys: keys, options: options)
            }
            try expect(created, "create failed: \(sheet.serverError ?? "unknown")")

            let onServer = try expectUnwrap(
                await serverIndex(
                    harness.session,
                    database: scratchDatabase,
                    collection: "sessions",
                    name: "createdAt_1"
                ),
                "TTL index on the server"
            )
            try expectEqual(onServer.expireAfterSeconds, 3_600, "expireAfterSeconds")
            try expect(
                IndexPresentation.chips(for: onServer).contains { $0.label == "TTL 3600s" },
                "TTL chip"
            )
        }
    }

    static var partialAndCollationRoundTrip: SelfTestCase {
        scratchCase("partial-filter-and-collation-round-trip", collection: "accounts") { harness in

            try await prepareScratch(
                harness.session,
                collection: "accounts",
                documents: [
                    ["email": "A@example.com", "state": "active"],
                    ["email": "b@example.com", "state": "closed"],
                ]
            )
            try await loadAndWait(harness.model)

            harness.model.presentCreate()
            let sheet = try expectUnwrap(harness.model.createModel, "create sheet model")
            sheet.rows = [CreateIndexModel.FieldRow(name: "email")]
            sheet.partialEnabled = true
            sheet.partialText = "{ \"state\": \"active\" }"
            sheet.caseInsensitive = true
            // The server rejects sparse together with a partial filter, and so does the sheet.
            sheet.sparse = true
            try expect(
                sheet.validationError?.contains("sparse") == true,
                "partial + sparse must be blocked before the round trip: \(sheet.validationError ?? "-")"
            )
            sheet.sparse = false

            let created = await sheet.submit { keys, options in
                try await harness.model.createIndex(keys: keys, options: options)
            }
            try expect(created, "create failed: \(sheet.serverError ?? "unknown")")

            let onServer = try expectUnwrap(
                await serverIndex(
                    harness.session,
                    database: scratchDatabase,
                    collection: "accounts",
                    name: "email_1"
                ),
                "index on the server"
            )
            let partial = try expectUnwrap(onServer.partialFilterExpression, "partialFilterExpression")
            try expectEqual(partial.string(atPath: "state"), "active", "partial filter round trip")
            let collation = try expectUnwrap(onServer.collation, "collation")
            try expect(IndexPresentation.isCaseInsensitive(collation), "collation should be case-insensitive")

            let labels = IndexPresentation.chips(for: onServer).map(\.label)
            try expect(labels.contains("PARTIAL"), "PARTIAL chip, got \(labels)")
            try expect(labels.contains("CASE-INS"), "CASE-INS chip, got \(labels)")

            // Sparse on its own round-trips too.
            try await harness.session.createIndex(
                db: scratchDatabase,
                coll: "accounts",
                keys: ["state": 1],
                options: {
                    var options = CreateIndexOptions()
                    options.sparse = true
                    return options
                }()
            )
            let sparseIndex = try expectUnwrap(
                await serverIndex(
                    harness.session,
                    database: scratchDatabase,
                    collection: "accounts",
                    name: "state_1"
                ),
                "sparse index on the server"
            )
            try expect(sparseIndex.isSparse, "sparse should round-trip")
            try expect(
                IndexPresentation.chips(for: sparseIndex).contains { $0.label == "SPARSE" },
                "SPARSE chip"
            )

            let command = IndexPresentation.createIndexCommand(collection: "accounts", index: onServer)
            try expect(command.hasPrefix("db.accounts.createIndex("), "mongosh command: \(command)")
            try expect(command.contains("partialFilterExpression"), "mongosh command: \(command)")
        }
    }

    // MARK: IDX-3 · hide / unhide

    static var hideUnhide: SelfTestCase {
        scratchCase("hide-and-unhide-round-trip", collection: "widgets") { harness in

            try await prepareScratch(
                harness.session,
                collection: "widgets",
                documents: [["name": "a"], ["name": "b"]]
            )
            try await harness.session.createIndex(db: scratchDatabase, coll: "widgets", keys: ["name": 1])
            try await loadAndWait(harness.model)

            let index = try expectUnwrap(
                harness.model.indexes.first { $0.name == "name_1" },
                "name_1"
            )
            harness.model.requestHide(index, hidden: true)
            let request = try expectUnwrap(harness.model.hideRequest, "hide confirmation")
            try expect(request.message.contains("query planner"), "the confirm must explain planner impact")
            harness.model.confirmHide()

            try await wait("index to be hidden") {
                harness.model.indexes.first { $0.name == "name_1" }?.isHidden == true
            }
            let hiddenOnServer = try expectUnwrap(
                await serverIndex(harness.session, database: scratchDatabase, collection: "widgets", name: "name_1"),
                "index on the server"
            )
            try expect(hiddenOnServer.isHidden, "the server must report hidden: true")
            try expect(
                IndexPresentation.chips(for: hiddenOnServer).contains { $0.label == "HIDDEN" },
                "HIDDEN chip"
            )

            harness.model.requestHide(hiddenOnServer, hidden: false)
            try expect(harness.model.hideRequest != nil, "unhide confirmation")
            harness.model.confirmHide()
            try await wait("index to be visible again") {
                harness.model.indexes.first { $0.name == "name_1" }?.isHidden == false
            }
        }
    }

    // MARK: IDX-3 · drop

    static var dropAndIDProtection: SelfTestCase {
        scratchCase("drop-index-and-id-protection", collection: "droppable") { harness in

            try await prepareScratch(
                harness.session,
                collection: "droppable",
                documents: [["name": "a"]]
            )
            try await harness.session.createIndex(db: scratchDatabase, coll: "droppable", keys: ["name": 1])
            try await loadAndWait(harness.model)

            let identifier = try expectUnwrap(harness.model.indexes.first { $0.isDefaultIDIndex }, "_id_")
            harness.model.requestDrop(identifier)
            try expect(harness.confirms.current == nil, "_id_ must not even raise a confirmation")

            let index = try expectUnwrap(harness.model.indexes.first { $0.name == "name_1" }, "name_1")
            harness.model.requestDrop(index)
            try await wait("drop confirmation") { harness.confirms.current != nil }
            let confirmation = try expectUnwrap(harness.confirms.current, "confirmation")
            try expectEqual(confirmation.style, .destructive, "drop must use the destructive dialog")
            harness.confirms.resolve(.confirm)

            try await wait("index to disappear") {
                !harness.model.indexes.contains { $0.name == "name_1" }
            }
            try expect(
                await serverIndex(
                    harness.session,
                    database: scratchDatabase,
                    collection: "droppable",
                    name: "name_1"
                ) == nil,
                "the server still has name_1"
            )
            try expectEqual(harness.model.phase, .onlyDefaultIndex, "phase after dropping the last index")
        }
    }

    // MARK: CONN-8 · read-only

    static var readOnlyBlocksEverything: SelfTestCase {
        scratchCase(
            "read-only-profile-blocks-every-mutation",
            database: DevServers.Seeded.shop,
            collection: "orders",
            profile: profile(name: "t22-read-only", readOnly: true),
            dropsScratch: false
        ) { harness in
            try await loadAndWait(harness.model)

            let model = harness.model
            try expect(!model.canMutate, "a read-only profile must not be able to mutate")
            let index = try expectUnwrap(model.indexes.first { !$0.isDefaultIDIndex }, "a droppable index")
            try expectEqual(model.mutationBlockedReason(for: index), model.readOnlyHelp, "blocked reason")

            model.presentCreate()
            try expect(!model.isCreatePresented, "the create sheet must not open on a read-only profile")
            model.requestDrop(index)
            try expect(harness.confirms.current == nil, "drop must not even ask")
            model.requestHide(index, hidden: true)
            try expect(model.hideRequest == nil, "hide must not even ask")

            // The service layer refuses too, so the UI is not the only guard.
            do {
                try await model.createIndex(keys: ["nope": 1], options: CreateIndexOptions())
                throw SelfTestFailure("createIndex should have thrown on a read-only profile")
            } catch let error as KalakiError {
                try expectEqual(error, .readOnlyProfile, "error")
            }
        }
    }

    // MARK: STATE-1 / STATE-3

    static var onlyDefaultIndexState: SelfTestCase {
        scratchCase("only-default-index-empty-state", collection: "bare") { harness in

            try await prepareScratch(harness.session, collection: "bare", documents: [["a": 1]])
            try await loadAndWait(harness.model)

            try expectEqual(harness.model.phase, .onlyDefaultIndex, "phase")
            try expectEqual(harness.model.indexes.count, 1, "index count")
            try expect(harness.model.summaryText.hasPrefix("1 index"), "summary: \(harness.model.summaryText)")
            try expect(harness.model.unusedIndexes.isEmpty, "_id_ alone is not an unused index")
        }
    }

    static var unreachableServerState: SelfTestCase {
        scratchCase(
            "unreachable-server-shows-a-classified-error",
            database: DevServers.Seeded.shop,
            collection: "orders",
            profile: profile(name: "t22-refused", uri: DevServers.refused),
            dropsScratch: false
        ) { harness in
            try await loadAndWait(harness.model)

            guard case .failed(let message) = harness.model.phase else {
                throw SelfTestFailure("expected a failed phase, got \(harness.model.phase)")
            }
            try expect(!message.isEmpty, "the failure must carry the classified message")
            try expectEqual(harness.model.tabStatusText, message, "tab status must show the failure")
        }
    }

    // MARK: IDX-2 · validation

    static var createSheetValidation: SelfTestCase {
        scratchCase("create-sheet-validation-rules", collection: "validated") { harness in

            try await prepareScratch(harness.session, collection: "validated", documents: [["a": 1]])
            try await harness.session.createIndex(db: scratchDatabase, coll: "validated", keys: ["a": 1])
            try await loadAndWait(harness.model)

            harness.model.presentCreate()
            let sheet = try expectUnwrap(harness.model.createModel, "create sheet model")

            try expect(sheet.validationError != nil, "an empty key row must not validate")

            sheet.rows = [CreateIndexModel.FieldRow(name: "a"), CreateIndexModel.FieldRow(name: "a")]
            try expect(
                sheet.validationError?.contains("twice") == true,
                "duplicate fields: \(sheet.validationError ?? "-")"
            )

            sheet.rows = [CreateIndexModel.FieldRow(name: "a")]
            try expect(
                sheet.validationError?.contains("already has an index named") == true,
                "name clash: \(sheet.validationError ?? "-")"
            )

            sheet.nameOverride = "custom_a"
            try expect(sheet.validationError == nil, "override should clear the clash: \(sheet.validationError ?? "-")")
            try expectEqual(sheet.effectiveName, "custom_a", "effective name")

            sheet.partialEnabled = true
            sheet.partialText = "{ not json"
            try expect(sheet.validationError != nil, "a broken partial filter must not validate")
            sheet.partialText = "{ \"a\": 1 }"
            try expect(sheet.validationError == nil, "valid partial: \(sheet.validationError ?? "-")")

            sheet.mode = .special
            sheet.specialType = .wildcard
            sheet.specialField = "attributes"
            try expect(
                sheet.validationError?.contains("$**") == true,
                "wildcard pattern rule: \(sheet.validationError ?? "-")"
            )
            sheet.specialField = "attributes.$**"
            sheet.nameOverride = ""
            try expect(sheet.validationError == nil, "wildcard should validate: \(sheet.validationError ?? "-")")
            try expectEqual(sheet.autoName, "attributes.$**_1", "wildcard auto name")

            sheet.specialType = .text
            sheet.specialField = "title"
            try expectEqual(sheet.autoName, "title_text", "text auto name")
            try expect(sheet.ttlBlockedReason != nil, "TTL must be blocked for special types")
        }
    }
}
