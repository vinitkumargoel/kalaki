import Foundation
import MongoKitten

// MARK: - Insert / clone (CRUD-1, CRUD-4)

/// The insert sheet's state machine.
///
/// Also serves Clone (CRUD-4): a clone is the same sheet seeded with the source document minus
/// `_id`, so the server assigns a fresh one. `origin` only changes the title and the toast.
@MainActor
final class DocumentInsertModel: ObservableObject {

    enum Origin: Equatable {
        case blank
        /// Cloned from a document whose `_id` reads like this.
        case clone(sourceIdentifier: String)
    }

    let mutations: DocumentMutations
    let origin: Origin

    @Published var draft: DocumentDraft
    @Published private(set) var isInserting = false
    /// Caret jump requested by the parse status line.
    @Published var caretRequest: Int?

    /// Set once the insert succeeded, so the host can dismiss the sheet.
    @Published private(set) var didInsert = false

    init(mutations: DocumentMutations, origin: Origin = .blank, seed: String = DocumentEditorText.emptySeed) {
        self.mutations = mutations
        self.origin = origin
        self.draft = DocumentDraft(role: .insert, text: seed)
    }

    /// Seeds a clone sheet from `document` (CRUD-4).
    static func clone(_ document: BSONDocument, mutations: DocumentMutations) -> DocumentInsertModel {
        let source = document["_id"].map(DocumentEditorText.identifierText) ?? "no _id"
        return DocumentInsertModel(
            mutations: mutations,
            origin: .clone(sourceIdentifier: source),
            seed: DocumentEditorText.cloneText(of: document)
        )
    }

    // MARK: Presentation

    var title: String {
        switch origin {
        case .blank: return "Insert document"
        case .clone: return "Clone document"
        }
    }

    var subtitle: String {
        switch origin {
        case .blank:
            return mutations.namespaceText
        case .clone(let source):
            return "\(mutations.namespaceText) · copied from \(source), _id removed"
        }
    }

    var status: BSONParseStatus { draft.status }

    /// CRUD-6: the sheet cannot be opened on a read-only profile, but if it somehow is, the
    /// button says why rather than failing at the server.
    var blockedReason: String? { mutations.blockedReason }

    var canInsert: Bool { status.isValid && !isInserting && blockedReason == nil }

    var insertHelp: String {
        if let blockedReason { return blockedReason }
        if isInserting { return "Inserting…" }
        if !status.isValid { return "Fix the document before inserting: \(status.message)" }
        return "Insert this document into \(mutations.namespaceText)"
    }

    /// STATE-9: closing a sheet whose text was touched has to ask first.
    var isDirty: Bool { draft.isDirty }

    // MARK: Actions

    func focusParsePosition(_ position: Int) { caretRequest = position }

    /// Runs the insert. Returns `true` when the sheet should close.
    @discardableResult
    func insert() async -> Bool {
        guard canInsert, let document = status.document else { return false }
        isInserting = true
        defer { isInserting = false }
        switch await mutations.insert(document) {
        case .success:
            draft.markClean()
            didInsert = true
            return true
        case .failure:
            return false
        }
    }
}
