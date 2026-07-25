import AppKit
import Foundation
import MongoKitten

/// End-to-end self-tests for document CRUD, driven through the real view models against the live
/// server at `mongodb://127.0.0.1:27017`.
///
///     swift run Kalki --selftest document-crud
///
/// Registration: the integrator adds `+ DocumentEditSelfTests.cases` to `Registry.selfTests`.
///
/// **Every case writes, and every case writes only to `kalki_test_t17`.** Each harness makes its
/// own collection in that scratch database, seeds it through a second session, and drops the
/// collection on the way out; the last case drops the database itself. The seeded databases
/// (`shop`, `analytics`, `logs`, `playground`) are never touched — several other feature areas
/// assert on their exact document counts.
enum DocumentEditSelfTests {

    static let area = "document-crud"

    /// The one database this task is allowed to write to.
    static let scratchDatabase = DevServers.scratchDatabase(forTask: "t17")

    // MARK: - Harness

    @MainActor
    final class Harness {

        let database: String
        let collection: String
        let model: DocumentsModel
        let mutations: DocumentMutations
        /// The session the app uses — read-only when the profile is.
        let session: MongoSession
        /// A second, always-writable client. Stands in for another user's mongosh session, and
        /// seeds/verifies without going through the code under test.
        let control: MongoSession
        let toasts: ToastCenter
        let confirms: ConfirmCenter
        let flashes: DocumentFlashCenter
        /// The tab's own settings, so a case can move the Safe Mode threshold without touching
        /// the developer's preferences.
        let settings: SettingsStore
        /// The write audit this harness's mutations append to — a file under ``directory``, so a
        /// self-test run never touches the real `~/Library/Application Support/Kalki` log.
        let audit: WriteAuditLog
        let suiteName: String
        let directory: URL

        init(
            database: String,
            collection: String,
            model: DocumentsModel,
            mutations: DocumentMutations,
            session: MongoSession,
            control: MongoSession,
            toasts: ToastCenter,
            confirms: ConfirmCenter,
            flashes: DocumentFlashCenter,
            settings: SettingsStore,
            audit: WriteAuditLog,
            suiteName: String,
            directory: URL
        ) {
            self.database = database
            self.collection = collection
            self.model = model
            self.mutations = mutations
            self.session = session
            self.control = control
            self.toasts = toasts
            self.confirms = confirms
            self.flashes = flashes
            self.settings = settings
            self.audit = audit
            self.suiteName = suiteName
            self.directory = directory
        }

        /// The audit lines this harness produced, newest first.
        func auditEntries() async -> [WriteAuditEntry] {
            await audit.entries()
        }

        var namespaceText: String { "\(database).\(collection)" }

        /// Everything the user was told, newest last — quoted in failure messages so a red line
        /// says *why* rather than just "false".
        var toastText: String {
            toasts.toasts.map { "[\($0.tone)] \($0.message)" }.joined(separator: " | ")
        }

        func lastToast(_ tone: MessageTone) -> String? {
            toasts.toasts.last { $0.tone == tone }?.message
        }

        /// Reads the collection straight off the server, bypassing the view models.
        ///
        /// Sorted by `sku` rather than `_id`: ObjectIds generated inside one process are not
        /// ordered by creation, so `_id` order is not seed order and "the first document" would
        /// mean a different document on every run.
        func serverDocuments(_ filter: BSONDocument = [:]) async throws -> [BSONDocument] {
            try await control.runQuery(
                QuerySpec(db: database, coll: collection, filter: filter, sort: ["sku": Int32(1)], limit: 500)
            ).docs
        }

        /// The nth document of ``DocumentEditSelfTests/seedDocuments()``, as the server holds it.
        func seeded(_ index: Int) async throws -> BSONDocument {
            guard let document = try await serverDocuments(["sku": "MG-T17-\(index)"]).first else {
                throw SelfTestFailure("seeded document MG-T17-\(index) is missing from \(namespaceText)")
            }
            return document
        }

        func serverDocument(id: Primitive) async throws -> BSONDocument? {
            try await control.runQuery(
                QuerySpec(db: database, coll: collection, filter: ["_id": id], limit: 1)
            ).docs.first
        }

        func serverCount(_ filter: BSONDocument = [:]) async throws -> Int64 {
            try await control.countDocuments(db: database, coll: collection, filter: filter, timeoutMS: 10_000).value
        }

        func tearDown() async {
            model.stop()
            flashes.clearAll()
            await audit.removeFiles()
            try? await control.dropCollection(db: database, coll: collection)
            await session.disconnect()
            await control.disconnect()
            UserDefaults.standard.removeSuite(named: suiteName)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Seed used by most cases: five orders with one of every type CRUD-3 can retype.
    static func seedDocuments() -> [BSONDocument] {
        (0..<5).map { index in
            var document: BSONDocument = [:]
            document["_id"] = ObjectId()
            document["sku"] = "MG-T17-\(index)"
            document["status"] = index < 3 ? "pending" : "paid"
            document["qty"] = Int32(index + 1)
            document["total"] = (try? BSONBridge.makeDecimal128("\(100 + index).50")) ?? Double(100 + index)
            document["placedAt"] = Date(timeIntervalSince1970: 1_716_000_000 + Double(index) * 3_600)
            document["paid"] = index >= 3
            document["customer"] = ["id": Int32(4_800 + index), "city": "Berlin"] as BSONDocument
            document["tags"] = BSONDocument.array(["seed", "t17"])
            return document
        }
    }

    @MainActor
    static func makeHarness(
        seed: [BSONDocument] = seedDocuments(),
        readOnly: Bool = false,
        environment: ConnectionEnvironment = .dev,
        filter: String = "{ }",
        limit: Int = 50,
        collectionSuffix: String = ""
    ) async throws -> Harness {
        let database = scratchDatabase
        let collection = "crud_" + collectionSuffix + UUID().uuidString.prefix(8).lowercased()

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalki-t17-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let suiteName = "kalki.t17.\(UUID().uuidString)"
        let defaults = try expectUnwrap(UserDefaults(suiteName: suiteName), "isolated defaults")
        let settings = SettingsStore(defaults: defaults)
        settings.defaultQueryLimit = limit

        // The always-writable side channel: seeds the collection and verifies results.
        var controlProfile = ConnectionProfile(
            name: "t17-control",
            environment: .dev,
            uriString: DevServers.standalone(database: database)
        )
        controlProfile.advanced.connectTimeoutMS = 8_000
        controlProfile.advanced.socketTimeoutMS = 60_000
        let control = MongoSession(profile: controlProfile, secret: nil)
        if seed.isEmpty {
            try await control.createCollection(db: database, name: collection)
        } else {
            // In batches: the whole command is walked twice for the decimal128 transform, so one
            // ten-thousand-document array is far slower than ten one-thousand-document ones.
            for start in stride(from: 0, to: seed.count, by: 1_000) {
                let batch = Array(seed[start..<min(start + 1_000, seed.count)])
                _ = try await control.insert(db: database, coll: collection, documents: batch)
            }
        }

        var profile = ConnectionProfile(
            name: readOnly ? "t17-reader" : "t17-writer",
            environment: environment,
            uriString: DevServers.standalone(database: database)
        )
        profile.isReadOnly = readOnly
        profile.advanced.connectTimeoutMS = 8_000
        profile.advanced.socketTimeoutMS = 60_000

        let session = MongoSession(profile: profile, secret: nil)
        let toasts = ToastCenter()
        toasts.autoDismissSeconds = 3_600
        let confirms = ConfirmCenter()
        confirms.prodDelaySeconds = 0.05
        let flashes = DocumentFlashCenter()
        flashes.duration = 120
        flashes.reduceMotion = { false }

        let model = DocumentsModel(
            tabID: UUID(),
            target: TabTarget(connectionID: profile.id, database: database, collection: collection),
            database: database,
            collection: collection,
            session: session,
            profile: profile,
            settings: settings,
            history: HistoryStore(directory: directory, fileName: "history.json"),
            toasts: toasts
        )
        model.draft.filterText = filter

        let audit = WriteAuditLog(
            directory: directory,
            isEnabled: { settings.writeAuditLogEnabled }
        )

        let harness = Harness(
            database: database,
            collection: collection,
            model: model,
            mutations: DocumentMutations(
                model: model,
                toasts: toasts,
                confirms: confirms,
                flashes: flashes,
                settings: settings,
                audit: audit
            ),
            session: session,
            control: control,
            toasts: toasts,
            confirms: confirms,
            flashes: flashes,
            settings: settings,
            audit: audit,
            suiteName: suiteName,
            directory: directory
        )

        model.start()
        try await load(harness)
        return harness
    }

    // MARK: - Waiting

    @MainActor
    static func wait(
        _ label: String,
        seconds: Double = 30,
        until condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        throw SelfTestFailure("timed out after \(Int(seconds)) s waiting for \(label)")
    }

    /// Waits for the tab's query to settle and fails on a query error.
    @MainActor
    static func load(_ harness: Harness, seconds: Double = 30) async throws {
        try await wait("the query to finish", seconds: seconds) {
            switch harness.model.phase {
            case .loaded, .error: return true
            case .idle, .running: return false
            }
        }
        if let error = harness.model.phase.error {
            throw SelfTestFailure("query failed: \(error.localizedDescription)")
        }
    }

    /// Waits for the refresh a mutation kicks off, so an assertion on the page sees the new data.
    @MainActor
    static func settle(_ harness: Harness, seconds: Double = 30) async throws {
        try await wait("the post-write refresh to start or finish", seconds: 2) {
            harness.model.phase.isRunning || harness.model.phase == .loaded
        }
        try await load(harness, seconds: seconds)
    }

    // MARK: - Confirmation driver

    /// Records the dialogs a case triggers, so its copy and its STATE-4 gates can be asserted.
    @MainActor
    final class ConfirmLog {
        private(set) var requests: [ConfirmRequest] = []
        var last: ConfirmRequest? { requests.last }
        func append(_ request: ConfirmRequest) { requests.append(request) }
    }

    /// Answers the next `count` dialogs with `outcome`, exactly as the buttons do.
    ///
    /// The dialog really is presented — this is the same ``ConfirmCenter/resolve(_:)`` the sheet's
    /// button calls, reached from a task that runs while the caller is suspended on its
    /// continuation, which is precisely how the app behaves.
    @MainActor
    @discardableResult
    static func answer(
        _ confirms: ConfirmCenter,
        with outcome: ConfirmOutcome,
        count: Int = 1,
        log: ConfirmLog? = nil,
        typed: String? = nil,
        seconds: Double = 20
    ) -> Task<Void, Never> {
        Task { @MainActor in
            var answered = 0
            let deadline = Date().addingTimeInterval(seconds)
            while answered < count, Date() < deadline {
                if let current = confirms.current {
                    log?.append(current)
                    // Only press the button the real dialog would let the user press.
                    if current.confirmEnabled(typed: typed ?? current.typeToConfirm ?? "", prodUnlocked: true)
                        || outcome != .confirm {
                        confirms.resolve(outcome)
                        answered += 1
                    }
                }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
        }
    }

    // MARK: - mongosh

    /// Runs a script through the real `mongosh` binary — the "another client changed it
    /// underneath you" proof CRUD-2 asks for, performed by something that is not this process.
    static func mongosh(_ script: String, database: String) throws -> String {
        let candidates = ["/usr/local/bin/mongosh", "/opt/homebrew/bin/mongosh", "/usr/bin/mongosh"]
        guard let binary = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw SelfTestFailure(
                "mongosh is not installed at any of \(candidates.joined(separator: ", ")); "
                    + "the CRUD-2 conflict proof needs a second, external client"
            )
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["\(DevServers.standalone)/\(database)", "--quiet", "--eval", script]
        // `swift test` runs with FORCE_COLOR set, which makes Node print a NO_COLOR warning on
        // stderr. Merging that into the result made every mongosh comparison fail under XCTest
        // while passing under `--selftest`, so stdout is kept clean and separate.
        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "FORCE_COLOR")
        environment["NODE_NO_WARNINGS"] = "1"
        process.environment = environment
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else {
            let errorText = String(decoding: errorData, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw SelfTestFailure("mongosh exited \(process.terminationStatus): \(text)\n\(errorText)")
        }
        return text
    }

    // MARK: - Cases

    static var cases: [SelfTestCase] {
        insertCases + editCases + conflictCases + inlineCases + deleteCases + bulkCases
            + safeModeCases + readOnlyCases + wiringCases + teardownCases
    }

    // MARK: Insert / clone (CRUD-1, CRUD-4)

    private static var insertCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "insert-writes-every-shell-type-for-real") {
                let harness = try await makeHarness(seed: [])
                defer { Task { await harness.tearDown() } }

                let insert = DocumentInsertModel(mutations: harness.mutations)
                try expectEqual(insert.draft.text, DocumentEditorText.emptySeed, "the sheet seeds `{ }`")
                try expect(!insert.status.isValid || insert.status.document?.keys.isEmpty == true, "empty seed")

                insert.draft.text = """
                {
                  sku: "MG-T17-INS",
                  qty: 3,
                  total: NumberDecimal("249.50"),
                  placedAt: ISODate("2024-05-18T04:00:00Z"),
                  ref: ObjectId("68a1f0c2b41d9e2f3b9e4d1a"),
                  paid: false
                }
                """
                try expect(insert.status.isValid, "the typed document parses — \(insert.status.message)")
                try expectEqual(insert.status.message, "Valid document · 6 fields", "status line")
                try expect(insert.canInsert, "Insert is enabled")

                let closed = await insert.insert()
                try expect(closed, "insert() succeeded — toasts: \(harness.toastText)")
                try expect(insert.didInsert, "didInsert set, so the host dismisses the sheet")
                try expectEqual(
                    harness.lastToast(.success) ?? "",
                    "Inserted 1 document into \(harness.namespaceText).",
                    "success toast"
                )

                // Read it back with a different client: the types have to survive the wire.
                let stored = try expectUnwrap(
                    try await harness.serverDocuments(["sku": "MG-T17-INS"]).first,
                    "the inserted document, read back by a second client"
                )
                try expect(stored["_id"] is ObjectId, "_id was assigned, got \(BSONBridge.typeName(stored["_id"] ?? Null()))")
                try expectEqual(BSONBridge.typeName(stored["qty"] ?? Null()), "int", "qty is an int32")
                try expectEqual(BSONBridge.typeName(stored["total"] ?? Null()), "dec", "total is a decimal128")
                try expectEqual(
                    BSONBridge.decimal128(stored["total"] ?? Null())?.description ?? "",
                    "249.50",
                    "the decimal kept its scale"
                )
                try expectEqual(BSONBridge.typeName(stored["placedAt"] ?? Null()), "date", "placedAt is a date")
                try expectEqual(BSONBridge.typeName(stored["ref"] ?? Null()), "oid", "ref is an ObjectId")
                try expectEqual(stored["paid"] as? Bool, false, "paid is a false boolean, not a string")

                // …and mongosh agrees about the BSON types, which is the real acceptance test.
                let types = try mongosh(
                    "JSON.stringify(db.\(harness.collection).findOne({sku:'MG-T17-INS'},"
                        + "{_id:0,t:{$type:'$total'},q:{$type:'$qty'},d:{$type:'$placedAt'},r:{$type:'$ref'}}))",
                    database: harness.database
                )
                for expected in ["\"t\":\"decimal\"", "\"q\":\"int\"", "\"d\":\"date\"", "\"r\":\"objectId\""] {
                    try expect(types.contains(expected), "mongosh reports \(expected); it said \(types)")
                }

                // STATE-10: the new row is selected and flashing.
                try await settle(harness)
                let key = DocumentKey(document: stored, index: 0)
                try expect(harness.flashes.isFlashing(key), "the inserted row is flashing")
                try expect(harness.flashes.tintOpacity(for: key) > 0, "the flash has a visible tint")
                try expect(harness.model.selection.contains(key), "the inserted row is selected")
                try expectEqual(try await harness.serverCount(), 1, "exactly one document was written")
            },

            SelfTestCase.mainActor(area: area, name: "insert-refuses-unparseable-text-without-touching-the-server") {
                let harness = try await makeHarness(seed: [])
                defer { Task { await harness.tearDown() } }

                let insert = DocumentInsertModel(mutations: harness.mutations)
                insert.draft.text = "{ sku: \"MG\", qty: }"
                try expect(!insert.status.isValid, "broken text does not parse")
                try expect(!insert.canInsert, "Insert stays disabled")
                try expect(
                    insert.insertHelp.hasPrefix("Fix the document before inserting:"),
                    "the tooltip explains why, got \(insert.insertHelp)"
                )
                let closed = await insert.insert()
                try expect(!closed, "insert() refused")
                try expectEqual(try await harness.serverCount(), 0, "nothing reached the server")
            },

            SelfTestCase.mainActor(area: area, name: "clone-drops-the-id-and-writes-a-second-document") {
                let harness = try await makeHarness()
                defer { Task { await harness.tearDown() } }

                let source = try await harness.seeded(0)
                let sourceID = try expectUnwrap(source["_id"] as? ObjectId, "the source _id")

                let clone = DocumentInsertModel.clone(source, mutations: harness.mutations)
                try expectEqual(clone.title, "Clone document", "clone title")
                try expect(
                    clone.subtitle.contains(sourceID.hexString),
                    "the subtitle names the source, got \(clone.subtitle)"
                )
                try expect(!clone.draft.text.contains("_id"), "the seed has no _id — \(clone.draft.text)")
                try expect(clone.draft.text.contains("NumberDecimal"), "the decimal is offered as a shell literal")

                try expect(await clone.insert(), "clone insert succeeded — \(harness.toastText)")

                let matches = try await harness.serverDocuments(["sku": source["sku"] ?? Null()])
                try expectEqual(matches.count, 2, "the original and its clone are both there")
                let ids = matches.compactMap { $0["_id"] as? ObjectId }
                try expectEqual(Set(ids).count, 2, "the clone got a fresh _id")
                let cloned = try expectUnwrap(matches.first { ($0["_id"] as? ObjectId) != sourceID }, "the clone")
                try expectEqual(
                    BSONBridge.decimal128(cloned["total"] ?? Null())?.description,
                    BSONBridge.decimal128(source["total"] ?? Null())?.description,
                    "the decimal survived the clone"
                )
                try expectEqual(
                    DocumentEditorText.fingerprint(DocumentEditorText.body(of: cloned)),
                    DocumentEditorText.fingerprint(DocumentEditorText.body(of: source)),
                    "everything but _id is identical"
                )
            },
        ]
    }

    // MARK: Edit (CRUD-2)

    private static var editCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "edit-replaces-the-body-and-keeps-the-id") {
                let harness = try await makeHarness()
                defer { Task { await harness.tearDown() } }

                let original = try await harness.seeded(0)
                let identifier = try expectUnwrap(original["_id"] as? ObjectId, "its _id")

                let edit = DocumentEditModel(document: original, mutations: harness.mutations)
                try expectEqual(edit.identifierText, identifier.hexString, "the locked _id line")
                try expectEqual(edit.identifierTypeName, "oid", "the locked _id type")
                try expect(!edit.draft.text.contains("_id"), "the _id is not in the editable body")
                try expect(!edit.isDirty, "a freshly loaded editor is clean")

                edit.draft.text = edit.draft.text.replacingOccurrences(of: "\"pending\"", with: "\"archived\"")
                try expect(edit.isDirty, "typing marks it dirty (STATE-9)")
                try expect(edit.canSave, "Save is enabled")

                let outcome = await edit.save()
                try expectEqual(outcome, .saved, "save outcome — toasts: \(harness.toastText)")
                try expect(!edit.isDirty, "a saved editor is clean again")

                let stored = try expectUnwrap(try await harness.serverDocument(id: identifier), "the saved document")
                try expectEqual(stored["status"] as? String, "archived", "the edit landed")
                try expectEqual(stored["_id"] as? ObjectId, identifier, "the _id is unchanged")
                try expectEqual(
                    BSONBridge.decimal128(stored["total"] ?? Null())?.description,
                    BSONBridge.decimal128(original["total"] ?? Null())?.description,
                    "the untouched decimal round-tripped through the editor unharmed"
                )
                try expectEqual(
                    harness.lastToast(.success) ?? "",
                    "Updated 1 document in \(harness.namespaceText).",
                    "success toast"
                )
            },

            SelfTestCase.mainActor(area: area, name: "edit-refuses-an-id-typed-into-the-body") {
                let harness = try await makeHarness()
                defer { Task { await harness.tearDown() } }

                let original = try await harness.seeded(0)
                let edit = DocumentEditModel(document: original, mutations: harness.mutations)
                edit.draft.text = "{\n  _id: ObjectId(\"68a1f0c2b41d9e2f3b9e4d1a\"),\n  status: \"nope\"\n}"

                try expect(!edit.status.isValid, "an _id in the body is rejected")
                try expect(edit.status.message.contains("_id cannot be changed here"), edit.status.message)
                try expect(edit.status.position != nil, "the status line can jump the caret to it")
                try expect(!edit.canSave, "Save is disabled")
                try expectEqual(await edit.save(), .invalid, "save() refuses")

                let stored = try expectUnwrap(
                    try await harness.serverDocument(id: original["_id"] ?? Null()),
                    "the untouched document"
                )
                try expectEqual(
                    stored["status"] as? String,
                    original["status"] as? String,
                    "nothing was written"
                )
            },

            SelfTestCase.mainActor(area: area, name: "edit-reports-a-document-deleted-underneath-it") {
                let harness = try await makeHarness()
                defer { Task { await harness.tearDown() } }

                let original = try await harness.seeded(0)
                let identifier = try expectUnwrap(original["_id"] as? ObjectId, "its _id")
                let edit = DocumentEditModel(document: original, mutations: harness.mutations)
                edit.draft.text = edit.draft.text.replacingOccurrences(of: "\"pending\"", with: "\"gone\"")

                let removed = try mongosh(
                    "db.\(harness.collection).deleteOne({_id: ObjectId('\(identifier.hexString)')}).deletedCount",
                    database: harness.database
                )
                try expectEqual(removed, "1", "mongosh deleted the document out from under the editor")

                try expectEqual(await edit.save(), .deletedOnServer, "the editor says so instead of re-creating it")
                try expectEqual(try await harness.serverCount(["_id": identifier]), 0, "it stayed deleted")
            },

            SelfTestCase.mainActor(area: area, name: "unsaved-changes-guard-answers-save-discard-cancel") {
                let harness = try await makeHarness()
                defer { Task { await harness.tearDown() } }

                let original = try await harness.seeded(0)
                let identifier = try expectUnwrap(original["_id"] as? ObjectId, "its _id")

                let clean = DocumentEditModel(document: original, mutations: harness.mutations)
                try expect(await clean.requestClose(confirms: harness.confirms), "a clean editor closes with no dialog")
                try expect(harness.confirms.current == nil, "…and asked nothing")

                let cancelled = DocumentEditModel(document: original, mutations: harness.mutations)
                cancelled.draft.text = cancelled.draft.text.replacingOccurrences(of: "\"pending\"", with: "\"cancel\"")
                let log = ConfirmLog()
                answer(harness.confirms, with: .cancel, log: log)
                try expect(
                    !(await cancelled.requestClose(confirms: harness.confirms)),
                    "Cancel keeps the sheet open"
                )
                let request = try expectUnwrap(log.last, "the unsaved-changes dialog")
                try expectEqual(request.style, .unsavedChanges, "STATE-9 style")
                try expectEqual(request.title, "Save changes to this document?", "dialog title")

                let saving = DocumentEditModel(document: original, mutations: harness.mutations)
                saving.draft.text = saving.draft.text.replacingOccurrences(of: "\"pending\"", with: "\"saved-on-close\"")
                answer(harness.confirms, with: .save)
                try expect(await saving.requestClose(confirms: harness.confirms), "Save closes the sheet")
                let stored = try expectUnwrap(try await harness.serverDocument(id: identifier), "the document")
                try expectEqual(stored["status"] as? String, "saved-on-close", "Save really saved")
            },
        ]
    }

    // MARK: Optimistic concurrency (CRUD-2)

    private static var conflictCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "conflict-detected-when-mongosh-changes-the-document-mid-edit") {
                let harness = try await makeHarness()
                defer { Task { await harness.tearDown() } }

                let original = try await harness.seeded(0)
                let identifier = try expectUnwrap(original["_id"] as? ObjectId, "its _id")

                let edit = DocumentEditModel(document: original, mutations: harness.mutations)
                edit.draft.text = edit.draft.text.replacingOccurrences(of: "\"pending\"", with: "\"mine\"")

                // …and now, mid-edit, somebody else changes it. Really somebody else: a separate
                // mongosh process, over its own connection.
                let modified = try mongosh(
                    "db.\(harness.collection).updateOne({_id: ObjectId('\(identifier.hexString)')},"
                        + "{$set:{status:'theirs', reviewedBy:'mongosh'}}).modifiedCount",
                    database: harness.database
                )
                try expectEqual(modified, "1", "mongosh changed the document")

                try expectEqual(await edit.save(), .conflict, "the save is stopped — toasts: \(harness.toastText)")
                let conflict = try expectUnwrap(edit.conflict, "the conflict dialog's payload")
                try expect(conflict.changedFields.contains("status"), "status is named, got \(conflict.changedFields)")
                try expect(conflict.changedFields.contains("reviewedBy"), "the added field is named")
                try expect(
                    conflict.summary.contains("changed on the server while you had it open"),
                    conflict.summary
                )
                try expect(conflict.serverText.contains("theirs"), "the dialog shows the server's version")
                try expectEqual(
                    (try await harness.serverDocument(id: identifier))?["status"] as? String,
                    "theirs",
                    "nothing of the user's was written"
                )

                // Reload: their version becomes the new baseline, the local edit is dropped.
                await edit.reloadFromServer()
                try expect(edit.conflict == nil, "the dialog closed")
                try expect(edit.draft.text.contains("theirs"), "the editor now shows the server's text")
                try expect(edit.draft.text.contains("reviewedBy"), "…including the field they added")
                try expect(!edit.isDirty, "the reloaded text is the clean baseline")

                // …and a save on top of the reloaded baseline goes straight through.
                edit.draft.text = edit.draft.text.replacingOccurrences(of: "\"theirs\"", with: "\"agreed\"")
                try expectEqual(await edit.save(), .saved, "the retry lands — \(harness.toastText)")
                let final = try expectUnwrap(try await harness.serverDocument(id: identifier), "the document")
                try expectEqual(final["status"] as? String, "agreed", "the retried value")
                try expectEqual(final["reviewedBy"] as? String, "mongosh", "their field was preserved, not clobbered")
            },

            SelfTestCase.mainActor(area: area, name: "conflict-overwrite-writes-the-editors-version-anyway") {
                let harness = try await makeHarness()
                defer { Task { await harness.tearDown() } }

                let original = try await harness.seeded(0)
                let identifier = try expectUnwrap(original["_id"] as? ObjectId, "its _id")

                let edit = DocumentEditModel(document: original, mutations: harness.mutations)
                edit.draft.text = edit.draft.text.replacingOccurrences(of: "\"pending\"", with: "\"mine\"")

                _ = try mongosh(
                    "db.\(harness.collection).updateOne({_id: ObjectId('\(identifier.hexString)')},"
                        + "{$set:{status:'theirs'}}).modifiedCount",
                    database: harness.database
                )
                try expectEqual(await edit.save(), .conflict, "conflict raised")

                try expectEqual(await edit.overwrite(), .saved, "Overwrite goes through — \(harness.toastText)")
                try expect(edit.conflict == nil, "the dialog closed")
                let stored = try expectUnwrap(try await harness.serverDocument(id: identifier), "the document")
                try expectEqual(stored["status"] as? String, "mine", "the editor's version won")
                try expectEqual(stored["_id"] as? ObjectId, identifier, "still the same document")
            },

            SelfTestCase.mainActor(area: area, name: "replace-precondition-refuses-a-stale-write") {
                let harness = try await makeHarness()
                defer { Task { await harness.tearDown() } }

                let original = try await harness.seeded(0)
                let identifier = try expectUnwrap(original["_id"] as? ObjectId, "its _id")

                // The write the editor would send if a change landed *between* its re-read and its
                // update — the equality precondition has to catch that too.
                _ = try mongosh(
                    "db.\(harness.collection).updateOne({_id: ObjectId('\(identifier.hexString)')},"
                        + "{$set:{status:'raced'}}).modifiedCount",
                    database: harness.database
                )

                var replacement = original
                replacement["status"] = "stale-write"
                let result = await harness.mutations.replace(
                    id: identifier,
                    with: replacement,
                    expectedVersion: original
                )
                switch result {
                case .success(let write):
                    try expectEqual(write.matched, 0, "the precondition matched nothing, so nothing was written")
                case .failure(let error):
                    throw SelfTestFailure("the guarded replace failed instead of no-op-ing: \(error)")
                }
                try expectEqual(
                    (try await harness.serverDocument(id: identifier))?["status"] as? String,
                    "raced",
                    "the racing writer's value is still there"
                )

                // Without a precondition the very same call writes, so the zero above was the
                // guard doing its job rather than a broken query.
                let forced = await harness.mutations.replace(
                    id: identifier,
                    with: replacement,
                    expectedVersion: nil
                )
                switch forced {
                case .success(let write): try expectEqual(write.matched, 1, "the unguarded replace matched")
                case .failure(let error): throw SelfTestFailure("unguarded replace failed: \(error)")
                }
                try expectEqual(
                    (try await harness.serverDocument(id: identifier))?["status"] as? String,
                    "stale-write",
                    "…and landed"
                )
            },

            SelfTestCase.mainActor(area: area, name: "identical-save-reports-no-modification") {
                let harness = try await makeHarness()
                defer { Task { await harness.tearDown() } }

                let original = try await harness.seeded(0)
                let edit = DocumentEditModel(document: original, mutations: harness.mutations)
                try expectEqual(await edit.save(), .saved, "saving an untouched editor is allowed")
                try expectEqual(
                    harness.lastToast(.success) ?? "",
                    "Saved — the document was already identical on the server.",
                    "the toast is honest about having changed nothing"
                )
            },
        ]
    }

    // MARK: Inline edit and change type (CRUD-3)

    private static var inlineCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "inline-edit-preserves-the-cells-type") {
                let harness = try await makeHarness()
                defer { Task { await harness.tearDown() } }

                let document = try await harness.seeded(0)
                let identifier = try expectUnwrap(document["_id"] as? ObjectId, "its _id")

                // int32 cell
                let qty = InlineCellEditModel(document: document, path: "qty", mutations: harness.mutations)
                try expectEqual(qty.typeName, "int", "the type hint beside the field")
                try expectEqual(qty.text, "1", "the editor opens on the current value")
                qty.text = "17"
                qty.validate()
                try expect(qty.errorMessage == nil, "17 is a valid int32")
                try expectEqual(await qty.commit(), .committed, "commit — \(harness.toastText)")
                var stored = try expectUnwrap(try await harness.serverDocument(id: identifier), "the document")
                try expectEqual(stored["qty"] as? Int32, 17, "the new value")
                try expectEqual(BSONBridge.typeName(stored["qty"] ?? Null()), "int", "still an int32, not a double")
                try expectEqual(
                    harness.lastToast(.success) ?? "",
                    "Updated qty in 1 document.",
                    "the toast names the field"
                )

                // string cell — the characters are taken verbatim, not JSON-parsed
                stored = try expectUnwrap(try await harness.serverDocument(id: identifier), "the document")
                let status = InlineCellEditModel(document: stored, path: "status", mutations: harness.mutations)
                try expectEqual(status.typeName, "str", "string hint")
                status.text = "42"
                try expectEqual(await status.commit(), .committed, "commit")
                stored = try expectUnwrap(try await harness.serverDocument(id: identifier), "the document")
                try expectEqual(stored["status"] as? String, "42", "typed digits stayed a string")
                try expectEqual(BSONBridge.typeName(stored["status"] ?? Null()), "str", "still a string")

                // decimal cell — full precision, no double laundering
                let total = InlineCellEditModel(document: stored, path: "total", mutations: harness.mutations)
                try expectEqual(total.typeName, "dec", "decimal hint")
                try expectEqual(total.text, "100.50", "the decimal opens at full precision")
                total.text = "1234567890123456789.25"
                try expectEqual(await total.commit(), .committed, "commit")
                stored = try expectUnwrap(try await harness.serverDocument(id: identifier), "the document")
                try expectEqual(
                    BSONBridge.decimal128(stored["total"] ?? Null())?.description ?? "",
                    "1234567890123456789.25",
                    "a decimal no Double can hold survived exactly"
                )

                // nested path through the same seam
                let city = InlineCellEditModel(document: stored, path: "customer.city", mutations: harness.mutations)
                try expectEqual(city.text, "Berlin", "the nested value resolved")
                city.text = "Lisbon"
                try expectEqual(await city.commit(), .committed, "nested commit")
                stored = try expectUnwrap(try await harness.serverDocument(id: identifier), "the document")
                try expectEqual(
                    (stored["customer"] as? Document)?["city"] as? String,
                    "Lisbon",
                    "the nested field was updated in place"
                )
            },

            SelfTestCase.mainActor(area: area, name: "inline-edit-rejects-a-wrong-typed-value") {
                let harness = try await makeHarness()
                defer { Task { await harness.tearDown() } }

                let document = try await harness.seeded(0)
                let identifier = try expectUnwrap(document["_id"] as? ObjectId, "its _id")

                let qty = InlineCellEditModel(document: document, path: "qty", mutations: harness.mutations)
                qty.text = "seventeen"
                qty.validate()
                let message = try expectUnwrap(qty.errorMessage, "the burnt-orange message under the field")
                try expect(message.contains("32-bit integer"), message)
                try expect(!qty.canCommit, "Return would not commit")
                guard case .invalid = await qty.commit() else {
                    throw SelfTestFailure("commit() should have reported .invalid")
                }
                try expectEqual(
                    (try await harness.serverDocument(id: identifier))?["qty"] as? Int32,
                    1,
                    "the cell is untouched on the server"
                )

                // An unchanged value is not a write at all.
                let same = InlineCellEditModel(document: document, path: "status", mutations: harness.mutations)
                try expectEqual(await same.commit(), .unchanged, "no write for an unedited cell")
            },

            SelfTestCase.mainActor(area: area, name: "change-type-round-trips-int-to-string-and-back") {
                let harness = try await makeHarness()
                defer { Task { await harness.tearDown() } }

                DocumentActionsRegistry.register(DocumentCRUDActions.shared)
                let actions = DocumentCRUDActions.shared
                actions.reset()
                DocumentActionsRegistry.register(actions)

                try await load(harness)
                let document = try expectUnwrap(harness.model.documents.first, "a document on the page")
                let identifier = try expectUnwrap(document["_id"] as? ObjectId, "its _id")
                let before = try expectUnwrap(document["qty"] as? Int32, "the int32 cell")

                // Int32 → String
                let toStringConversion = DocumentTypeConversion.convert(document["qty"], to: .string)
                try expect(toStringConversion.preservedValue, "the number survives the trip to string")
                _ = await harness.mutations.setField(
                    id: identifier,
                    path: "qty",
                    value: toStringConversion.value,
                    document: document,
                    successMessage: "Changed qty to String."
                )
                var stored = try expectUnwrap(try await harness.serverDocument(id: identifier), "the document")
                try expectEqual(BSONBridge.typeName(stored["qty"] ?? Null()), "str", "the cell is a string now")
                try expectEqual(stored["qty"] as? String, String(before), "with the same digits")

                // …and back again
                let toIntConversion = DocumentTypeConversion.convert(stored["qty"], to: .int32)
                try expect(toIntConversion.preservedValue, "the digits convert back")
                _ = await harness.mutations.setField(
                    id: identifier,
                    path: "qty",
                    value: toIntConversion.value,
                    document: stored,
                    successMessage: "Changed qty to Int32."
                )
                stored = try expectUnwrap(try await harness.serverDocument(id: identifier), "the document")
                try expectEqual(BSONBridge.typeName(stored["qty"] ?? Null()), "int", "back to an int32")
                try expectEqual(stored["qty"] as? Int32, before, "with the original value")

                // A conversion that cannot keep the value says so rather than inventing a number.
                let lossy = DocumentTypeConversion.convert(stored["status"], to: .int32)
                try expect(!lossy.preservedValue, "\"pending\" cannot become an int, so the toast warns")
                try expectEqual(lossy.value as? Int32, 0, "and an explicit empty int32 is seeded")
            },
        ]
    }

    // MARK: Delete (CRUD-4)

    private static var deleteCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "delete-one-confirms-with-the-id-and-removes-it") {
                let harness = try await makeHarness()
                defer { Task { await harness.tearDown() } }

                let document = try await harness.seeded(0)
                let identifier = try expectUnwrap(document["_id"] as? ObjectId, "its _id")

                let log = ConfirmLog()
                answer(harness.confirms, with: .confirm, log: log)
                let deleted = await harness.mutations.deleteDocuments([document])
                try expectEqual(deleted, 1, "one document deleted — \(harness.toastText)")

                let request = try expectUnwrap(log.last, "the confirmation")
                try expectEqual(request.style, .destructive, "STATE-4 destructive variant")
                try expectEqual(request.title, "Delete this document?", "singular title")
                try expectEqual(request.confirmLabel, "Delete Document", "singular button")
                try expectEqual(request.countText, identifier.hexString, "the dialog shows which _id")
                try expect(request.typeToConfirm == nil, "one document needs no typing")
                try expect(!request.prodWeight, "a dev connection carries no PROD weight")

                try expectEqual(try await harness.serverCount(["_id": identifier]), 0, "it is gone")
                try expectEqual(try await harness.serverCount(), 4, "and only it")
                try expectEqual(
                    harness.lastToast(.success) ?? "",
                    "Deleted 1 document from \(harness.namespaceText).",
                    "success toast"
                )
            },

            SelfTestCase.mainActor(area: area, name: "delete-many-selected-confirms-with-the-exact-count") {
                let harness = try await makeHarness()
                defer { Task { await harness.tearDown() } }

                let documents = Array(try await harness.serverDocuments().prefix(3))
                try expectEqual(documents.count, 3, "three documents to delete")

                let log = ConfirmLog()
                answer(harness.confirms, with: .confirm, log: log)
                let deleted = await harness.mutations.deleteDocuments(documents)
                try expectEqual(deleted, 3, "three deleted — \(harness.toastText)")

                let request = try expectUnwrap(log.last, "the confirmation")
                try expectEqual(request.title, "Delete 3 documents?", "the title carries the exact count")
                try expectEqual(request.confirmLabel, "Delete 3 Documents", "so does the button")
                let preview = try expectUnwrap(request.countText, "the id preview")
                for document in documents {
                    let hex = try expectUnwrap((document["_id"] as? ObjectId)?.hexString, "an _id")
                    try expect(preview.contains(hex), "the dialog lists \(hex), it showed \(preview)")
                }
                try expectEqual(try await harness.serverCount(), 2, "two documents survive")
            },

            SelfTestCase.mainActor(area: area, name: "delete-cancelled-leaves-everything-alone") {
                let harness = try await makeHarness()
                defer { Task { await harness.tearDown() } }

                let documents = Array(try await harness.serverDocuments().prefix(2))
                answer(harness.confirms, with: .cancel)
                let deleted = await harness.mutations.deleteDocuments(documents)
                try expect(deleted == nil, "Cancel deletes nothing, got \(String(describing: deleted))")
                try expectEqual(try await harness.serverCount(), 5, "all five are still there")
            },

            SelfTestCase.mainActor(area: area, name: "delete-on-a-prod-connection-carries-the-prod-weight") {
                let harness = try await makeHarness(environment: .prod)
                defer { Task { await harness.tearDown() } }

                let document = try await harness.seeded(0)
                let log = ConfirmLog()
                answer(harness.confirms, with: .confirm, log: log)
                _ = await harness.mutations.deleteDocuments([document])

                let request = try expectUnwrap(log.last, "the confirmation")
                try expect(request.prodWeight, "the PROD strip and the 1.5 s beat are on (STATE-4)")
                try expect(
                    !request.confirmEnabled(typed: "", prodUnlocked: false),
                    "the button is locked until the beat has passed"
                )
                try expect(request.confirmEnabled(typed: "", prodUnlocked: true), "and enabled after it")
            },
        ]
    }

    // MARK: Bulk (CRUD-5)

    private static var bulkCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "update-many-preview-matches-mongosh-exactly") {
                let harness = try await makeHarness(filter: "{ status: \"pending\" }")
                defer { Task { await harness.tearDown() } }

                let bulk = BulkUpdateModel(mutations: harness.mutations)
                try expectEqual(bulk.draft.text, BulkUpdateModel.seed, "the sheet seeds `{ $set: { } }`")
                try expect(!bulk.matchesWholeCollection, "the filter is not empty")
                try expect(bulk.filterText.contains("status"), "the sheet echoes the bar's filter")

                bulk.refreshMatchCount(debounce: 0)
                try await wait("the live count") { bulk.match.count != nil }
                let shown = try expectUnwrap(bulk.match.count, "the previewed count")
                let fromShell = try mongosh(
                    "db.\(harness.collection).countDocuments({status:'pending'})",
                    database: harness.database
                )
                try expectEqual(String(shown), fromShell, "the preview equals mongosh")
                try expectEqual(bulk.matchText, "Will match 3 documents", "the preview line")
                try expectEqual(bulk.confirmLabel, "Update 3 Documents", "the confirm button")

                // An update document must be operators.
                bulk.draft.text = "{ status: \"archived\" }"
                try expect(!bulk.status.isValid, "a plain document is refused")
                try expect(bulk.status.message.contains("not an update operator"), bulk.status.message)
                try expect(!bulk.canRun, "Run is disabled")

                bulk.draft.text = "{ $set: { status: \"archived\", reviewed: true } }"
                try expect(bulk.status.isValid, bulk.status.message)
                try expectEqual(bulk.status.message, "Valid update · $set", "the status names the operators")

                let log = ConfirmLog()
                answer(harness.confirms, with: .confirm, log: log)
                try expect(await bulk.run(confirms: harness.confirms), "the update ran — \(harness.toastText)")

                let request = try expectUnwrap(log.last, "the confirmation")
                try expectEqual(request.confirmLabel, "Update 3 Documents", "the exact count is in the button")
                try expectEqual(
                    request.countText,
                    "Will update 3 of 5 documents (60%).",
                    "the dialog's mono line is the live blast radius"
                )

                try expectEqual(
                    harness.lastToast(.success) ?? "",
                    "Matched 3 · Modified 3",
                    "the toast carries the server's own counts"
                )
                try expectEqual(try await harness.serverCount(["status": "archived"]), 3, "three archived")
                try expectEqual(try await harness.serverCount(["reviewed": true]), 3, "…and flagged")
                try expectEqual(try await harness.serverCount(["status": "paid"]), 2, "the others are untouched")
            },

            SelfTestCase.mainActor(area: area, name: "delete-many-matches-the-filter-and-nothing-else") {
                let harness = try await makeHarness(filter: "{ status: \"paid\" }")
                defer { Task { await harness.tearDown() } }

                let bulk = BulkDeleteModel(mutations: harness.mutations)
                bulk.refreshMatchCount(debounce: 0)
                try await wait("the live count") { bulk.match.count != nil }
                try expectEqual(bulk.match.count, 2, "two paid orders")
                try expectEqual(bulk.confirmLabel, "Delete 2 Documents", "the confirm button")
                try expect(
                    BulkDeleteModel.typeToConfirm(collection: harness.collection, count: 2) == nil,
                    "two documents do not need the type-to-confirm gate"
                )

                let log = ConfirmLog()
                answer(harness.confirms, with: .confirm, log: log)
                try expect(await bulk.run(confirms: harness.confirms), "the delete ran — \(harness.toastText)")

                let request = try expectUnwrap(log.last, "the confirmation")
                try expectEqual(request.confirmLabel, "Delete 2 Documents", "the exact count")
                try expect(request.typeToConfirm == nil, "below the threshold nothing is typed")
                try expectEqual(try await harness.serverCount(), 3, "only the matching documents went")
                try expectEqual(try await harness.serverCount(["status": "paid"]), 0, "and all of them did")
            },

            SelfTestCase.mainActor(area: area, name: "delete-many-above-ten-thousand-demands-the-collection-name") {
                // 10,001 tiny documents — one document over the CRUD-5 threshold.
                let bulkSeed: [BSONDocument] = (0..<10_001).map { index in
                    var document: BSONDocument = [:]
                    document["_id"] = ObjectId()
                    document["n"] = Int32(index)
                    document["bulk"] = true
                    return document
                }
                let harness = try await makeHarness(seed: bulkSeed, filter: "{ bulk: true }", limit: 20)
                defer { Task { await harness.tearDown() } }

                let counted = try mongosh(
                    "db.\(harness.collection).countDocuments({bulk:true})",
                    database: harness.database
                )
                try expectEqual(counted, "10001", "mongosh sees the whole seed")

                let bulk = BulkDeleteModel(mutations: harness.mutations)
                bulk.refreshMatchCount(debounce: 0)
                try await wait("the live count", seconds: 60) { bulk.match.count != nil }
                try expectEqual(bulk.match.count, 10_001, "the preview agrees with mongosh")
                try expectEqual(bulk.confirmLabel, "Delete 10,001 Documents", "the button carries the exact count")
                try expectEqual(
                    BulkDeleteModel.typeToConfirm(collection: harness.collection, count: 10_001),
                    harness.collection,
                    "above ten thousand the collection name must be typed"
                )

                let log = ConfirmLog()
                answer(harness.confirms, with: .confirm, log: log, typed: harness.collection, seconds: 60)
                try expect(await bulk.run(confirms: harness.confirms), "the delete ran — \(harness.toastText)")

                let request = try expectUnwrap(log.last, "the confirmation")
                try expectEqual(request.typeToConfirm, harness.collection, "the gate is the collection name")
                try expect(
                    !request.confirmEnabled(typed: "", prodUnlocked: true),
                    "an empty box keeps the button disabled"
                )
                try expect(
                    !request.confirmEnabled(typed: harness.collection + "x", prodUnlocked: true),
                    "a near miss keeps it disabled"
                )
                try expect(
                    request.confirmEnabled(typed: harness.collection, prodUnlocked: true),
                    "the exact name enables it"
                )
                try expectEqual(try await harness.serverCount(), 0, "the collection is empty")
            },

            SelfTestCase.mainActor(area: area, name: "empty-filter-says-it-means-the-whole-collection") {
                let harness = try await makeHarness(filter: "{ }")
                defer { Task { await harness.tearDown() } }

                let bulk = BulkDeleteModel(mutations: harness.mutations)
                try expect(bulk.matchesWholeCollection, "an empty filter matches everything")
                try expectEqual(bulk.filterText, "{ }", "the echo says so")
                bulk.refreshMatchCount(debounce: 0)
                try await wait("the live count") { bulk.match.count != nil }
                try expectEqual(bulk.match.count, 5, "all five")

                let log = ConfirmLog()
                answer(harness.confirms, with: .cancel, log: log)
                try expect(!(await bulk.run(confirms: harness.confirms)), "Cancel stops it")
                let request = try expectUnwrap(log.last, "the confirmation")
                try expect(
                    request.message.contains("every document in \(harness.namespaceText)"),
                    "the message spells out what an empty filter means, got: \(request.message)"
                )
                try expectEqual(try await harness.serverCount(), 5, "nothing was deleted")
            },
        ]
    }

    // MARK: Safe Mode (GAPS §4b — write impact, typed confirmation, write audit)

    private static var safeModeCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "safe-mode-update-preview-matches-what-really-changed") {
                let harness = try await makeHarness(filter: "{ status: \"pending\" }")
                defer { Task { await harness.tearDown() } }

                let bulk = BulkUpdateModel(mutations: harness.mutations)
                bulk.draft.text = "{ $set: { reviewed: true } }"

                // The measurement the dialog will carry, taken against the live server.
                let impact = await harness.mutations.writeImpact(
                    operation: .update,
                    filter: bulk.filter,
                    filterText: bulk.filterText
                )
                let previewed = try expectUnwrap(impact.affectedCount, "the previewed count")
                let total = try expectUnwrap(impact.totalCount, "the collection total")
                try expectEqual(previewed, 3, "three orders are pending")
                try expectEqual(total, 5, "the seed holds five orders")
                try expectEqual(
                    impact.impactLine,
                    "Will update 3 of 5 documents (60%).",
                    "the impact line"
                )
                try expect(
                    !impact.requiresTypedConfirmation(policy: .shipped),
                    "three of five is under the shipped threshold"
                )

                let log = ConfirmLog()
                answer(harness.confirms, with: .confirm, log: log)
                try expect(await bulk.run(confirms: harness.confirms), "the update ran — \(harness.toastText)")

                let request = try expectUnwrap(log.last, "the confirmation")
                try expect(
                    request.countText?.contains("Will update 3 of 5 documents") == true,
                    "the dialog states the blast radius, got: \(request.countText ?? "nil")"
                )

                // What the preview promised is what the server actually changed.
                try expectEqual(try await harness.serverCount(["reviewed": true]), previewed, "modified == previewed")

                let entries = await harness.auditEntries()
                let entry = try expectUnwrap(entries.first, "an audit line for the update")
                try expectEqual(entry.operation, .updateMany, "the audited operation")
                try expectEqual(entry.outcome, .succeeded, "the audited outcome")
                try expectEqual(entry.namespace, harness.namespaceText, "the audited namespace")
                try expectEqual(entry.previewedCount, previewed, "the audited preview")
                try expectEqual(entry.collectionTotal, total, "the audited collection total")
                try expectEqual(entry.affectedCount, 3, "the audited affected count")
                try expectEqual(entry.filter.text, "{ status: <str> }", "the audited filter shape")
                try expectEqual(entry.update?.text, "{ $set: { reviewed: <bool> } }", "the audited update shape")
                try expect(!entry.requiredTypedConfirmation, "no typed confirmation at this size")
            },

            SelfTestCase.mainActor(area: area, name: "safe-mode-delete-preview-matches-what-really-went") {
                let harness = try await makeHarness(filter: "{ status: \"paid\" }")
                defer { Task { await harness.tearDown() } }

                let bulk = BulkDeleteModel(mutations: harness.mutations)
                let before = try await harness.serverCount()

                let log = ConfirmLog()
                answer(harness.confirms, with: .confirm, log: log)
                try expect(await bulk.run(confirms: harness.confirms), "the delete ran — \(harness.toastText)")

                let impact = try expectUnwrap(bulk.impact, "the measurement the run took")
                let previewed = try expectUnwrap(impact.affectedCount, "the previewed count")
                try expectEqual(previewed, 2, "two paid orders")
                try expectEqual(impact.totalCount, before, "the total is the collection as it was")
                try expectEqual(
                    impact.impactLine,
                    "Will delete 2 of 5 documents (40%).",
                    "the impact line"
                )

                let after = try await harness.serverCount()
                try expectEqual(before - after, previewed, "exactly the previewed documents went")

                let entries = await harness.auditEntries()
                let entry = try expectUnwrap(entries.first, "an audit line for the delete")
                try expectEqual(entry.operation, .deleteMany, "the audited operation")
                try expectEqual(entry.previewedCount, previewed, "the audited preview")
                try expectEqual(entry.affectedCount, previewed, "the audited affected count")
                try expectEqual(entry.filter.text, "{ status: <str> }", "the audited filter shape")
                try expect(entry.update == nil, "a delete has no update document")
            },

            SelfTestCase.mainActor(area: area, name: "safe-mode-empty-filter-always-demands-the-collection-name") {
                // `{   }` is the bypass the gate exists to close: it parses to the empty document,
                // so it matches every document while looking like a filter.
                //
                // A *blank* box is a different story and is checked first: the query bar refuses
                // it outright (QRY-3), so it can never reach a bulk write at all. That is the
                // stronger guarantee, and asserting it here stops anyone "fixing" the query bar by
                // quietly coercing blank to `{ }`.
                var blank = QueryDraft(defaultLimit: 50)
                blank.filterText = "   "
                try expect(!blank.isRunnable, "a whitespace-only filter box cannot be run at all")

                let harness = try await makeHarness(filter: "{   }")
                defer { Task { await harness.tearDown() } }

                let bulk = BulkDeleteModel(mutations: harness.mutations)
                try expect(bulk.matchesWholeCollection, "`{   }` is the empty filter")

                let log = ConfirmLog()
                answer(harness.confirms, with: .cancel, log: log)
                try expect(!(await bulk.run(confirms: harness.confirms)), "Cancel stops it")

                let impact = try expectUnwrap(bulk.impact, "the measurement")
                try expectEqual(impact.affectedCount, 5, "all five match")
                try expect(
                    impact.requiresTypedConfirmation(policy: .shipped),
                    "five documents are well under the threshold, but `{ }` is not"
                )
                try expect(
                    impact.requiresTypedConfirmation(
                        policy: SafeModePolicy(
                            typedConfirmationThreshold: 1_000_000,
                            requiresTypedConfirmationOnProduction: false
                        )
                    ),
                    "no setting relaxes the empty-filter rule"
                )

                let request = try expectUnwrap(log.last, "the confirmation")
                try expectEqual(request.typeToConfirm, harness.collection, "the gate is the collection name")
                try expect(
                    !request.confirmEnabled(typed: "", prodUnlocked: true),
                    "an empty box keeps the button disabled"
                )
                try expect(
                    !request.confirmEnabled(typed: "   ", prodUnlocked: true),
                    "whitespace keeps the button disabled"
                )
                try expect(
                    request.confirmEnabled(typed: harness.collection, prodUnlocked: true),
                    "the exact name enables it"
                )
                try expectEqual(try await harness.serverCount(), 5, "nothing was deleted")

                // A cancel is audited too — a write nearly performed is what an audit is for.
                let entry = try expectUnwrap(await harness.auditEntries().first, "an audit line")
                try expectEqual(entry.outcome, .cancelled, "the audited outcome")
                try expect(entry.requiredTypedConfirmation, "the audit records that the gate was raised")
                try expectEqual(entry.filter.text, "{ }", "the audited filter shape is the empty one")
                try expect(entry.affectedCount == nil, "nothing was affected")
            },

            SelfTestCase.mainActor(area: area, name: "safe-mode-prod-connection-demands-the-name-for-one-document") {
                let harness = try await makeHarness(environment: .prod, filter: "{ sku: \"MG-T17-0\" }")
                defer { Task { await harness.tearDown() } }

                let bulk = BulkDeleteModel(mutations: harness.mutations)
                let log = ConfirmLog()
                answer(harness.confirms, with: .confirm, log: log, typed: harness.collection)
                try expect(await bulk.run(confirms: harness.confirms), "the delete ran — \(harness.toastText)")

                let impact = try expectUnwrap(bulk.impact, "the measurement")
                try expectEqual(impact.affectedCount, 1, "one document matches")
                try expect(impact.isProduction, "the profile is PROD")
                try expect(
                    impact.requiresTypedConfirmation(policy: .shipped),
                    "PROD demands the name whatever the count"
                )
                try expect(
                    !impact.requiresTypedConfirmation(
                        policy: SafeModePolicy(
                            typedConfirmationThreshold: 1_000,
                            requiresTypedConfirmationOnProduction: false
                        )
                    ),
                    "…and the PROD rule is the setting that governs that"
                )

                let request = try expectUnwrap(log.last, "the confirmation")
                try expectEqual(request.typeToConfirm, harness.collection, "the typed gate")
                try expect(request.prodWeight, "the PROD strip and the 1.5 s beat are on")
                try expectEqual(try await harness.serverCount(), 4, "one document went")

                let entry = try expectUnwrap(await harness.auditEntries().first, "an audit line")
                try expectEqual(entry.environment, .prod, "the audit records the environment")
                try expect(entry.requiredTypedConfirmation, "the audit records the typed gate")
            },

            SelfTestCase.mainActor(area: area, name: "safe-mode-threshold-setting-moves-the-gate") {
                let harness = try await makeHarness(filter: "{ status: \"pending\" }")
                defer { Task { await harness.tearDown() } }

                let impact = await harness.mutations.writeImpact(
                    operation: .delete,
                    filter: ["status": "pending"],
                    filterText: "{ status: \"pending\" }"
                )
                try expectEqual(impact.affectedCount, 3, "three pending orders")

                harness.settings.writeImpactThreshold = .thousand
                try expect(
                    !impact.requiresTypedConfirmation(policy: harness.mutations.safeModePolicy),
                    "three documents are under 1 000"
                )

                harness.settings.writeImpactThreshold = .always
                try expect(
                    impact.requiresTypedConfirmation(policy: harness.mutations.safeModePolicy),
                    "“Every bulk write” gates three documents too"
                )
                try expectEqual(
                    impact.typeToConfirm(policy: harness.mutations.safeModePolicy),
                    harness.collection,
                    "and the string to type is the collection name"
                )
            },

            SelfTestCase.mainActor(area: area, name: "safe-mode-audit-never-records-a-document-value") {
                let harness = try await makeHarness(seed: [], filter: "{ }")
                defer { Task { await harness.tearDown() } }

                // Every one of these strings is a value. None may reach the log.
                let secrets = [
                    "hunter2-the-password",
                    "4111111111111111",
                    "ann.ridley@example.com",
                    "AKIAIOSFODNN7EXAMPLE",
                ]
                var secretDocument: BSONDocument = [:]
                secretDocument["password"] = secrets[0]
                secretDocument["card"] = secrets[1]
                secretDocument["email"] = secrets[2]
                secretDocument["awsKey"] = secrets[3]
                secretDocument["nested"] = ["inner": secrets[0]] as BSONDocument

                let insert = DocumentInsertModel(mutations: harness.mutations)
                insert.draft.text = BSONBridge.extendedJSON(value: secretDocument, flavor: .shell, pretty: true)
                try expect(insert.status.isValid, insert.status.message)
                try expect(await insert.insert(), "the insert ran — \(harness.toastText)")

                // …and a bulk update whose filter and update both quote a secret.
                harness.model.draft.filterText = "{ password: \"\(secrets[0])\" }"
                let bulk = BulkUpdateModel(
                    mutations: harness.mutations,
                    previewFilter: ["password": secrets[0]]
                )
                bulk.draft.text = "{ $set: { card: \"\(secrets[1])\" } }"
                answer(harness.confirms, with: .confirm, typed: harness.collection)
                try expect(await bulk.run(confirms: harness.confirms), "the update ran — \(harness.toastText)")

                await harness.audit.flush()
                let raw = try expectUnwrap(
                    try? String(contentsOf: harness.audit.fileURL, encoding: .utf8),
                    "the audit file at \(harness.audit.fileURL.path)"
                )
                try expect(!raw.isEmpty, "the audit file is empty")
                for secret in secrets {
                    try expect(
                        !raw.contains(secret),
                        "the audit file leaked the value “\(secret)”"
                    )
                }
                try expect(!raw.contains(DevServers.standalone), "the audit file leaked the connection URI")

                let entries = await harness.auditEntries()
                try expect(entries.count >= 2, "both writes were audited, got \(entries.count)")
                let update = try expectUnwrap(
                    entries.first { $0.operation == .updateMany },
                    "the audited bulk update"
                )
                try expectEqual(update.filter.text, "{ password: <str> }", "the filter keeps only its shape")
                try expectEqual(update.update?.text, "{ $set: { card: <str> } }", "the update keeps only its shape")
            },

            SelfTestCase.mainActor(area: area, name: "safe-mode-audit-switch-really-stops-the-file") {
                let harness = try await makeHarness(filter: "{ status: \"paid\" }")
                defer { Task { await harness.tearDown() } }

                harness.settings.writeAuditLogEnabled = false
                try expect(!harness.audit.isRecording, "the log reports itself off")

                let bulk = BulkDeleteModel(mutations: harness.mutations)
                answer(harness.confirms, with: .confirm)
                try expect(await bulk.run(confirms: harness.confirms), "the delete ran — \(harness.toastText)")
                await harness.audit.flush()

                try expect(
                    !FileManager.default.fileExists(atPath: harness.audit.fileURL.path),
                    "the audit file was written with the switch off"
                )
                try expectEqual(try await harness.serverCount(["status": "paid"]), 0, "the write itself still happened")

                // Back on, and the next write is recorded.
                harness.settings.writeAuditLogEnabled = true
                harness.model.draft.filterText = "{ status: \"pending\" }"
                let second = BulkDeleteModel(mutations: harness.mutations, previewFilter: ["status": "pending"])
                answer(harness.confirms, with: .confirm)
                try expect(await second.run(confirms: harness.confirms), "the second delete ran — \(harness.toastText)")

                let entries = await harness.auditEntries()
                try expectEqual(entries.count, 1, "only the write performed with the switch on is recorded")
                try expectEqual(entries[0].operation, .deleteMany, "…and it is the right one")
            },

            SelfTestCase.mainActor(area: area, name: "safe-mode-audit-is-append-only-and-bounded") {
                // A tiny cap so the rotation is reachable in a self-test rather than theoretical.
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("kalki-t17-audit-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: directory) }
                let audit = WriteAuditLog(directory: directory, maxBytes: 4_096, isEnabled: { true })

                for index in 0..<400 {
                    audit.record(
                        WriteAuditEntry(
                            connectionName: "audit-probe",
                            environment: .prod,
                            database: "kalki_test_t17",
                            collection: "rotation_\(index % 3)",
                            operation: .deleteMany,
                            filter: FilterShape(redacting: ["status": "pending"]),
                            previewedCount: Int64(index),
                            affectedCount: Int64(index),
                            outcome: .succeeded
                        )
                    )
                }
                let status = await audit.status()

                try expect(status.byteCount <= 4_096 + 512, "the live file blew past its cap at \(status.byteCount) B")
                try expect(
                    status.totalByteCount <= status.ceilingBytes,
                    "both generations together are \(status.totalByteCount) B, past the \(status.ceilingBytes) B ceiling"
                )
                try expect(status.rotatedByteCount > 0, "400 lines at a 4 KB cap should have rotated once")
                try expectEqual(status.unreadableLines, 0, "every line round-trips")
                try expect(status.entryCount > 0, "the rotation kept some history")
                try expect(status.entryCount < 400, "…and dropped the oldest, which is the point of a cap")

                // Append-only: the newest line is still the last one recorded.
                let entries = await audit.entries(limit: 1)
                try expectEqual(entries.first?.affectedCount, 399, "the newest line is the last write")
                await audit.removeFiles()
            },
        ]
    }

    // MARK: Read-only (CRUD-6, CONN-8)

    private static var readOnlyCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "read-only-profile-blocks-every-single-write") {
                let harness = try await makeHarness(readOnly: true)
                defer { Task { await harness.tearDown() } }

                let expectedHelp = DocumentActionsRegistry.readOnlyHelp
                try expectEqual(harness.mutations.blockedReason, expectedHelp, "the service is blocked")

                // 1. Every sheet says why, and every primary button is disabled.
                let insert = DocumentInsertModel(mutations: harness.mutations)
                insert.draft.text = "{ sku: \"MG-T17-RO\" }"
                try expect(insert.status.isValid, "the text is fine; it is the connection that is not")
                try expect(!insert.canInsert, "Insert is disabled")
                try expectEqual(insert.insertHelp, expectedHelp, "…with the read-only tooltip")
                try expect(!(await insert.insert()), "insert() refuses")

                let document = try await harness.seeded(0)
                let identifier = try expectUnwrap(document["_id"] as? ObjectId, "its _id")

                let edit = DocumentEditModel(document: document, mutations: harness.mutations)
                edit.draft.text = edit.draft.text.replacingOccurrences(of: "\"pending\"", with: "\"nope\"")
                try expect(!edit.canSave, "Save is disabled")
                try expectEqual(edit.saveHelp, expectedHelp, "…with the read-only tooltip")
                try expectEqual(await edit.save(), .blocked, "save() refuses")
                try expectEqual(await edit.overwrite(), .blocked, "so does the overwrite path")

                let inline = InlineCellEditModel(document: document, path: "qty", mutations: harness.mutations)
                inline.text = "99"
                try expect(!inline.canCommit, "Return does nothing")
                try expectEqual(inline.help, expectedHelp, "…and says why")
                try expectEqual(await inline.commit(), .blocked, "commit() refuses")

                let bulkUpdate = BulkUpdateModel(mutations: harness.mutations)
                bulkUpdate.draft.text = "{ $set: { status: \"nope\" } }"
                try expect(!bulkUpdate.canRun, "Update Many is disabled")
                try expectEqual(bulkUpdate.runHelp, expectedHelp, "…with the tooltip")
                try expect(!(await bulkUpdate.run(confirms: harness.confirms)), "run() refuses")

                let bulkDelete = BulkDeleteModel(mutations: harness.mutations)
                try expect(!bulkDelete.canRun, "Delete Many is disabled")
                try expectEqual(bulkDelete.runHelp, expectedHelp, "…with the tooltip")
                try expect(!(await bulkDelete.run(confirms: harness.confirms)), "run() refuses")

                // 2. The service layer refuses even when called directly, and no dialog is shown.
                switch await harness.mutations.insert(["sku": "MG-T17-RO-DIRECT"]) {
                case .success: throw SelfTestFailure("a read-only profile inserted a document")
                case .failure(let error): try expectEqual(error, .readOnlyProfile, "the service refused")
                }
                try expect(
                    await harness.mutations.deleteDocuments([document]) == nil,
                    "delete refuses before it asks anything"
                )
                try expect(harness.confirms.current == nil, "no destructive dialog was ever presented")
                switch await harness.mutations.deleteMany(filter: [:]) {
                case .success: throw SelfTestFailure("a read-only profile ran a bulk delete")
                case .failure(let error): try expectEqual(error, .readOnlyProfile, "the service refused")
                }
                switch await harness.mutations.setField(
                    id: identifier,
                    path: "qty",
                    value: Int32(99),
                    document: document,
                    successMessage: "unreachable"
                ) {
                case .success: throw SelfTestFailure("a read-only profile set a field")
                case .failure(let error): try expectEqual(error, .readOnlyProfile, "the service refused")
                }

                // 3. The session throws a third time, at the wire.
                do {
                    _ = try await harness.session.insert(
                        db: harness.database,
                        coll: harness.collection,
                        documents: [["sku": "MG-T17-RO-WIRE"]]
                    )
                    throw SelfTestFailure("MongoSession let a read-only write through")
                } catch let error as KalkiError {
                    try expectEqual(error, .readOnlyProfile, "the session's own guard")
                }

                // 4. And the server never saw any of it.
                try expectEqual(try await harness.serverCount(), 5, "the five seeded documents are untouched")
                try expectEqual(try await harness.serverCount(["sku": "MG-T17-RO"]), 0, "nothing was inserted")
                try expectEqual(
                    (try await harness.serverDocument(id: identifier))?["status"] as? String,
                    "pending",
                    "and nothing was edited"
                )
            },

            SelfTestCase.mainActor(area: area, name: "read-only-still-allows-viewing-a-document") {
                let harness = try await makeHarness(readOnly: true)
                defer { Task { await harness.tearDown() } }

                let document = try await harness.seeded(0)
                let inspect = DocumentInspectModel(document: document, namespaceText: harness.namespaceText)
                try expect(inspect.text.contains("NumberDecimal"), "the inspector shows shell literals")
                try expect(inspect.text.contains("ISODate"), "…including dates")
                try expectEqual(
                    inspect.identifierText,
                    (document["_id"] as? ObjectId)?.hexString ?? "",
                    "the header shows the _id"
                )
                inspect.copyDocument(toasts: harness.toasts)
                try expectEqual(harness.lastToast(.success) ?? "", "Copied the document.", "the copy toast")
            },
        ]
    }

    // MARK: Wiring (CRUD-1…5 reachability)

    private static var wiringCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "module-install-wires-actions-tab-content-and-palette") {
                DocumentCRUDModule.install()

                try expect(DocumentActionsRegistry.isInstalled, "the table's action seam has a provider")
                try expect(
                    DocumentActionsRegistry.unavailableReason(readOnly: false) == nil,
                    "…so nothing is greyed out for the wrong reason"
                )
                try expectEqual(
                    DocumentActionsRegistry.unavailableReason(readOnly: true),
                    DocumentActionsRegistry.readOnlyHelp,
                    "…and a read-only profile gets the right tooltip"
                )
                try expect(TabContentRegistry.isRegistered(.documents), "the Documents tab has content")
                try expect(DocumentBulkIntegration.isAvailable, "the bulk hooks other modules call are filled")
                for id in ["crud.insert", "crud.update-many", "crud.delete-many"] {
                    try expect(PaletteCommandRegistry.contains(id: id), "palette command \(id)")
                }
            },

            SelfTestCase.mainActor(area: area, name: "actions-open-the-right-editor-for-the-live-page") {
                let harness = try await makeHarness()
                defer { Task { await harness.tearDown() } }

                DocumentCRUDModule.install()
                let actions = DocumentCRUDActions.shared
                actions.reset()
                let presenter = DocumentEditorPresenter.shared

                let document = try expectUnwrap(harness.model.documents.first, "a document on the live page")
                let request = DocumentActionRequest(model: harness.model, documents: [document])

                actions.viewDocument(request)
                guard case .inspect = try expectUnwrap(presenter.editors[harness.model.tabID], "the inspector") else {
                    throw SelfTestFailure("View Document opened the wrong sheet")
                }

                actions.editDocument(request)
                guard case .edit(let edit) = try expectUnwrap(
                    presenter.editors[harness.model.tabID],
                    "the editor"
                ) else {
                    throw SelfTestFailure("Edit Document opened the wrong sheet")
                }
                try expectEqual(
                    edit.identifierText,
                    (document["_id"] as? ObjectId)?.hexString ?? "",
                    "the editor is bound to the clicked document"
                )

                actions.cloneDocument(request)
                guard case .insert(let clone) = try expectUnwrap(
                    presenter.editors[harness.model.tabID],
                    "the clone sheet"
                ) else {
                    throw SelfTestFailure("Clone opened the wrong sheet")
                }
                try expectEqual(clone.title, "Clone document", "the clone sheet")

                actions.presentBulkUpdate(harness.model)
                guard case .bulkUpdate = try expectUnwrap(
                    presenter.editors[harness.model.tabID],
                    "the bulk update sheet"
                ) else {
                    throw SelfTestFailure("Update Many opened the wrong sheet")
                }

                // A scalar cell opens the inline editor; a container opens the full one.
                actions.beginInlineEdit(
                    DocumentActionRequest(model: harness.model, documents: [document], fieldPath: "status")
                )
                let inline = try expectUnwrap(presenter.inlineEdits[harness.model.tabID], "the inline editor")
                try expectEqual(inline.path, "status", "on the right cell")
                try expect(presenter.editors[harness.model.tabID] == nil, "and no sheet is up")

                actions.beginInlineEdit(
                    DocumentActionRequest(model: harness.model, documents: [document], fieldPath: "customer")
                )
                try expect(
                    presenter.inlineEdits[harness.model.tabID] == nil,
                    "a subdocument is not one-line editable"
                )
                guard case .edit = try expectUnwrap(
                    presenter.editors[harness.model.tabID],
                    "the full editor for a container cell"
                ) else {
                    throw SelfTestFailure("a container cell should open the full editor")
                }

                actions.forget(tab: harness.model.tabID)
                try expect(presenter.editors[harness.model.tabID] == nil, "closing the tab closes its sheets")
            },

            SelfTestCase.mainActor(area: area, name: "read-only-tab-cannot-be-driven-into-an-editor") {
                let harness = try await makeHarness(readOnly: true)
                defer { Task { await harness.tearDown() } }

                let toasts = ToastCenter()
                toasts.autoDismissSeconds = 3_600
                let actions = DocumentCRUDActions(presenter: DocumentEditorPresenter(), toasts: toasts)
                let document = try expectUnwrap(harness.model.documents.first, "a document on the page")
                let request = DocumentActionRequest(model: harness.model, documents: [document])

                actions.editDocument(request)
                actions.cloneDocument(request)
                actions.presentInsert(harness.model)
                actions.presentBulkUpdate(harness.model)
                actions.presentBulkDelete(harness.model)
                actions.beginInlineEdit(
                    DocumentActionRequest(model: harness.model, documents: [document], fieldPath: "status")
                )

                try expectEqual(
                    toasts.toasts.count,
                    6,
                    "every blocked entry point explains itself — \(toasts.toasts.map(\.message))"
                )
                for toast in toasts.toasts {
                    try expectEqual(toast.message, DocumentActionsRegistry.readOnlyHelp, "the read-only explanation")
                    try expectEqual(toast.tone, .error, "shown as an error")
                }

                // Viewing is still fine on a read-only connection.
                actions.viewDocument(request)
                try expectEqual(toasts.toasts.count, 6, "View Document adds no complaint")
            },

            SelfTestCase.mainActor(area: area, name: "flash-fades-and-clears-itself") {
                let flashes = DocumentFlashCenter()
                flashes.duration = 0.3
                flashes.reduceMotion = { false }
                let key = DocumentKey(rawValue: "flash-selftest")

                try expectEqual(flashes.tintOpacity(for: key), 0, "a row that was not written is not tinted")
                flashes.flash([key])
                try expect(flashes.isFlashing(key), "the written row flashes")
                try expect(flashes.tintOpacity(for: key) > 0.9, "…at full tint immediately")
                let midway = flashes.tintOpacity(for: key, now: Date().addingTimeInterval(0.15))
                try expect(midway > 0.2 && midway < 0.8, "…fading through the window, got \(midway)")
                try await wait("the flash to expire", seconds: 5) { !flashes.isFlashing(key) }
                try expectEqual(flashes.tintOpacity(for: key), 0, "…and gone afterwards")

                // Reduce Motion: on for the whole window, then off. No fade.
                flashes.reduceMotion = { true }
                flashes.flash([key])
                try expectEqual(flashes.tintOpacity(for: key), 1, "no fade with Reduce Motion (NFR-2)")
                flashes.clearAll()
                try expect(!flashes.isFlashing(key), "clearAll stops it")
            },
        ]
    }

    // MARK: Scratch teardown

    private static var teardownCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "zz-scratch-database-is-dropped") {
                var profile = ConnectionProfile(
                    name: "t17-teardown",
                    environment: .dev,
                    uriString: DevServers.standalone(database: scratchDatabase)
                )
                profile.advanced.connectTimeoutMS = 8_000
                let session = MongoSession(profile: profile, secret: nil)
                defer { Task { await session.disconnect() } }

                try await session.dropDatabase(name: scratchDatabase)
                let databases = try await session.listDatabases().map(\.name)
                try expect(
                    !databases.contains(scratchDatabase),
                    "\(scratchDatabase) is gone, server still lists: \(databases.joined(separator: ", "))"
                )

                // The seeded databases every other area asserts on are exactly where they were.
                for seeded in [DevServers.Seeded.shop, DevServers.Seeded.analytics, DevServers.Seeded.logs] {
                    try expect(databases.contains(seeded), "\(seeded) is untouched")
                }
            },
        ]
    }
}
