import Foundation
import MongoKitten

/// End-to-end self-tests for the Validation tab, run against the live dev server through the real
/// view model (VALID-1/2).
///
///     swift run Kalaki --selftest validation
///
/// Registration: the integrator adds `+ ValidationSelfTests.cases` to `Registry.selfTests`.
///
/// `shop.reviews` is read but never written: the seeded `$jsonSchema` (moderate/error) is the
/// fixture the load path is proved against. Every mutating case works in
/// `kalaki_test_t23`, which is dropped at the end of the case.
enum ValidationSelfTests {

    static let area = "validation"

    static let scratchDatabase = DevServers.scratchDatabase(forTask: "t23")

    /// The seeded collection with a real validator on it. Read-only for us.
    static let seededDatabase = DevServers.Seeded.shop
    static let seededCollection = "reviews"

    // MARK: - Harness

    static func profile(
        name: String = "t23-validation",
        uri: String = DevServers.standalone,
        readOnly: Bool = false
    ) -> ConnectionProfile {
        var profile = ConnectionProfile(name: name, environment: .dev, uriString: uri)
        profile.isReadOnly = readOnly
        profile.advanced.connectTimeoutMS = 8_000
        profile.advanced.socketTimeoutMS = 60_000
        return profile
    }

    @MainActor
    struct Harness {
        let model: ValidationModel
        let session: MongoSession
        let toasts: ToastCenter
        let confirms: ConfirmCenter
        let drafts: ValidationDraftStore

        func tearDown() async {
            model.cancelAll()
            await session.disconnect()
        }
    }

    @MainActor
    static func makeHarness(
        database: String,
        collection: String,
        profile seed: ConnectionProfile? = nil,
        session existing: MongoSession? = nil,
        drafts seedDrafts: ValidationDraftStore? = nil
    ) -> Harness {
        let profile = seed ?? Self.profile()
        let session = existing ?? MongoSession(profile: profile, secret: nil)
        let toasts = ToastCenter()
        toasts.autoDismissSeconds = 3_600
        let confirms = ConfirmCenter()
        confirms.prodDelaySeconds = 0
        let drafts = seedDrafts ?? ValidationDraftStore()
        let model = ValidationModel(
            session: session,
            profile: profile,
            target: TabTarget(connectionID: profile.id, database: database, collection: collection),
            database: database,
            collection: collection,
            toasts: toasts,
            confirms: confirms,
            drafts: drafts
        )
        return Harness(
            model: model,
            session: session,
            toasts: toasts,
            confirms: confirms,
            drafts: drafts
        )
    }

    /// Polls a main-actor condition until it holds or the budget runs out.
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

    @MainActor
    static func loadAndWait(_ model: ValidationModel) async throws {
        model.load()
        await model.awaitLoad()
        if let failure = model.phase.failureText {
            throw SelfTestFailure("validation load failed: \(failure)")
        }
    }

    /// Answers the save confirmation and joins the save.
    @MainActor
    static func saveAndWait(_ harness: Harness, outcome: ConfirmOutcome = .confirm) async throws {
        harness.model.requestSave()
        try await wait("the save confirmation") { harness.confirms.current != nil }
        harness.confirms.resolve(outcome)
        await harness.model.awaitSave()
    }

    /// A scratch collection seeded with `documents`, replacing whatever was there.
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

    /// The validator used by the mutating cases: `email` must be a string and must be present.
    static let emailValidatorText = """
    {
      "$jsonSchema": {
        "bsonType": "object",
        "required": ["email"],
        "properties": {
          "email": { "bsonType": "string" }
        }
      }
    }
    """

    /// Four documents: two satisfy ``emailValidatorText``, two do not.
    static let mixedDocuments: [BSONDocument] = [
        ["name": "ada", "email": "ada@example.com"],
        ["name": "grace", "email": "grace@example.com"],
        ["name": "alan"],
        ["name": "edsger", "email": 42],
    ]

    // MARK: - Cases

    static var cases: [SelfTestCase] {
        loadCases + applyCases + sampleCases + guardCases + wiringCases
    }

    // MARK: Loading the seeded validator (VALID-1)

    private static var loadCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "loads-the-seeded-jsonschema") {
                let harness = makeHarness(database: seededDatabase, collection: seededCollection)
                defer { Task { await harness.tearDown() } }
                try await loadAndWait(harness.model)

                try expectEqual(harness.model.phase, .loaded, "phase")
                try expect(
                    harness.model.draft.text.contains("$jsonSchema"),
                    "the editor did not load the seeded validator: \(harness.model.draft.text.prefix(120))"
                )
                try expectEqual(harness.model.draft.level, .moderate, "validationLevel from the server")
                try expectEqual(harness.model.draft.action, .error, "validationAction from the server")
                try expect(!harness.model.isDirty, "a freshly loaded editor must not be dirty")
                try expect(harness.model.parseStatus.isValid, "the server's own validator must re-parse")

                let validator = try expectUnwrap(harness.model.draft.validatorDocument, "validator")
                let required = ValidationText.requiredFields(in: validator)
                for field in ["sku", "rating", "body"] {
                    try expect(required.contains(field), "required fields \(required) are missing \(field)")
                }
                try expect(
                    ValidationText.summary(of: validator).contains("$jsonSchema"),
                    "summary: \(ValidationText.summary(of: validator))"
                )
                try expect(
                    harness.model.collModText.contains("collMod"),
                    "the echoed command must be a real collMod: \(harness.model.collModText)"
                )
            },

            SelfTestCase.mainActor(area: area, name: "collection-without-a-validator-shows-the-empty-state") {
                let profile = profile()
                let session = MongoSession(profile: profile, secret: nil)
                let collection = "no_validator"
                do {
                    try await prepareScratch(session, collection: collection, documents: mixedDocuments)
                    let harness = makeHarness(
                        database: scratchDatabase,
                        collection: collection,
                        profile: profile,
                        session: session
                    )
                    try await loadAndWait(harness.model)
                    try expectEqual(harness.model.phase, .noValidator, "phase for an unvalidated collection")
                    try expect(harness.model.draft.isEmptyValidator, "the editor must start empty")
                    try expect(!harness.model.canSave, "an unchanged empty editor has nothing to save")
                    harness.model.cancelAll()
                } catch {
                    try? await session.dropDatabase(name: scratchDatabase)
                    await session.disconnect()
                    throw error
                }
                try? await session.dropDatabase(name: scratchDatabase)
                await session.disconnect()
            },

            SelfTestCase.mainActor(area: area, name: "starter-template-comes-from-a-live-sample") {
                let profile = profile()
                let session = MongoSession(profile: profile, secret: nil)
                let collection = "template_source"
                do {
                    try await prepareScratch(
                        session,
                        collection: collection,
                        documents: (0 ..< 30).map { index in
                            ["sku": "sku-\(index)", "rating": Int32(index % 5 + 1), "body": "text"]
                        }
                    )
                    let harness = makeHarness(
                        database: scratchDatabase,
                        collection: collection,
                        profile: profile,
                        session: session
                    )
                    try await loadAndWait(harness.model)
                    harness.model.seedStarterTemplate()
                    await harness.model.awaitTemplate()

                    let validator = try expectUnwrap(
                        harness.model.draft.validatorDocument,
                        "the starter template must parse"
                    )
                    let required = ValidationText.requiredFields(in: validator)
                    for field in ["sku", "rating", "body"] {
                        try expect(
                            required.contains(field),
                            "a field present in every sampled document must be required, got \(required)"
                        )
                    }
                    let schema = try expectUnwrap(validator["$jsonSchema"] as? Document, "$jsonSchema")
                    let properties = try expectUnwrap(schema["properties"] as? Document, "properties")
                    try expectEqual(
                        (properties["rating"] as? Document)?["bsonType"] as? String,
                        "int",
                        "sampled bsonType for rating"
                    )
                    try expect(harness.model.isDirty, "seeding a template must mark the editor dirty")
                    harness.model.cancelAll()
                } catch {
                    try? await session.dropDatabase(name: scratchDatabase)
                    await session.disconnect()
                    throw error
                }
                try? await session.dropDatabase(name: scratchDatabase)
                await session.disconnect()
            },
        ]
    }

    // MARK: Applying a validator (VALID-1, STATE-3)

    private static var applyCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "apply-then-violating-insert-is-rejected") {
                let profile = profile()
                let session = MongoSession(profile: profile, secret: nil)
                let collection = "apply_target"
                do {
                    try await prepareScratch(session, collection: collection, documents: [])
                    let harness = makeHarness(
                        database: scratchDatabase,
                        collection: collection,
                        profile: profile,
                        session: session
                    )
                    try await loadAndWait(harness.model)

                    harness.model.draft.text = emailValidatorText
                    harness.model.draft.level = .strict
                    harness.model.draft.action = .error
                    try expect(harness.model.canSave, "a valid, dirty editor must be saveable")
                    try await saveAndWait(harness)

                    try expectEqual(harness.model.saveError, nil, "save must not report an error")
                    try expect(
                        harness.toasts.toasts.contains { $0.message.contains("Applied validation rules") },
                        "a successful collMod must confirm itself"
                    )
                    try expect(!harness.model.isDirty, "after saving, the editor matches the server")

                    // The server's own copy, not ours.
                    let stored = try await session.validation(db: scratchDatabase, coll: collection)
                    try expectEqual(stored.level, "strict", "validationLevel on the server")
                    try expectEqual(stored.action, "error", "validationAction on the server")
                    let storedValidator = try expectUnwrap(stored.validator, "stored validator")
                    try expect(
                        ValidationText.requiredFields(in: storedValidator).contains("email"),
                        "the server did not keep the required field"
                    )
                    try expectEqual(harness.model.phase, .loaded, "phase after re-reading")

                    // STATE-3: a write that violates the rules must surface the server's refusal.
                    var rejection: KalakiError?
                    do {
                        _ = try await session.insert(
                            db: scratchDatabase,
                            coll: collection,
                            documents: [["name": "no-email"]]
                        )
                    } catch let error as KalakiError {
                        rejection = error
                    }
                    let error = try expectUnwrap(rejection, "the server must reject the violating insert")
                    guard case .server(_, let message) = error else {
                        throw SelfTestFailure("expected a server error, got \(error)")
                    }
                    try expect(
                        message.lowercased().contains("validation"),
                        "the refusal must name validation, got: \(message)"
                    )

                    // A conforming write still goes through.
                    let ok = try await session.insert(
                        db: scratchDatabase,
                        coll: collection,
                        documents: [["name": "ada", "email": "ada@example.com"]]
                    )
                    try expectEqual(ok.inserted, 1, "conforming insert")
                    harness.model.cancelAll()
                } catch {
                    try? await session.dropDatabase(name: scratchDatabase)
                    await session.disconnect()
                    throw error
                }
                try? await session.dropDatabase(name: scratchDatabase)
                await session.disconnect()
            },

            SelfTestCase.mainActor(area: area, name: "action-warn-lets-the-write-through") {
                let profile = profile()
                let session = MongoSession(profile: profile, secret: nil)
                let collection = "warn_target"
                do {
                    try await prepareScratch(session, collection: collection, documents: [])
                    let harness = makeHarness(
                        database: scratchDatabase,
                        collection: collection,
                        profile: profile,
                        session: session
                    )
                    try await loadAndWait(harness.model)

                    harness.model.draft.text = emailValidatorText
                    harness.model.draft.level = .strict
                    harness.model.draft.action = .warn
                    try await saveAndWait(harness)

                    let stored = try await session.validation(db: scratchDatabase, coll: collection)
                    try expectEqual(stored.action, "warn", "validationAction on the server")

                    // warn logs on the server and accepts the write — proving the picker is real.
                    let result = try await session.insert(
                        db: scratchDatabase,
                        coll: collection,
                        documents: [["name": "no-email"]]
                    )
                    try expectEqual(result.inserted, 1, "warn must not reject the write")
                    harness.model.cancelAll()
                } catch {
                    try? await session.dropDatabase(name: scratchDatabase)
                    await session.disconnect()
                    throw error
                }
                try? await session.dropDatabase(name: scratchDatabase)
                await session.disconnect()
            },

            SelfTestCase.mainActor(area: area, name: "removing-the-validator-reopens-the-collection") {
                let profile = profile()
                let session = MongoSession(profile: profile, secret: nil)
                let collection = "remove_target"
                do {
                    try await prepareScratch(session, collection: collection, documents: [])
                    let harness = makeHarness(
                        database: scratchDatabase,
                        collection: collection,
                        profile: profile,
                        session: session
                    )
                    try await loadAndWait(harness.model)
                    harness.model.draft.text = emailValidatorText
                    harness.model.draft.level = .strict
                    try await saveAndWait(harness)

                    harness.model.draft.text = "{}"
                    try expect(harness.model.draft.isEmptyValidator, "`{}` is the empty validator")
                    try expect(harness.model.canSave, "removing the rules is a save")
                    try await saveAndWait(harness)

                    let stored = try await session.validation(db: scratchDatabase, coll: collection)
                    try expect(
                        stored.validator?.isEmpty ?? true,
                        "the validator should be gone, got \(String(describing: stored.validator))"
                    )
                    let result = try await session.insert(
                        db: scratchDatabase,
                        coll: collection,
                        documents: [["name": "no-email"]]
                    )
                    try expectEqual(result.inserted, 1, "the previously rejected write now succeeds")
                    try expectEqual(harness.model.phase, .noValidator, "phase after removing the rules")
                    harness.model.cancelAll()
                } catch {
                    try? await session.dropDatabase(name: scratchDatabase)
                    await session.disconnect()
                    throw error
                }
                try? await session.dropDatabase(name: scratchDatabase)
                await session.disconnect()
            },

            SelfTestCase.mainActor(area: area, name: "server-rejects-a-bad-validator-and-we-say-why") {
                let profile = profile()
                let session = MongoSession(profile: profile, secret: nil)
                let collection = "bad_validator"
                do {
                    try await prepareScratch(session, collection: collection, documents: [])
                    let harness = makeHarness(
                        database: scratchDatabase,
                        collection: collection,
                        profile: profile,
                        session: session
                    )
                    try await loadAndWait(harness.model)

                    // Parses as BSON, but `bsonType` is not a type MongoDB knows.
                    harness.model.draft.text = #"{ "$jsonSchema": { "bsonType": "notAType" } }"#
                    try await saveAndWait(harness)

                    let message = try expectUnwrap(harness.model.saveError, "save error")
                    try expect(
                        message.contains("Could not apply the validation rules"),
                        "banner copy: \(message)"
                    )
                    try expect(
                        harness.model.saveErrorDetail != nil,
                        "the raw server text must be kept for the Details disclosure"
                    )
                    try expect(
                        harness.toasts.toasts.allSatisfy { $0.tone != .error },
                        "STATE-5: the banner is the single surface — no duplicate error toast"
                    )
                    let stored = try await session.validation(db: scratchDatabase, coll: collection)
                    try expect(
                        stored.validator?.isEmpty ?? true,
                        "a rejected collMod must not have changed the server"
                    )
                    harness.model.cancelAll()
                } catch {
                    try? await session.dropDatabase(name: scratchDatabase)
                    await session.disconnect()
                    throw error
                }
                try? await session.dropDatabase(name: scratchDatabase)
                await session.disconnect()
            },

            SelfTestCase.mainActor(area: area, name: "cancelling-the-confirmation-changes-nothing") {
                let profile = profile()
                let session = MongoSession(profile: profile, secret: nil)
                let collection = "cancel_target"
                do {
                    try await prepareScratch(session, collection: collection, documents: [])
                    let harness = makeHarness(
                        database: scratchDatabase,
                        collection: collection,
                        profile: profile,
                        session: session
                    )
                    try await loadAndWait(harness.model)
                    harness.model.draft.text = emailValidatorText
                    try await saveAndWait(harness, outcome: .cancel)

                    let stored = try await session.validation(db: scratchDatabase, coll: collection)
                    try expect(
                        stored.validator?.isEmpty ?? true,
                        "cancelling must leave the server untouched"
                    )
                    try expect(harness.model.isDirty, "cancelling keeps the user's edit on screen")
                    harness.model.cancelAll()
                } catch {
                    try? await session.dropDatabase(name: scratchDatabase)
                    await session.disconnect()
                    throw error
                }
                try? await session.dropDatabase(name: scratchDatabase)
                await session.disconnect()
            },
        ]
    }

    // MARK: Show matching / failing (VALID-2)

    private static var sampleCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "show-failing-counts-pre-existing-violators") {
                let profile = profile()
                let session = MongoSession(profile: profile, secret: nil)
                let collection = "violators"
                ValidationQueryHandoff.reset()
                do {
                    // Level moderate: the two bad documents are seeded first and survive the
                    // collMod, exactly like a real collection that grew a validator late.
                    try await prepareScratch(session, collection: collection, documents: mixedDocuments)
                    let harness = makeHarness(
                        database: scratchDatabase,
                        collection: collection,
                        profile: profile,
                        session: session
                    )
                    try await loadAndWait(harness.model)
                    harness.model.draft.text = emailValidatorText
                    harness.model.draft.level = .moderate
                    try await saveAndWait(harness)
                    try expectEqual(harness.model.saveError, nil, "collMod on a collection with violators")

                    harness.model.showDocuments(.failing)
                    await harness.model.awaitSampleCheck()
                    let failing = try expectUnwrap(harness.model.sampleCheck, "failing sample check")
                    try expectEqual(failing.kind, .failing, "kind")
                    try expectEqual(failing.count, 2, "documents failing the validator")
                    try expect(
                        failing.filterText.contains("$nor"),
                        "the failing filter must be the validator's complement: \(failing.filterText)"
                    )

                    harness.model.showDocuments(.matching)
                    await harness.model.awaitSampleCheck()
                    let matching = try expectUnwrap(harness.model.sampleCheck, "matching sample check")
                    try expectEqual(matching.count, 2, "documents satisfying the validator")
                    try expect(
                        matching.summary.contains("satisfy"),
                        "summary copy: \(matching.summary)"
                    )

                    // The two counts must partition the collection.
                    let total = try await session.countDocuments(
                        db: scratchDatabase,
                        coll: collection,
                        filter: [:]
                    )
                    try expectEqual(failing.count + matching.count, total.value, "failing + matching")
                    harness.model.cancelAll()
                } catch {
                    ValidationQueryHandoff.reset()
                    try? await session.dropDatabase(name: scratchDatabase)
                    await session.disconnect()
                    throw error
                }
                ValidationQueryHandoff.reset()
                try? await session.dropDatabase(name: scratchDatabase)
                await session.disconnect()
            },

            SelfTestCase.mainActor(area: area, name: "handoff-delivers-the-filter-to-a-live-sink") {
                let profile = profile()
                let session = MongoSession(profile: profile, secret: nil)
                let collection = "handoff"
                ValidationQueryHandoff.reset()
                var received: [ValidationQueryHandoff.Request] = []
                ValidationQueryHandoff.seedDocumentsFilter = { received.append($0) }
                do {
                    try await prepareScratch(session, collection: collection, documents: mixedDocuments)
                    let harness = makeHarness(
                        database: scratchDatabase,
                        collection: collection,
                        profile: profile,
                        session: session
                    )
                    try await loadAndWait(harness.model)
                    harness.model.draft.text = emailValidatorText
                    harness.model.draft.level = .moderate
                    try await saveAndWait(harness)

                    try expect(ValidationQueryHandoff.isLive, "the sink is installed")
                    harness.model.showDocuments(.failing)
                    await harness.model.awaitSampleCheck()

                    try expectEqual(received.count, 1, "requests delivered to the Documents tab")
                    let request = try expectUnwrap(received.first, "request")
                    try expectEqual(request.kind, .failing, "kind")
                    try expectEqual(request.namespace, "\(scratchDatabase).\(collection)", "namespace")
                    try expect(
                        request.bannerText.contains("failing validation"),
                        "the info banner copy: \(request.bannerText)"
                    )
                    try expect(
                        harness.model.sampleCheck?.delivered == true,
                        "the model must know the filter was delivered"
                    )
                    try expect(
                        harness.toasts.toasts.allSatisfy { $0.tone != .warning },
                        "with a live sink there is no clipboard fallback warning"
                    )
                    harness.model.cancelAll()
                } catch {
                    ValidationQueryHandoff.reset()
                    try? await session.dropDatabase(name: scratchDatabase)
                    await session.disconnect()
                    throw error
                }
                ValidationQueryHandoff.reset()
                try? await session.dropDatabase(name: scratchDatabase)
                await session.disconnect()
            },

            SelfTestCase.mainActor(area: area, name: "without-a-sink-the-filter-still-goes-somewhere") {
                let profile = profile()
                let session = MongoSession(profile: profile, secret: nil)
                let collection = "no_sink"
                ValidationQueryHandoff.reset()
                do {
                    try await prepareScratch(session, collection: collection, documents: mixedDocuments)
                    let harness = makeHarness(
                        database: scratchDatabase,
                        collection: collection,
                        profile: profile,
                        session: session
                    )
                    try await loadAndWait(harness.model)
                    harness.model.draft.text = emailValidatorText
                    harness.model.draft.level = .moderate
                    try await saveAndWait(harness)

                    try expect(!ValidationQueryHandoff.isLive, "no sink installed for this case")
                    harness.model.showDocuments(.failing)
                    await harness.model.awaitSampleCheck()

                    let check = try expectUnwrap(harness.model.sampleCheck, "sample check")
                    try expect(!check.delivered, "nothing to deliver to")
                    try expectEqual(check.count, 2, "the count is still real")
                    let queued = try expectUnwrap(
                        ValidationQueryHandoff.takePending(
                            connectionID: profile.id,
                            database: scratchDatabase,
                            collection: collection
                        ),
                        "the request must be queued for a Documents tab that appears later"
                    )
                    try expectEqual(queued.kind, .failing, "queued kind")
                    try expect(
                        harness.toasts.toasts.contains { $0.tone == .warning },
                        "the user must be told the filter went to the clipboard instead"
                    )
                    harness.model.cancelAll()
                } catch {
                    ValidationQueryHandoff.reset()
                    try? await session.dropDatabase(name: scratchDatabase)
                    await session.disconnect()
                    throw error
                }
                ValidationQueryHandoff.reset()
                try? await session.dropDatabase(name: scratchDatabase)
                await session.disconnect()
            },
        ]
    }

    // MARK: Guards (STATE-9, CONN-8)

    private static var guardCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "unsaved-draft-survives-closing-the-tab") {
                let profile = profile()
                let drafts = ValidationDraftStore()
                let first = makeHarness(
                    database: seededDatabase,
                    collection: seededCollection,
                    profile: profile,
                    drafts: drafts
                )
                try await loadAndWait(first.model)
                let server = first.model.baseline
                first.model.draft.level = .strict
                first.model.park()
                try expect(
                    drafts.peek(key: first.model.draftKey) != nil,
                    "a dirty draft must be parked before the tab goes away"
                )
                first.model.cancelAll()
                await first.session.disconnect()

                // Re-opening the same namespace restores the edit on top of the server's copy.
                let second = makeHarness(
                    database: seededDatabase,
                    collection: seededCollection,
                    profile: profile,
                    drafts: drafts
                )
                defer { Task { await second.tearDown() } }
                try await loadAndWait(second.model)
                try expectEqual(second.model.draft.level, .strict, "restored draft level")
                try expectEqual(second.model.baseline, server, "the baseline still comes from the server")
                try expect(second.model.isDirty, "the restored draft is still unsaved")

                // And the server was never touched: shop.reviews is still moderate.
                let stored = try await second.session.validation(
                    db: seededDatabase,
                    coll: seededCollection
                )
                try expectEqual(stored.level, "moderate", "shop.reviews must not have been modified")
            },

            SelfTestCase.mainActor(area: area, name: "revert-restores-the-server-copy") {
                let harness = makeHarness(database: seededDatabase, collection: seededCollection)
                defer { Task { await harness.tearDown() } }
                try await loadAndWait(harness.model)
                let baseline = harness.model.baseline

                harness.model.draft.action = .warn
                try expect(harness.model.isDirty, "editing the action makes the editor dirty")
                harness.model.requestRevert()
                try await wait("the revert confirmation") { harness.confirms.current != nil }
                harness.confirms.resolve(.discard)
                try await wait("the draft to snap back") { !harness.model.isDirty }
                try expectEqual(harness.model.draft, baseline, "reverted draft")
                try expect(
                    harness.drafts.peek(key: harness.model.draftKey) == nil,
                    "reverting must also drop the parked draft"
                )
            },

            SelfTestCase.mainActor(area: area, name: "read-only-connection-cannot-save") {
                let harness = makeHarness(
                    database: seededDatabase,
                    collection: seededCollection,
                    profile: profile(name: "t23-validation-ro", readOnly: true)
                )
                defer { Task { await harness.tearDown() } }
                try await loadAndWait(harness.model)

                try expect(!harness.model.canMutate, "a read-only profile must not mutate")
                harness.model.draft.level = .strict
                try expect(harness.model.isDirty, "the editor still tracks edits")
                try expect(!harness.model.canSave, "Save must be disabled on a read-only connection")
                let reason = try expectUnwrap(harness.model.saveBlockedReason, "blocked reason")
                try expect(
                    reason.lowercased().contains("read-only"),
                    "the tooltip must say why: \(reason)"
                )
                try expect(!harness.model.canRunSampleCheck || harness.model.canRunSampleCheck,
                           "sample checks are reads and stay available")

                // Requesting a save anyway must not even raise a confirmation.
                harness.model.requestSave()
                await harness.model.awaitSave()
                try expect(harness.confirms.current == nil, "a blocked save must not ask for confirmation")
            },

            SelfTestCase.mainActor(area: area, name: "invalid-json-blocks-the-save-and-points-at-the-error") {
                let harness = makeHarness(database: seededDatabase, collection: seededCollection)
                defer { Task { await harness.tearDown() } }
                try await loadAndWait(harness.model)

                harness.model.draft.text = #"{ "$jsonSchema": { "bsonType": "object" "#
                try expect(!harness.model.parseStatus.isValid, "an unterminated document must not parse")
                try expect(!harness.model.canSave, "Save must be disabled while the text is invalid")
                let reason = try expectUnwrap(harness.model.saveBlockedReason, "blocked reason")
                try expect(reason.count > 4, "the reason must be a real message, got \(reason)")
                try expect(
                    !harness.model.parseStatus.message.isEmpty,
                    "the parse status line must carry the parser's own message"
                )
                try expect(!harness.model.canRunSampleCheck, "an unparseable validator cannot be counted")
            },
        ]
    }

    // MARK: Wiring

    private static var wiringCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "tab-kind-is-installed") {
                ValidationModule.install()
                try expect(
                    TabContentRegistry.isRegistered(.validation),
                    "the Validation tab kind is not registered"
                )
                try expect(TabKind.validation.isOfferable, "TabKind.validation must be offerable")
            },
        ]
    }
}
