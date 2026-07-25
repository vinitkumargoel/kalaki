import Foundation
import MongoKitten

/// Fixture documents and view models for `#Preview` blocks and the snapshot harness **only**.
///
/// `ImageRenderer` is synchronous and cannot await a server, so the sheets that a snapshot draws
/// are built around a ``DocumentsModel`` that is never started — nothing is ever sent. Everything
/// the running app writes goes through `MongoSession`; the live behaviour these pictures stand in
/// for is proven by `swift run Kalki --selftest document-crud`.
@MainActor
enum DocumentEditFixtures {

    static let identifier = ObjectId("68a1f0c2b41d9e2f3b9e4d1a") ?? ObjectId()

    /// The filter the fixture pages "came from" — echoed by the bulk sheets.
    static let previewFilter: BSONDocument = [
        "status": "pending",
        "total": ["$gt": Int32(100)] as BSONDocument,
    ]

    /// A single seeded order, stable across machines so the images do not churn.
    static func document(total: Double = 249.5, status: String = "pending") -> BSONDocument {
        var document: BSONDocument = [:]
        document["_id"] = identifier
        document["status"] = status
        document["total"] = total
        document["currency"] = "EUR"
        document["items"] = BSONDocument.array([
            ["sku": "MG-114", "qty": Int32(2)] as BSONDocument,
            ["sku": "MG-220", "qty": Int32(1)] as BSONDocument,
        ])
        document["customer"] = ["id": Int32(4_812), "name": "Ann Ridley"] as BSONDocument
        document["placedAt"] = Date(timeIntervalSince1970: 1_716_000_000)
        document["paid"] = false
        return document
    }

    /// The same document as another client left it — the conflict fixture.
    static func changedDocument() -> BSONDocument {
        var document = self.document(total: 311, status: "paid")
        document["paid"] = true
        return document
    }

    static func mutations(readOnly: Bool = false, environment: ConnectionEnvironment = .staging) -> DocumentMutations {
        var profile = DocumentsPreviewFixtures.profile(readOnly: readOnly, environment: environment)
        profile.isReadOnly = readOnly
        let model = DocumentsModel(
            tabID: UUID(),
            target: DocumentsPreviewFixtures.target(),
            database: "shop",
            collection: "orders",
            session: MongoSession(target: profile.mongoTarget),
            profile: profile,
            settings: SettingsStore.shared,
            history: DocumentsPreviewFixtures.historyStore(seeded: false),
            toasts: ToastCenter()
        )
        model.draft.filterText = "{ status: \"pending\", total: { $gt: 100 } }"
        model.installPreviewState(page: DocumentsPreviewFixtures.page())
        return DocumentMutations(model: model, toasts: ToastCenter(), confirms: ConfirmCenter(), flashes: DocumentFlashCenter())
    }

    // MARK: Models

    static func insertModel(readOnly: Bool = false, text: String? = nil) -> DocumentInsertModel {
        let model = DocumentInsertModel(mutations: mutations(readOnly: readOnly))
        if let text { model.draft.text = text }
        return model
    }

    static func cloneModel() -> DocumentInsertModel {
        DocumentInsertModel.clone(document(), mutations: mutations())
    }

    static func editModel(readOnly: Bool = false, dirty: Bool = false) -> DocumentEditModel {
        let model = DocumentEditModel(document: document(), mutations: mutations(readOnly: readOnly))
        if dirty { model.draft.text = model.draft.text.replacingOccurrences(of: "\"pending\"", with: "\"paid\"") }
        return model
    }

    static func conflictedModel() -> DocumentEditModel {
        let model = editModel(dirty: true)
        model.installPreviewConflict(
            DocumentEditModel.makeConflict(server: changedDocument(), loaded: document())
        )
        return model
    }

    static func inspectModel() -> DocumentInspectModel {
        DocumentInspectModel(document: document(), namespaceText: "shop.orders")
    }

    static func bulkUpdateModel(match: BulkMatchState = .counted(
        CountResult(value: 1_204, isEstimate: false, strategy: .exact, elapsedMS: 31)
    )) -> BulkUpdateModel {
        let model = BulkUpdateModel(mutations: mutations(), previewFilter: previewFilter)
        model.draft.text = "{\n  $set: {\n    status: \"archived\"\n  }\n}"
        model.installMatch(match)
        return model
    }

    static func bulkDeleteModel(match: BulkMatchState = .counted(
        CountResult(value: 42_118, isEstimate: false, strategy: .exact, elapsedMS: 96)
    )) -> BulkDeleteModel {
        let model = BulkDeleteModel(mutations: mutations(), previewFilter: previewFilter)
        model.installMatch(match)
        return model
    }

    // MARK: Safe Mode

    /// A write-impact measurement for the snapshot harness.
    ///
    /// The running app never builds one of these by hand: ``DocumentMutations/writeImpact`` takes
    /// both numbers off the server. `ImageRenderer` cannot await that, so the pictures of the
    /// confirmation dialog are handed the measurement they are meant to be showing.
    static func impact(
        operation: WriteImpact.Operation = .delete,
        affected: Int64? = 48_213,
        total: Int64? = 60_000,
        isProduction: Bool = false,
        matchesWholeCollection: Bool = false,
        countFailure: KalkiError? = nil,
        filterText: String = "{ status: \"pending\", total: { $gt: 100 } }"
    ) -> WriteImpact {
        WriteImpact(
            operation: operation,
            namespaceText: "shop.orders",
            collection: "orders",
            isProduction: isProduction,
            matchesWholeCollection: matchesWholeCollection,
            affected: affected.map { CountResult(value: $0, isEstimate: false, strategy: .exact, elapsedMS: 96) },
            total: total.map { CountResult(value: $0, isEstimate: false, strategy: .exact, elapsedMS: 12) },
            countFailure: countFailure,
            filterText: matchesWholeCollection ? "{ }" : filterText
        )
    }

    /// The confirmation the impact would raise under `policy`.
    static func impactRequest(
        _ impact: WriteImpact,
        policy: SafeModePolicy = .shipped
    ) -> ConfirmRequest {
        ConfirmRequest(
            style: .destructive,
            title: impact.title,
            message: impact.message,
            confirmLabel: impact.confirmLabel,
            countText: impact.countText,
            typeToConfirm: impact.typeToConfirm(policy: policy),
            prodWeight: impact.isProduction,
            resolve: { _ in }
        )
    }

    static func inlineModel(path: String = "total", readOnly: Bool = false, invalid: Bool = false) -> InlineCellEditModel {
        let model = InlineCellEditModel(
            document: document(),
            path: path,
            mutations: mutations(readOnly: readOnly),
            cellWidth: 220
        )
        if invalid {
            model.text = "not-a-number"
            model.validate()
        }
        return model
    }
}
