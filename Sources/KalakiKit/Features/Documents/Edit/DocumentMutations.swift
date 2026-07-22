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
///    toast carrying the classified `KalakiError`. Nothing is printed and swallowed.
@MainActor
final class DocumentMutations {

    let model: DocumentsModel
    private let toasts: ToastCenter
    private let confirms: ConfirmCenter
    private let flashes: DocumentFlashCenter

    init(
        model: DocumentsModel,
        toasts: ToastCenter? = nil,
        confirms: ConfirmCenter? = nil,
        flashes: DocumentFlashCenter? = nil
    ) {
        self.model = model
        self.toasts = toasts ?? .shared
        self.confirms = confirms ?? .shared
        self.flashes = flashes ?? .shared
    }

    // MARK: Context

    var namespaceText: String { model.namespaceText }
    var collection: String { model.collection }
    var isReadOnly: Bool { model.profile.isReadOnly }
    var isProduction: Bool { model.profile.environment == .prod }

    /// Why every mutating control in this tab is disabled, or `nil` when they work (CRUD-6).
    var blockedReason: String? {
        isReadOnly ? DocumentActionsRegistry.readOnlyHelp : nil
    }

    /// The filter currently in the query bar — what the bulk sheets echo and act on (CRUD-5).
    var currentFilter: BSONDocument { model.spec.filter ?? [:] }

    // MARK: - Insert (CRUD-1)

    /// Inserts one document. On success the page refreshes and the new row flashes.
    @discardableResult
    func insert(_ document: BSONDocument) async -> Result<WriteResult, KalakiError> {
        guard let session = writableSession() else { return .failure(.readOnlyProfile) }

        // Drivers assign a missing `_id` on the client; Kalaki does the same, and for the same
        // reason plus one more: the flash and the selection are keyed by `_id`, so a document
        // whose id the *server* invented could never be found again in the refreshed page.
        var document = document
        if document["_id"] == nil {
            document = DocumentEditorText.replacement(id: ObjectId(), body: document)
        }

        do {
            let result = try await session.insert(db: model.database, coll: model.collection, documents: [document])
            toasts.success("Inserted 1 document into \(namespaceText).")
            highlight([document])
            model.refreshAfterMutation()
            return .success(result)
        } catch {
            return .failure(report(error, verb: "insert the document"))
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
    ) async -> Result<WriteResult, KalakiError> {
        guard let session = writableSession() else { return .failure(.readOnlyProfile) }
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
            return .success(result)
        } catch {
            return .failure(report(error, verb: "save the document"))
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
    ) async -> Result<WriteResult, KalakiError> {
        guard let session = writableSession() else { return .failure(.readOnlyProfile) }
        do {
            let result = try await session.setFields(
                db: model.database,
                coll: model.collection,
                id: id,
                fields: [path: value]
            )
            guard result.matched > 0 else {
                let error = KalakiError.server(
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
            return .failure(report(error, verb: "update the field"))
        }
    }

    // MARK: - Delete (CRUD-4)

    /// Confirms (STATE-4) and deletes the given documents.
    ///
    /// - Returns: the number deleted, or `nil` when the user cancelled or the write failed.
    @discardableResult
    func deleteDocuments(_ documents: [BSONDocument]) async -> Int? {
        guard !documents.isEmpty else { return nil }
        guard let session = writableSession() else { return nil }

        let identifiers = documents.compactMap { $0["_id"] }
        guard identifiers.count == documents.count else {
            toasts.error(
                "\(documents.count == 1 ? "That document has" : "Some of those documents have") no _id, "
                    + "so Kalaki cannot delete \(documents.count == 1 ? "it" : "them") safely."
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
        guard confirmed else { return nil }

        do {
            let result = try await session.deleteByIDs(
                db: model.database,
                coll: model.collection,
                ids: identifiers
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
            report(error, verb: count == 1 ? "delete the document" : "delete the documents")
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

    @discardableResult
    func updateMany(filter: BSONDocument, update: BSONDocument) async -> Result<WriteResult, KalakiError> {
        guard let session = writableSession() else { return .failure(.readOnlyProfile) }
        do {
            let result = try await session.updateMany(
                db: model.database,
                coll: model.collection,
                filter: filter,
                update: update
            )
            toasts.success(
                "Matched \(ShortCount.exact(Int64(result.matched))) · Modified \(ShortCount.exact(Int64(result.modified)))"
            )
            model.refreshAfterMutation()
            return .success(result)
        } catch {
            return .failure(report(error, verb: "run the bulk update"))
        }
    }

    @discardableResult
    func deleteMany(filter: BSONDocument) async -> Result<WriteResult, KalakiError> {
        guard let session = writableSession() else { return .failure(.readOnlyProfile) }
        do {
            let result = try await session.deleteMany(db: model.database, coll: model.collection, filter: filter)
            toasts.success("Deleted \(ShortCount.exact(Int64(result.deleted))) documents from \(namespaceText).")
            model.selection = []
            model.refreshAfterMutation()
            return .success(result)
        } catch {
            return .failure(report(error, verb: "run the bulk delete"))
        }
    }

    // MARK: - Shared

    /// The session, or `nil` on a read-only profile — with the STATE-5 explanation already
    /// posted, so no caller can fail silently.
    private func writableSession() -> MongoSession? {
        if isReadOnly {
            toasts.error(KalakiError.readOnlyProfile.localizedDescription)
            return nil
        }
        return model.session
    }

    /// Classifies, surfaces and returns a failure. Cancellation is not an error the user needs to
    /// read about.
    @discardableResult
    private func report(_ error: Error, verb: String) -> KalakiError {
        let kalaki = MongoErrorClassifier.classify(error)
        if kalaki != .cancelled {
            toasts.error("Could not \(verb) in \(namespaceText): \(kalaki.localizedDescription)")
        }
        return kalaki
    }

    /// Selects and flashes the rows a write touched (CRUD-1 "new doc highlighted", STATE-10).
    private func highlight(_ documents: [BSONDocument]) {
        let keys = documents.enumerated().map { DocumentKey(document: $0.element, index: $0.offset) }
        model.selection = Set(keys)
        flashes.flash(keys)
    }
}
