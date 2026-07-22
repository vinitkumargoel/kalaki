import Foundation
import MongoKitten

// MARK: - Presented editor

/// One editor currently up in a Documents tab.
enum DocumentEditorRequest: Identifiable {
    case insert(DocumentInsertModel)
    case edit(DocumentEditModel)
    case inspect(DocumentInspectModel)
    case bulkUpdate(BulkUpdateModel)
    case bulkDelete(BulkDeleteModel)

    var id: ObjectIdentifier {
        switch self {
        case .insert(let model): return ObjectIdentifier(model)
        case .edit(let model): return ObjectIdentifier(model)
        case .inspect(let model): return ObjectIdentifier(model)
        case .bulkUpdate(let model): return ObjectIdentifier(model)
        case .bulkDelete(let model): return ObjectIdentifier(model)
        }
    }
}

/// Read-only document inspector (CTX-5 "View Document…").
///
/// The same sheet shape as the editor with the editor locked, rather than a second design: the
/// point of "view" is that it is safe on a read-only connection.
@MainActor
final class DocumentInspectModel: ObservableObject {

    let namespaceText: String
    let identifierText: String
    let identifierTypeName: String
    let text: String
    let document: BSONDocument

    init(document: BSONDocument, namespaceText: String) {
        self.document = document
        self.namespaceText = namespaceText
        let id = document["_id"] ?? Null()
        self.identifierText = DocumentEditorText.identifierText(id)
        self.identifierTypeName = BSONBridge.typeName(id)
        self.text = DocumentEditorText.text(for: document)
    }

    func copyDocument(toasts: ToastCenter? = nil) {
        Pasteboard.copy(text)
        (toasts ?? .shared).success("Copied the document.")
    }
}

// MARK: - Presenter

/// Which editor each Documents tab currently shows, and which cell it is editing in place.
///
/// Keyed by tab so two tabs on the same collection keep their own sheets, and so a sheet cannot
/// leak into a window that is not showing that tab.
@MainActor
final class DocumentEditorPresenter: ObservableObject {

    static let shared = DocumentEditorPresenter()

    @Published private(set) var editors: [UUID: DocumentEditorRequest] = [:]
    @Published private(set) var inlineEdits: [UUID: InlineCellEditModel] = [:]

    init() {}

    func present(_ request: DocumentEditorRequest, tab: UUID) {
        inlineEdits[tab] = nil
        editors[tab] = request
    }

    func dismiss(tab: UUID) { editors[tab] = nil }

    func beginInlineEdit(_ model: InlineCellEditModel, tab: UUID) {
        editors[tab] = nil
        inlineEdits[tab] = model
    }

    func endInlineEdit(tab: UUID) { inlineEdits[tab] = nil }

    /// Test isolation.
    func reset() {
        editors.removeAll()
        inlineEdits.removeAll()
    }
}

// MARK: - Actions provider

/// The T17 implementation of the ``DocumentActions`` seam the table, JSON and tree views post
/// through (CTX-5, CRUD-1…4).
///
/// It owns no UI: it builds the right view model, hands it to ``DocumentEditorPresenter`` and —
/// for the paths that need no editor (delete, change type) — drives ``DocumentMutations``
/// directly.
@MainActor
final class DocumentCRUDActions: DocumentActions {

    static let shared = DocumentCRUDActions()

    private let presenter: DocumentEditorPresenter
    private let toasts: ToastCenter
    /// One mutation service per tab, so a service (and its flash bookkeeping) is not rebuilt on
    /// every menu click.
    private var services: [UUID: DocumentMutations] = [:]

    init(presenter: DocumentEditorPresenter? = nil, toasts: ToastCenter? = nil) {
        self.presenter = presenter ?? .shared
        self.toasts = toasts ?? .shared
    }

    /// The mutation service for a tab, created on first use.
    func mutations(for model: DocumentsModel) -> DocumentMutations {
        if let existing = services[model.tabID], existing.model === model { return existing }
        let service = DocumentMutations(model: model)
        services[model.tabID] = service
        return service
    }

    func forget(tab: UUID) {
        services[tab] = nil
        presenter.dismiss(tab: tab)
        presenter.endInlineEdit(tab: tab)
    }

    /// The tab's live model, once its view has appeared. `nil` for a tab that is not a Documents
    /// tab (or is not on screen), which is exactly what the palette's availability check needs.
    func model(forTab id: UUID) -> DocumentsModel? { services[id]?.model }

    /// Test/self-test isolation.
    func reset() {
        services.removeAll()
        presenter.reset()
    }

    // MARK: DocumentActions

    func viewDocument(_ request: DocumentActionRequest) {
        guard let document = request.documents.first else { return }
        presenter.present(
            .inspect(DocumentInspectModel(document: document, namespaceText: request.model.namespaceText)),
            tab: request.model.tabID
        )
    }

    func editDocument(_ request: DocumentActionRequest) {
        guard let document = request.documents.first else { return }
        guard guardWritable(request.model) else { return }
        guard document["_id"] != nil else {
            toasts.error("That document has no _id, so Kalaki cannot replace it safely. Clone it instead.")
            return
        }
        presenter.present(
            .edit(DocumentEditModel(document: document, mutations: mutations(for: request.model))),
            tab: request.model.tabID
        )
    }

    func cloneDocument(_ request: DocumentActionRequest) {
        guard let document = request.documents.first else { return }
        guard guardWritable(request.model) else { return }
        presenter.present(
            .insert(DocumentInsertModel.clone(document, mutations: mutations(for: request.model))),
            tab: request.model.tabID
        )
    }

    func deleteDocuments(_ request: DocumentActionRequest) {
        guard !request.documents.isEmpty else { return }
        guard guardWritable(request.model) else { return }
        let service = mutations(for: request.model)
        let documents = request.documents
        Task { await service.deleteDocuments(documents) }
    }

    func beginInlineEdit(_ request: DocumentActionRequest) {
        guard let document = request.documents.first, let path = request.fieldPath else { return }
        guard guardWritable(request.model) else { return }
        let value = InlineCellEditModel.value(at: path, in: document)
        guard InlineValueCoding.isInlineEditable(value) else {
            // Containers are not one-line editable — CRUD-3 sends them to the full editor.
            editDocument(request)
            return
        }
        presenter.beginInlineEdit(
            InlineCellEditModel(
                document: document,
                path: path,
                mutations: mutations(for: request.model),
                cellWidth: request.model.columnWidths[path] ?? DocumentEditMetrics.inlineEditorMinimumWidth
            ),
            tab: request.model.tabID
        )
    }

    func changeType(_ request: DocumentActionRequest, to type: BSONTypeChoice) {
        guard let document = request.documents.first, let path = request.fieldPath else { return }
        guard guardWritable(request.model) else { return }
        guard let identifier = document["_id"] else {
            toasts.error("That document has no _id, so Kalaki cannot update the cell safely.")
            return
        }

        let current = InlineCellEditModel.value(at: path, in: document)
        let conversion = DocumentTypeConversion.convert(current, to: type)
        var updated = document
        updated[path] = conversion.value

        let service = mutations(for: request.model)
        let message = conversion.preservedValue
            ? "Changed \(path) to \(type.title)."
            : "Changed \(path) to \(type.title) — the old value could not be converted, so an empty "
                + "\(type.title) was written."
        Task {
            await service.setField(
                id: identifier,
                path: path,
                value: conversion.value,
                document: updated,
                successMessage: message
            )
        }
    }

    // MARK: Bulk entry points (CRUD-5)

    func presentInsert(_ model: DocumentsModel) {
        guard guardWritable(model) else { return }
        presenter.present(.insert(DocumentInsertModel(mutations: mutations(for: model))), tab: model.tabID)
    }

    func presentBulkUpdate(_ model: DocumentsModel) {
        guard guardWritable(model) else { return }
        presenter.present(.bulkUpdate(BulkUpdateModel(mutations: mutations(for: model))), tab: model.tabID)
    }

    func presentBulkDelete(_ model: DocumentsModel) {
        guard guardWritable(model) else { return }
        presenter.present(.bulkDelete(BulkDeleteModel(mutations: mutations(for: model))), tab: model.tabID)
    }

    // MARK: Read-only backstop (CRUD-6)

    /// Every mutating entry point passes through here. The menus are already disabled on a
    /// read-only profile; this makes a keyboard shortcut or a stale menu physically unable to
    /// open a writing surface, and says why.
    private func guardWritable(_ model: DocumentsModel) -> Bool {
        guard model.isReadOnly else { return true }
        toasts.error(DocumentActionsRegistry.readOnlyHelp)
        return false
    }
}
