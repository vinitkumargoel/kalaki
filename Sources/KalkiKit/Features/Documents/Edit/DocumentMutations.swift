import Foundation
import MongoKitten

// MARK: - Mutation service

/// Every document write in a Documents tab goes through here (CRUD-1…6).
///
/// One object per tab, holding the tab's ``DocumentsModel`` (and therefore its session, namespace
/// and profile). It owns four cross-cutting rules so no individual sheet can forget one:
///
/// 1. **Read-only** (CONN-6/CRUD-6) — ``blockedReason`` is what disables the UI, and the call is
///    refused here as well even if a control somehow slipped through. `MongoSession` throws a
///    third time at the wire. Three layers, because a silent write on a profile the user marked
///    read-only is the worst bug this app could have.
/// 2. **Refresh** — after a successful write the page, the collection stats and the sidebar
///    counts are all re-read (NAV-5).
/// 3. **Flash** — written rows are handed to ``DocumentFlashCenter`` and selected, so the user
///    can see what changed (STATE-10).
/// 4. **Surfacing** — success goes to a toast with the server's own counts; failure goes to a
///    toast carrying the classified `KalkiError`. Nothing is printed and swallowed.
/// 5. **Safe Mode** — every write that lands, is refused or is backed out of goes to
///    ``WriteAuditLog`` as one redacted line, and the two bulk operations are measured against
///    the live server before they run (``writeImpact(operation:filter:filterText:)``).
@MainActor
final class DocumentMutations {

    let model: DocumentsModel
    private let toasts: ToastCenter
    private let confirms: ConfirmCenter
    private let flashes: DocumentFlashCenter
    private let settings: SettingsStore
    let audit: WriteAuditLog

    init(
        model: DocumentsModel,
        toasts: ToastCenter? = nil,
        confirms: ConfirmCenter? = nil,
        flashes: DocumentFlashCenter? = nil,
        settings: SettingsStore? = nil,
        audit: WriteAuditLog? = nil
    ) {
        self.model = model
        self.toasts = toasts ?? .shared
        self.confirms = confirms ?? .shared
        self.flashes = flashes ?? .shared
        self.settings = settings ?? .shared
        self.audit = audit ?? .shared
    }

    // MARK: Context

    var namespaceText: String { model.namespaceText }
    var collection: String { model.collection }
    var isReadOnly: Bool { model.profile.isReadOnly }
    var isProduction: Bool { model.profile.environment == .prod }

    /// The SET-10 rules in force right now, re-read per write so a change in Settings takes
    /// effect without reopening the tab.
    var safeModePolicy: SafeModePolicy { SafeModePolicy(settings) }

    /// Why every mutating control in this tab is disabled, or `nil` when they work (CRUD-6).
    var blockedReason: String? {
        isReadOnly ? DocumentActionsRegistry.readOnlyHelp : nil
    }

    /// The filter currently in the query bar — what the bulk sheets echo and act on (CRUD-5).
    var currentFilter: BSONDocument { model.spec.filter ?? [:] }

    // MARK: - Insert (CRUD-1)

    /// Inserts one document. On success the page refreshes and the new row flashes.
    @discardableResult
    func insert(_ document: BSONDocument) async -> Result<WriteResult, KalkiError> {
        guard let session = writableSession() else {
            recordAudit(operation: .insert, filter: [:], outcome: .blockedReadOnly, failure: .readOnlyProfile)
            return .failure(.readOnlyProfile)
        }

        // Drivers assign a missing `_id` on the client; Kalki does the same, and for the same
        // reason plus one more: the flash and the selection are keyed by `_id`, so a document
        // whose id the *server* invented could never be found again in the refreshed page.
        var document = document
        if document["_id"] == nil {
            document = DocumentEditorText.replacement(id: ObjectId(), body: document)
        }

        do {
            let result = try await session.insert(db: model.database, coll: model.collection, documents: [document])
            recordAudit(operation: .insert, filter: [:], outcome: .succeeded, affected: Int64(result.inserted))
            toasts.success("Inserted 1 document into \(namespaceText).")
            highlight([document])
            model.refreshAfterMutation()
            return .success(result)
        } catch {
            let kalki = report(error, verb: "insert the document")
            recordAudit(operation: .insert, filter: [:], outcome: .failed, failure: kalki)
            return .failure(kalki)
        }
    }

    // MARK: - Replace (CRUD-2)

    /// Re-reads one document by `_id`. `nil` means it is no longer on the server.
    func currentServerDocument(id: Primitive) async throws -> BSONDocument? {
        let spec = QuerySpec(
            db: model.database,
            coll: model.collection,
            filter: ["_id": id],
            limit: 1
        )
        return try await model.session.runQuery(spec).docs.first
    }

    /// Replaces a document by `_id`.
    ///
    /// - Parameter expectedVersion: the document the editor believes is on the server. When it is
    ///   given and equality-safe, it becomes part of the update's query, so the write only lands
    ///   if nothing changed underneath — a zero-match reply is the conflict signal.
    @discardableResult
    func replace(
        id: Primitive,
        with replacement: BSONDocument,
        expectedVersion: BSONDocument?
    ) async -> Result<WriteResult, KalkiError> {
        guard let session = writableSession() else {
            recordAudit(operation: .replace, filter: Self.identifierFilter, outcome: .blockedReadOnly, failure: .readOnlyProfile)
            return .failure(.readOnlyProfile)
        }
        let guardDocument = expectedVersion.flatMap {
            DocumentEditorText.canGuardWithEquality($0) ? $0 : nil
        }
        do {
            let result = try await session.replaceByID(
                db: model.database,
                coll: model.collection,
                id: id,
                replacement: replacement,
                expectedVersion: guardDocument
            )
            recordAudit(
                operation: .replace,
                filter: Self.identifierFilter,
                outcome: .succeeded,
                affected: Int64(result.modified)
            )
            return .success(result)
        } catch {
            let kalki = report(error, verb: "save the document")
            recordAudit(operation: .replace, filter: Self.identifierFilter, outcome: .failed, failure: kalki)
            return .failure(kalki)
        }
    }

    /// Toast + refresh + flash after a successful replace, so both the normal and the overwrite
    /// path report identically.
    func finishReplace(_ result: WriteResult, document: BSONDocument) {
        if result.modified > 0 {
            toasts.success("Updated 1 document in \(namespaceText).")
        } else {
            toasts.success("Saved — the document was already identical on the server.")
        }
        highlight([document])
        model.refreshAfterMutation()
    }

    // MARK: - Inline cell edit / change type (CRUD-3)

    /// `$set`s one field on one document.
    @discardableResult
    func setField(
        id: Primitive,
        path: String,
        value: Primitive,
        document: BSONDocument,
        successMessage: String
    ) async -> Result<WriteResult, KalkiError> {
        // The field *name* is schema and is recorded; the value it is being set to is not.
        let updateShape: BSONDocument = ["$set": [path: value] as BSONDocument]
        guard let session = writableSession() else {
            recordAudit(
                operation: .setField,
                filter: Self.identifierFilter,
                update: updateShape,
                outcome: .blockedReadOnly,
                failure: .readOnlyProfile
            )
            return .failure(.readOnlyProfile)
        }
        do {
            let result = try await session.setFields(
                db: model.database,
                coll: model.collection,
                id: id,
                fields: [path: value]
            )
            recordAudit(
                operation: .setField,
                filter: Self.identifierFilter,
                update: updateShape,
                outcome: result.matched > 0 ? .succeeded : .failed,
                affected: Int64(result.modified),
                failure: result.matched > 0 ? nil : .server(code: nil, message: "")
            )
            guard result.matched > 0 else {
                let error = KalkiError.server(
                    code: nil,
                    message: "That document no longer exists on the server — it was deleted while you were editing."
                )
                toasts.error(error.localizedDescription)
                model.refreshAfterMutation()
                return .failure(error)
            }
            toasts.success(successMessage)
            highlight([document])
            model.refreshAfterMutation()
            return .success(result)
        } catch {
            let kalki = report(error, verb: "update the field")
            recordAudit(
                operation: .setField,
                filter: Self.identifierFilter,
                update: updateShape,
                outcome: .failed,
                failure: kalki
            )
            return .failure(kalki)
        }
    }

    // MARK: - Delete (CRUD-4)

    /// Confirms (STATE-4) and deletes the given documents.
    ///
    /// - Returns: the number deleted, or `nil` when the user cancelled or the write failed.
    @discardableResult
    func deleteDocuments(_ documents: [BSONDocument]) async -> Int? {
        guard !documents.isEmpty else { return nil }
        guard let session = writableSession() else {
            recordAudit(
                operation: .deleteByID,
                filter: Self.identifierInFilter,
                outcome: .blockedReadOnly,
                previewed: Int64(documents.count),
                failure: .readOnlyProfile
            )
            return nil
        }

        let identifiers = documents.compactMap { $0["_id"] }
        guard identifiers.count == documents.count else {
            toasts.error(
                "\(documents.count == 1 ? "That document has" : "Some of those documents have") no _id, "
                    + "so Kalki cannot delete \(documents.count == 1 ? "it" : "them") safely."
            )
            return nil
        }

        let count = documents.count
        let confirmed = await confirms.destructive(
            title: count == 1 ? "Delete this document?" : "Delete \(ShortCount.exact(Int64(count))) documents?",
            message: count == 1
                ? "This permanently removes the document from \(namespaceText)."
                : "This permanently removes \(ShortCount.exact(Int64(count))) documents from \(namespaceText).",
            confirmLabel: count == 1 ? "Delete Document" : "Delete \(ShortCount.exact(Int64(count))) Documents",
            countText: Self.identifierPreview(identifiers),
            prodWeight: isProduction
        )
        guard confirmed else {
            recordAudit(
                operation: .deleteByID,
                filter: Self.identifierInFilter,
                outcome: .cancelled,
                previewed: Int64(count)
            )
            return nil
        }

        do {
            let result = try await session.deleteByIDs(
                db: model.database,
                coll: model.collection,
                ids: identifiers
            )
            recordAudit(
                operation: .deleteByID,
                filter: Self.identifierInFilter,
                outcome: .succeeded,
                previewed: Int64(count),
                affected: Int64(result.deleted)
            )
            toasts.success(
                result.deleted == 1
                    ? "Deleted 1 document from \(namespaceText)."
                    : "Deleted \(ShortCount.exact(Int64(result.deleted))) documents from \(namespaceText)."
            )
            model.selection.subtract(
                documents.enumerated().map { DocumentKey(document: $0.element, index: $0.offset) }
            )
            model.refreshAfterMutation()
            return result.deleted
        } catch {
            let kalki = report(error, verb: count == 1 ? "delete the document" : "delete the documents")
            recordAudit(
                operation: .deleteByID,
                filter: Self.identifierInFilter,
                outcome: .failed,
                previewed: Int64(count),
                failure: kalki
            )
            return nil
        }
    }

    /// The mono `countText` line of the delete dialog: the `_id`s being removed, capped.
    nonisolated static func identifierPreview(_ identifiers: [Primitive], limit: Int = 3) -> String {
        let shown = identifiers.prefix(limit).map(DocumentEditorText.identifierText)
        if identifiers.count <= limit { return shown.joined(separator: "\n") }
        return (shown + ["+ \(ShortCount.exact(Int64(identifiers.count - limit))) more"]).joined(separator: "\n")
    }

    // MARK: - Bulk (CRUD-5)

    /// Counts the documents the current filter matches, for the bulk sheets' live preview.
    func matchCount(filter: BSONDocument, timeoutMS: Int = 8_000) async throws -> CountResult {
        try await model.session.countDocuments(
            db: model.database,
            coll: model.collection,
            filter: filter,
            timeoutMS: timeoutMS
        )
    }

    /// Measures a bulk write before it runs (Safe Mode): how many documents the filter matches,
    /// and how many the collection holds.
    ///
    /// Both numbers come from live `countDocuments` calls — there is no cached or guessed value
    /// on this path. When a count fails the failure is *carried*, not swallowed: the impact comes
    /// back unmeasured, the dialog says so, and ``WriteImpact/requiresTypedConfirmation(policy:)``
    /// treats an unknown blast radius as the largest possible one.
    ///
    /// An empty filter needs one call rather than two: the match and the total are the same
    /// number by definition, and the collection may be very large.
    func writeImpact(
        operation: WriteImpact.Operation,
        filter: BSONDocument,
        filterText: String
    ) async -> WriteImpact {
        var affected: CountResult?
        var total: CountResult?
        var failure: KalkiError?

        do {
            affected = try await matchCount(filter: filter)
        } catch {
            failure = MongoErrorClassifier.classify(error)
        }

        if filter.keys.isEmpty {
            total = affected
        } else if affected != nil {
            // A missing total only costs the "of N" half of the sentence, so its failure is not
            // allowed to turn a measured write into an unmeasured one.
            total = try? await matchCount(filter: [:], timeoutMS: 4_000)
        }

        return WriteImpact(
            operation: operation,
            namespaceText: namespaceText,
            collection: collection,
            isProduction: isProduction,
            matchesWholeCollection: filter.keys.isEmpty,
            affected: affected,
            total: total,
            countFailure: failure,
            filterText: filterText
        )
    }

    @discardableResult
    func updateMany(
        filter: BSONDocument,
        update: BSONDocument,
        impact: WriteImpact? = nil,
        typedConfirmation: Bool = false
    ) async -> Result<WriteResult, KalkiError> {
        guard let session = writableSession() else {
            recordAudit(
                operation: .updateMany,
                filter: filter,
                update: update,
                outcome: .blockedReadOnly,
                impact: impact,
                failure: .readOnlyProfile,
                typedConfirmation: typedConfirmation
            )
            return .failure(.readOnlyProfile)
        }
        do {
            let result = try await session.updateMany(
                db: model.database,
                coll: model.collection,
                filter: filter,
                update: update
            )
            recordAudit(
                operation: .updateMany,
                filter: filter,
                update: update,
                outcome: .succeeded,
                impact: impact,
                affected: Int64(result.modified),
                typedConfirmation: typedConfirmation
            )
            toasts.success(
                "Matched \(ShortCount.exact(Int64(result.matched))) · Modified \(ShortCount.exact(Int64(result.modified)))"
            )
            model.refreshAfterMutation()
            return .success(result)
        } catch {
            let kalki = report(error, verb: "run the bulk update")
            recordAudit(
                operation: .updateMany,
                filter: filter,
                update: update,
                outcome: .failed,
                impact: impact,
                failure: kalki,
                typedConfirmation: typedConfirmation
            )
            return .failure(kalki)
        }
    }

    @discardableResult
    func deleteMany(
        filter: BSONDocument,
        impact: WriteImpact? = nil,
        typedConfirmation: Bool = false
    ) async -> Result<WriteResult, KalkiError> {
        guard let session = writableSession() else {
            recordAudit(
                operation: .deleteMany,
                filter: filter,
                outcome: .blockedReadOnly,
                impact: impact,
                failure: .readOnlyProfile,
                typedConfirmation: typedConfirmation
            )
            return .failure(.readOnlyProfile)
        }
        do {
            let result = try await session.deleteMany(db: model.database, coll: model.collection, filter: filter)
            recordAudit(
                operation: .deleteMany,
                filter: filter,
                outcome: .succeeded,
                impact: impact,
                affected: Int64(result.deleted),
                typedConfirmation: typedConfirmation
            )
            toasts.success("Deleted \(ShortCount.exact(Int64(result.deleted))) documents from \(namespaceText).")
            model.selection = []
            model.refreshAfterMutation()
            return .success(result)
        } catch {
            let kalki = report(error, verb: "run the bulk delete")
            recordAudit(
                operation: .deleteMany,
                filter: filter,
                outcome: .failed,
                impact: impact,
                failure: kalki,
                typedConfirmation: typedConfirmation
            )
            return .failure(kalki)
        }
    }

    // MARK: - Write audit (Safe Mode)

    /// Filters recorded for the by-`_id` operations. The shape of `{ _id: <oid> }` is the whole
    /// truth about them and carries no value, so it is written as a constant rather than built
    /// from the identifier — which *is* document data.
    private static let identifierFilter: BSONDocument = ["_id": Null()]
    private static let identifierInFilter: BSONDocument = ["_id": ["$in": BSONDocument.array([])] as BSONDocument]

    /// Appends one redacted line to the write audit.
    ///
    /// The `filter` and `update` documents handed in here are the real ones; ``FilterShape``
    /// strips every value before anything reaches the disk, which is why this method takes BSON
    /// rather than pre-rendered text — the redaction must not be something a caller can forget.
    private func recordAudit(
        operation: WriteAuditOperation,
        filter: BSONDocument,
        update: BSONDocument? = nil,
        outcome: WriteAuditOutcome,
        impact: WriteImpact? = nil,
        previewed: Int64? = nil,
        affected: Int64? = nil,
        failure: KalkiError? = nil,
        typedConfirmation: Bool = false
    ) {
        audit.record(
            WriteAuditEntry(
                connectionName: model.profile.name,
                environment: model.profile.environment,
                database: model.database,
                collection: model.collection,
                operation: operation,
                filter: FilterShape(redacting: filter),
                update: update.map { FilterShape(redacting: $0) },
                previewedCount: impact?.affectedCount ?? previewed,
                collectionTotal: impact?.totalCount,
                affectedCount: affected,
                outcome: outcome,
                failureKind: failure.map { WriteAuditEntry.failureKind($0) },
                requiredTypedConfirmation: typedConfirmation
            )
        )
    }

    /// The bulk sheets call this when the user backs out of the confirmation. A write that was
    /// nearly performed on PROD is exactly what an audit is for, so it is recorded too.
    func recordCancelledBulkWrite(
        operation: WriteImpact.Operation,
        filter: BSONDocument,
        update: BSONDocument? = nil,
        impact: WriteImpact,
        typedConfirmation: Bool
    ) {
        recordAudit(
            operation: operation.auditOperation,
            filter: filter,
            update: update,
            outcome: .cancelled,
            impact: impact,
            typedConfirmation: typedConfirmation
        )
    }

    // MARK: - Shared

    /// The session, or `nil` on a read-only profile — with the STATE-5 explanation already
    /// posted, so no caller can fail silently.
    private func writableSession() -> MongoSession? {
        if isReadOnly {
            toasts.error(KalkiError.readOnlyProfile.localizedDescription)
            return nil
        }
        return model.session
    }

    /// Classifies, surfaces and returns a failure. Cancellation is not an error the user needs to
    /// read about.
    @discardableResult
    private func report(_ error: Error, verb: String) -> KalkiError {
        let kalki = MongoErrorClassifier.classify(error)
        if kalki != .cancelled {
            toasts.error("Could not \(verb) in \(namespaceText): \(kalki.localizedDescription)")
        }
        return kalki
    }

    /// Selects and flashes the rows a write touched (CRUD-1 "new doc highlighted", STATE-10).
    private func highlight(_ documents: [BSONDocument]) {
        let keys = documents.enumerated().map { DocumentKey(document: $0.element, index: $0.offset) }
        model.selection = Set(keys)
        flashes.flash(keys)
    }
}
